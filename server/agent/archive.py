"""APIとのやり取り。通話の背景と、接続の数の余裕を受け取り、残す設定の通話なら字幕を送って保存する。"""

import asyncio
import contextlib
import logging
import time
from dataclasses import asdict

import aiohttp
import jwt

from .captions import Caption

log = logging.getLogger("archive")

FLUSH_SECONDS = 2
MAX_BATCH = 200
REFUSED = (400, 413, 422)  # 同じ内容を送り直しても、受け付けられない
CLOSE_SECONDS = 8  # 通話が終わった後、残りを送り切るまで待つ時間
CONTEXT_SECONDS = 3  # 通話の背景を待つ時間。届かなければ、背景なしで訳し始める
ROOM_SECONDS = 5  # 接続の数の余裕を、APIにたずねる間隔


def authorization(secret: str, room: str, audience: str) -> dict[str, str]:
    """APIに、LiveKitと共通の秘密の値を知っていることを示す。"""
    now = int(time.time())
    token = jwt.encode({"sub": room, "aud": audience, "iat": now, "exp": now + 60}, secret,
                       algorithm="HS256")
    return {"authorization": f"Bearer {token}"}


async def fetch_context(api_url: str, secret: str, room: str) -> dict:
    """配信者が選んだ場面と、書いた作業内容。

    LiveKitの呼び出しに添えると、LiveKit Cloudでは国外に置かれるため、APIから直接受け取る。
    """
    try:
        async with aiohttp.ClientSession(
                timeout=aiohttp.ClientTimeout(total=CONTEXT_SECONDS), raise_for_status=True) as http:
            async with http.get(f"{api_url.rstrip('/')}/v1/internal/broadcasts/{room}/context",
                                headers=authorization(secret, room, "context")) as r:
                return await r.json()
    except (aiohttp.ClientError, TimeoutError) as e:
        log.error("translating without the context of the call: %s", e)
        return {}


class RoomWatch:
    """Geminiに同時に開ける接続の数に余裕があるかを、APIに繰り返したずねる。

    通話ごとに別の処理で動くので、ほかの通話の数はAPIだけが知っている。分からない間は、余裕がないとみなす。
    使う接続が減るだけで、翻訳は続けられる。
    """

    def __init__(self, api_url: str, secret: str, room: str) -> None:
        self._url = f"{api_url.rstrip('/')}/v1/internal/broadcasts/{room}/connections"
        self._secret, self._room = secret, room
        self._roomy = False
        self._task = asyncio.create_task(self._run())

    def __call__(self) -> bool:
        return self._roomy

    async def _run(self) -> None:
        async with aiohttp.ClientSession(
                timeout=aiohttp.ClientTimeout(total=ROOM_SECONDS), raise_for_status=True) as http:
            while True:
                roomy = False
                try:
                    async with http.get(self._url, headers=authorization(
                            self._secret, self._room, "connections")) as r:
                        roomy = (await r.json())["roomy"] is True
                except (aiohttp.ClientError, TimeoutError, ValueError, KeyError, TypeError) as e:
                    log.warning("could not learn whether there is room for connections: %s", e)
                if roomy != self._roomy:
                    log.info("spare connections: %s", "on" if roomy else "off")
                self._roomy = roomy
                await asyncio.sleep(ROOM_SECONDS)

    async def aclose(self) -> None:
        self._task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await self._task


class CaptionArchive:
    """変わった字幕だけをまとめて送る。送れなかったものは、次の回で最新の内容を送り直す。"""

    def __init__(self, api_url: str, secret: str, room: str) -> None:
        self._url = f"{api_url.rstrip('/')}/v1/internal/broadcasts/{room}/captions"
        self._secret, self._room = secret, room
        self._changed: dict[str, dict] = {}
        self._spoken_at: dict[str, float] = {}
        self._http = aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=5))
        self._task = asyncio.create_task(self._run())

    def add(self, caption: Caption) -> None:
        body = asdict(caption)
        for name in ("source_final", "translation_final", "missed"):  # 通話中の表示だけに使う
            del body[name]
        body["spoken_at"] = self._spoken_at.setdefault(caption.id, time.time())
        self._changed[caption.id] = body

    async def aclose(self) -> None:
        self._task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await self._task
        try:
            async with asyncio.timeout(CLOSE_SECONDS):
                while not await self._flush():
                    await asyncio.sleep(0.5)
        except TimeoutError:
            log.error("%d captions could not be saved", len(self._changed))
        await self._http.close()

    async def _run(self) -> None:
        while True:
            await asyncio.sleep(FLUSH_SECONDS)
            await self._flush()

    async def _flush(self) -> bool:
        """すべて送れたらTrue。"""
        size = MAX_BATCH
        while self._changed:
            batch = dict(list(self._changed.items())[:size])
            try:
                async with self._http.post(self._url, json=list(batch.values()),
                                           headers=authorization(self._secret, self._room,
                                                                  "captions")) as r:
                    if r.status in REFUSED and size > 1:
                        size = 1  # どれか1件のために、残りまで保存できなくならないように、分けて送る
                        continue
                    if r.status in REFUSED:
                        log.error("the API refused a caption: %d", r.status)
                    else:
                        r.raise_for_status()
            except (aiohttp.ClientError, TimeoutError) as e:
                log.warning("failed to save captions: %s", e)
                return False
            for id, body in batch.items():
                if self._changed.get(id) is body:  # 送っている間に変わった字幕は、もう一度送る
                    del self._changed[id]
        return True
