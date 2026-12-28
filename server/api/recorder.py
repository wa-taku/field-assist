"""録画係に録画を頼み、様子を見て、期限の過ぎた録画・字幕を削除する。

録画係（recorder/）は、頼まれた録画をAPIに聞きに来て、録っている間は様子を知らせ続ける。
"""

import asyncio
import logging
import time

from .jobs import RecorderJob
from .storage import Storage
from .store import Store

log = logging.getLogger("recorder")

RETRY_SECONDS = 30
PREPARE_SECONDS = 5  # 保存先につながらないとき、通話の処理を長く待たせない
LOST_SECONDS = 15    # 録画係から、これだけ知らせがなければ、落ちたとみなして録り直す
CLAIM_SECONDS = 5    # 頼んでから、これだけ引き受け手がいなければ、録画係のジョブを起動する
LAUNCH_SECONDS = 60  # 起動してから、もう一度起動するまで待つ時間


class Recorder:
    def __init__(self, store: Store, storage: Storage | None, job: RecorderJob | None) -> None:
        self._store, self._storage, self._job = store, storage, job
        self._tasks: set[asyncio.Task] = set()
        self._retry_at: dict[str, float] = {}
        self._launch_at: dict[str, float] = {}
        self._since = time.monotonic()

    def poke(self, broadcast_id: str) -> None:
        """入退室などをきっかけに、待たせずに録画の状態を合わせる。"""
        if self._storage is not None:
            self._spawn(self._reconcile_safely(broadcast_id))

    def warm_up(self, broadcast_id: str) -> None:
        """録画する配信が始まったら、支援者が入る前に録画係を起動しておく。起動に時間がかかるため。"""
        if self._job:
            self._launch_at[broadcast_id] = time.monotonic() + LAUNCH_SECONDS
            self._spawn(self._launch())

    async def idle(self) -> None:
        while self._tasks:
            await asyncio.gather(*self._tasks)

    async def sweep(self) -> None:
        if self._storage is None:
            return
        now = time.monotonic()
        self._launch_at = {id: at for id, at in self._launch_at.items() if at > now}
        for broadcast_id in await self._store.broadcasts_to_record():
            await self._reconcile_safely(broadcast_id)

    def _spawn(self, work) -> None:
        task = asyncio.create_task(work)
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def _reconcile_safely(self, broadcast_id: str) -> None:
        try:
            await self.reconcile(broadcast_id)
        except Exception:  # 録画の失敗で、通話や見回りを止めない
            log.exception("failed to update the recording of %s", broadcast_id)

    async def reconcile(self, broadcast_id: str) -> None:
        now = time.monotonic()
        launch = False
        async with self._store.exclusive(broadcast_id) as c:
            # 起動した直後は、APIが止まっていた間の知らせを受け取れていないだけかもしれない
            if now - self._since > LOST_SECONDS:
                for r in await self._store.lose_recordings(c, broadcast_id, LOST_SECONDS):
                    log.error("the recorder of %s (%s) is gone: %s", r["id"], broadcast_id, r["state"])
                    launch = self._job is not None  # 引き受け手がいないと分かっているので、すぐ起動する
            plan = await self._store.recording_plan(c, broadcast_id)
            if plan is None:
                return  # 録画を残さない配信
            if not plan.keep:
                launch = False
                await self._store.stop_recordings(c, broadcast_id)
                self._retry_at.pop(broadcast_id, None)
            elif plan.start:
                if self._retry_at.get(broadcast_id, 0) > now:
                    return
                self._retry_at[broadcast_id] = now + RETRY_SECONDS  # 失敗しても、すぐには繰り返さない
                async with asyncio.timeout(PREPARE_SECONDS):
                    await self._storage.prepare()
                await self._store.request_recording(c, broadcast_id)
            elif (plan.unclaimed is not None and plan.unclaimed >= CLAIM_SECONDS
                  and self._launch_at.get(broadcast_id, 0) <= now):
                launch = True
        if launch:
            self._launch_at[broadcast_id] = now + LAUNCH_SECONDS
            await self._launch()

    async def _launch(self) -> None:
        if self._job is None:
            log.warning("no recorder has taken the recording; is recorder.main running?")
            return
        try:
            await self._job.start()
        except Exception:
            log.exception("failed to start the recorder job; will retry")

    async def purge(self) -> None:
        """期限の過ぎたものを消す。途中で失敗したら、次の回でやり直す。"""
        await self._store.purge_captions()
        if self._storage is None:
            return
        for broadcast_id in await self._store.expired_recordings():
            await self._storage.delete_all(f"{broadcast_id}/")
            await self._store.forget_recordings(broadcast_id)
            log.info("recordings deleted: %s", broadcast_id)
