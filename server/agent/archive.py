"""字幕の履歴を残す設定の通話で、字幕をAPIに送って保存する。"""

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
CLOSE_SECONDS = 8  # 通話が終わった後、残りを送り切るまで待つ時間
AUDIENCE = "captions"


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
        while self._changed:
            batch = dict(list(self._changed.items())[:MAX_BATCH])
            now = int(time.time())
            token = jwt.encode({"sub": self._room, "aud": AUDIENCE, "iat": now, "exp": now + 60},
                               self._secret, algorithm="HS256")
            try:
                async with self._http.post(self._url, json=list(batch.values()),
                                           headers={"authorization": f"Bearer {token}"}) as r:
                    r.raise_for_status()
            except (aiohttp.ClientError, TimeoutError) as e:
                log.warning("failed to save captions: %s", e)
                return False
            for id, body in batch.items():
                if self._changed.get(id) is body:  # 送っている間に変わった字幕は、もう一度送る
                    del self._changed[id]
        return True
