"""録画係の起動。

  python -m recorder.main         頼まれるのを待ち続ける（手元のPCや、常に動かすとき）
  python -m recorder.main --once  1つ録り終えたら終わる（Azure Container Appsのジョブ）
"""

import argparse
import asyncio
import logging
import os
import signal
from typing import Any

import aiohttp

from agent.archive import authorization

from .call import Capture
from .movie import Movie
from .upload import Upload

log = logging.getLogger("recorder")

ASK_SECONDS = 1          # 仕事があるかを聞く間隔
SEND_SECONDS = 5         # 保存先に送る間隔。落ちたときに失うのは、およそこの分
REPORT_SECONDS = 5       # 様子を知らせる間隔。api/recorder.py の LOST_SECONDS より十分短くする
CLOSE_SECONDS = 120      # 録り終えた後、残りを送り切るまで待つ時間
RETRY_SECONDS = 2        # その間に、やり直す間隔
MAX_SECONDS = 3 * 3600   # 1つのファイルの長さ。超えたら、次のファイルに続ける
# --once のとき
PATIENCE_SECONDS = 600   # 最初の仕事を待つ時間。支援者が入る前から待つ
NEXT_SECONDS = 10        # 録り終えた後、続きを頼まれるのを待つ時間
LIFETIME_SECONDS = 12 * 3600  # これより後は、続きを引き受けない。infra のジョブの制限時間より短くする


class Deleted(Exception):
    """録っている間に、履歴が消された。"""


class Api:
    def __init__(self, url: str, secret: str) -> None:
        self._url, self._secret = f"{url.rstrip('/')}/v1/internal/recordings", secret
        # APIは、5秒使わない接続を切る。切れかけの接続を使い回さない
        self._http = aiohttp.ClientSession(
            timeout=aiohttp.ClientTimeout(total=5),
            connector=aiohttp.TCPConnector(keepalive_timeout=3))

    async def aclose(self) -> None:
        await self._http.close()

    async def claim(self) -> dict[str, Any] | None:
        """次の仕事を引き受ける。なければNone。"""
        async with self._post("claim", None) as r:
            r.raise_for_status()
            return await r.json() if r.status == 200 else None

    async def report(self, id: str, state: str, seconds: float, size: int) -> bool:
        """様子を知らせる。続けてよければTrue。"""
        async with self._post(id, {"state": state, "seconds": seconds, "bytes": size}) as r:
            if r.status == 404:
                raise Deleted
            r.raise_for_status()
            return (await r.json())["go_on"]

    def _post(self, path: str, body: dict | None):
        return self._http.post(f"{self._url}/{path}", json=body,
                               headers=authorization(self._secret, "recorder", "recorder"))


async def record(work: dict[str, Any], api: Api, livekit_url: str, closing: asyncio.Event) -> None:
    """1つの録画を、始めから終わりまで受け持つ。"""
    id = work["id"]
    movie = Movie(*((720, 1280) if work["portrait"] else (1280, 720)))
    capture, upload = Capture(work["broadcaster_id"], movie), Upload(work["upload_url"], movie.output)
    ended = asyncio.Event()  # APIが、終わりにするように言った
    deleted = False

    async def send() -> None:
        while True:
            await asyncio.sleep(SEND_SECONDS)
            await upload.send()

    async def report() -> None:
        nonlocal deleted
        while True:
            await asyncio.sleep(REPORT_SECONDS)
            try:
                if not await api.report(id, "recording", capture.seconds, upload.bytes):
                    ended.set()
            except Deleted:
                deleted = True
                ended.set()
            except (aiohttp.ClientError, TimeoutError) as e:  # APIが止まっていても、録り続ける
                log.warning("failed to report: %s", e)

    def finished() -> bool:
        return closing.is_set() or ended.is_set() or capture.seconds >= MAX_SECONDS

    log.info("recording %s started", id)
    sending, reporting = asyncio.create_task(send()), asyncio.create_task(report())
    try:
        await capture.run(livekit_url, work["token"], finished)
    except Exception:
        log.exception("recording %s was interrupted", id)
    sending.cancel()  # 途中まで送ったものは、次に送り直す
    await asyncio.gather(sending, return_exceptions=True)
    await movie.close()
    if movie.error:
        log.error("failed to write the recording %s: %r", id, movie.error)

    saved = await _until_done(lambda: upload.send(everything=True))
    if not saved:
        log.error("the end of the recording %s could not be saved", id)
    reporting.cancel()
    await asyncio.gather(reporting, return_exceptions=True)

    async def last_report() -> bool:
        nonlocal deleted
        try:
            await api.report(id, "saved" if upload.bytes else "failed", capture.seconds,
                             upload.bytes)
        except Deleted:
            deleted = True
        except (aiohttp.ClientError, TimeoutError) as e:
            log.warning("failed to report: %s", e)
            return False
        return True

    await _until_done(last_report)
    if deleted and not await _until_done(upload.discard):
        log.error("the deleted recording %s is still in the storage", id)
    await upload.aclose()
    log.info("recording %s finished: %.0fs, %d bytes%s", id, capture.seconds, upload.bytes,
             " (deleted)" if deleted else "")


async def _until_done(work) -> bool:
    try:
        async with asyncio.timeout(CLOSE_SECONDS):
            while not await work():
                await asyncio.sleep(RETRY_SECONDS)
        return True
    except TimeoutError:
        return False


async def serve(api: Api, livekit_url: str, once: bool, at_once: int,
                closing: asyncio.Event) -> None:
    """頼まれた録画を引き受ける。closing になったら、録画中のものを仕上げて終わる。"""
    now = asyncio.get_running_loop().time
    born = free_since = now()
    patience = PATIENCE_SECONDS
    running: set[asyncio.Task] = set()
    while not closing.is_set():
        work = None
        if len(running) < at_once:
            try:
                work = await api.claim()
            except (aiohttp.ClientError, TimeoutError) as e:
                log.warning("cannot ask for work: %s", e)
        if work:
            running.add(asyncio.create_task(record(work, api, livekit_url, closing)))
            patience = NEXT_SECONDS
        elif once and not running and (
                now() - free_since > patience or now() - born > LIFETIME_SECONDS):
            return
        await asyncio.wait([*running, asyncio.create_task(asyncio.sleep(ASK_SECONDS))],
                           return_when=asyncio.FIRST_COMPLETED)
        for task in [t for t in running if t.done()]:
            running.remove(task)
            if task.exception():
                log.error("recording failed", exc_info=task.exception())
        if running:
            free_since = now()
    await asyncio.gather(*running, return_exceptions=True)


async def main() -> None:
    parser = argparse.ArgumentParser(prog="recorder")
    parser.add_argument("--once", action="store_true")
    once = parser.parse_args().once
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    logging.getLogger("azure").setLevel(logging.WARNING)  # 1回の通信ごとに記録が増えるのを防ぐ
    logging.getLogger("livekit").setLevel(logging.CRITICAL)  # 問題のないときも、警告を出し続ける
    closing = asyncio.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        asyncio.get_running_loop().add_signal_handler(sig, closing.set)
    api = Api(os.environ["API_URL"], os.environ["LIVEKIT_API_SECRET"])
    try:
        await serve(api, os.environ["LIVEKIT_URL"], once,
                    1 if once else int(os.environ.get("RECORDINGS_AT_ONCE") or 1), closing)
    finally:
        await api.aclose()


if __name__ == "__main__":
    asyncio.run(main())
