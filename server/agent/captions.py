"""原文と訳文を1つの字幕にまとめる。

Geminiは原文と訳文を別々に送り、どの訳がどの原文のものかは示さない。届いた順に組み合わせ、
訳されないまま時間が過ぎた原文は飛ばす。
"""

import json
from collections.abc import Callable
from dataclasses import asdict, dataclass, field

from .glossary import Glossary

TOPIC = "caption"
STALE_SECONDS = 12.0


@dataclass
class Caption:
    """字幕1件。変わるたびに全文を送るので、途中が届かなくても次で揃う。"""

    id: str
    speaker: str       # 発言者のID
    source_language: str
    language: str      # 訳の言語
    source: str = ""
    source_final: bool = False
    translation: str = ""
    translation_final: bool = False
    terms: list[dict] = field(default_factory=list)


class CaptionBuilder:
    def __init__(self, *, key: str, speaker: str, source_language: str, language: str,
                 glossary: Glossary, send: Callable[[Caption], None],
                 now: Callable[[], float]) -> None:
        self._key, self._speaker = key, speaker
        self._source_language, self._language = source_language, language
        self._glossary, self._send, self._now = glossary, send, now
        self._count = 0
        self._waiting: list[tuple[Caption, float]] = []  # 訳がまだ付いていない原文と更新時刻
        self._hearing: Caption | None = None
        self._speaking: Caption | None = None

    def _new(self) -> Caption:
        self._count += 1
        return Caption(f"{self._key}-{self._count}", self._speaker, self._source_language,
                       self._language)

    def on_source(self, text: str, final: bool) -> None:
        if self._hearing is None:
            if not text.strip():
                return
            self._hearing = self._new()
            self._waiting.append((self._hearing, self._now()))
        caption = self._hearing
        if text.strip():
            caption.source = text.strip()
        caption.source_final = final
        caption.terms = self._glossary.find(caption.source, self._source_language, self._language)
        self._waiting = [(c, self._now() if c is caption else t) for c, t in self._waiting]
        if final:
            self._hearing = None
        self._send(caption)

    def on_translation(self, text: str, final: bool) -> None:
        if self._speaking is None:
            if not text.strip():
                return
            fresh = [(c, t) for c, t in self._waiting if self._now() - t < STALE_SECONDS]
            self._speaking = fresh[0][0] if fresh else self._new()
            self._waiting = fresh[1:]
        caption = self._speaking
        if text.strip():
            caption.translation = text.strip()
        caption.translation_final = final
        if final:
            self._speaking = None
        self._send(caption)


def encode(caption: Caption) -> str:
    return json.dumps({"v": 1} | asdict(caption), ensure_ascii=False, separators=(",", ":"))
