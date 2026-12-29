"""終わった通話の要約と作業報告を、順に作る。

字幕を残す設定の通話だけが対象。まとめは字幕から作った写しなので、字幕と同じときに消す。
"""

import logging

from agent.glossary import GLOSSARY, load_scenes

from .config import SummaryConfig
from .store import Store
from .summarizer import Call, Model, SummaryError, create_model, summarize

log = logging.getLogger("reports")


class Reporter:
    def __init__(self, store: Store, config: SummaryConfig | None, model: Model | None = None) -> None:
        self._store = store
        self._model = model or (create_model(config) if config else None)
        self._settings = {s["id"]: s["setting"] for s in load_scenes(GLOSSARY)}

    async def work(self) -> None:
        """待っている通話がなくなるまで、1つずつ作る。"""
        while self._model and (work := await self._store.claim_report()):
            await self._make(work)

    async def _make(self, work: dict) -> None:
        broadcast_id, content = work["broadcast_id"], None
        try:
            captions = await self._store.captions(broadcast_id)
            if captions:  # 作り始める前に消されていなければ
                content = await summarize(self._model, Call(
                    captions, work["broadcaster_id"], work["languages"],
                    self._settings.get(work["scene"], "")))
        except SummaryError as e:
            log.error("no report for %s: %s", broadcast_id, e)
        except Exception as e:  # 例外の文には会話の内容が入りうるので、種類だけを記録する
            log.error("no report for %s: %s", broadcast_id, type(e).__name__)
        if await self._store.finish_report(broadcast_id, work["attempts"], content, self._model.name):
            log.info("report of %s: %s", broadcast_id, "saved" if content else "failed")

    async def aclose(self) -> None:
        if self._model:
            await self._model.aclose()
