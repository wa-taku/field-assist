"""録画の開始・停止・結果の確認と、期限の過ぎた録画・字幕の削除。"""

import asyncio
import logging
import time

from .livekit_gateway import LiveKitGateway
from .storage import Storage
from .store import Store

log = logging.getLogger("recorder")

RETRY_SECONDS = 30
PREPARE_SECONDS = 5  # 保存先につながらないとき、通話の処理を長く待たせない


class Recorder:
    def __init__(self, store: Store, livekit: LiveKitGateway, storage: Storage | None,
                 can_record: bool) -> None:
        self._store, self._livekit, self._storage = store, livekit, storage
        self._can_record = can_record
        self._tasks: set[asyncio.Task] = set()
        self._retry_at: dict[str, float] = {}

    def poke(self, broadcast_id: str) -> None:
        """入退室などをきっかけに、待たせずに録画の状態を合わせる。"""
        if self._storage is None:
            return
        task = asyncio.create_task(self._reconcile_safely(broadcast_id))
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def idle(self) -> None:
        while self._tasks:
            await asyncio.gather(*self._tasks)

    async def sweep(self) -> None:
        if self._storage is None:
            return
        for broadcast_id in await self._store.broadcasts_to_record():
            await self._reconcile_safely(broadcast_id)

    async def _reconcile_safely(self, broadcast_id: str) -> None:
        try:
            await self.reconcile(broadcast_id)
        except Exception:  # 録画の失敗で、通話や見回りを止めない
            log.exception("failed to update the recording of %s", broadcast_id)

    async def reconcile(self, broadcast_id: str) -> None:
        async with self._store.exclusive(broadcast_id) as c:
            if await self._store.recording_plan(c, broadcast_id) is None:
                return  # 録画を残さない配信
            recordings = await self._livekit.recordings(broadcast_id)
            for r in await self._store.save_recordings(c, broadcast_id, recordings):
                if r.state == "failed":
                    log.error("recording %s of %s failed: %s", r.id, broadcast_id, r.error)
                else:
                    log.info("recording %s of %s: %s", r.id, broadcast_id, r.state)
            plan = await self._store.recording_plan(c, broadcast_id)
            if not plan.keep:
                for r in recordings:
                    if r.state == "recording":
                        await self._livekit.stop_recording(r.id)
                self._retry_at.pop(broadcast_id, None)
            elif plan.start and self._can_record:
                now = time.monotonic()
                if self._retry_at.get(broadcast_id, 0) > now:
                    return
                self._retry_at[broadcast_id] = now + RETRY_SECONDS  # 失敗しても、すぐには繰り返さない
                async with asyncio.timeout(PREPARE_SECONDS):
                    await self._storage.prepare()
                started = await self._livekit.start_recording(
                    broadcast_id, plan.broadcaster_id, plan.portrait)
                await self._store.save_recordings(c, broadcast_id, [started])

    async def purge(self) -> None:
        """期限の過ぎたものを消す。途中で失敗したら、次の回でやり直す。"""
        await self._store.purge_captions()
        if self._storage is None:
            return
        for broadcast_id in await self._store.expired_recordings():
            await self._storage.delete_all(f"{broadcast_id}/")
            await self._store.forget_recordings(broadcast_id)
            log.info("recordings deleted: %s", broadcast_id)
