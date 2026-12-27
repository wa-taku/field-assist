"""原文と訳文を1つの字幕にまとめる。

Geminiは原文と訳文を別々に送り、どの訳がどの原文のものかは示さない。区切りの数も一致しないため、
訳が追いつくまでに続けて話した分は、1つの字幕にまとめる。1文ずつ対応させると、1つずれただけで
その後の訳がすべて別の原文に付いてしまう。
"""

import json
import unicodedata
from collections.abc import Callable
from dataclasses import asdict, dataclass, field

from .glossary import Glossary

TOPIC = "caption"
MISSED_SECONDS = 6.0  # 話し終えてからこの時間、訳が出なければ「訳せなかった」と知らせる
LATE_SECONDS = 15.0  # 「訳せなかった」と知らせた後でも、この時間までに届いた訳は、その発言に付ける
SETTLED_SECONDS = 2.0  # 訳が止まってからこの時間がたてば、区切りの数が合わなくても訳し終えたとみなす
LONG_WIDTH = 200  # 話し続けているときに、次の字幕へ移る長さ（半角の文字数）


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
    missed: bool = False  # 待っても訳が出なかった
    terms: list[dict] = field(default_factory=list)


@dataclass
class _Turn:
    """1つの字幕になる、ひと続きの発言。"""

    caption: Caption
    sources: list[str] = field(default_factory=list)
    translations: list[str] = field(default_factory=list)
    heard_at: float = 0.0
    translated_at: float = 0.0

    def owes(self, now: float) -> bool:
        """まだ訳が届くはずか。"""
        return len(self.sources) > len(self.translations) and self.recent(now)

    def recent(self, now: float) -> bool:
        limit = MISSED_SECONDS if self.caption.translation else LATE_SECONDS
        return now - max(self.heard_at, self.translated_at) < limit

    def done(self, now: float) -> bool:
        """次に話したことを、別の字幕にしてよいか。"""
        c = self.caption
        if not c.translation:
            return now - self.heard_at >= MISSED_SECONDS
        return c.translation_final and (len(self.translations) >= len(self.sources)
                                        or now - self.translated_at >= SETTLED_SECONDS)


def _width(text: str) -> int:
    return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in text)


class CaptionBuilder:
    def __init__(self, *, key: str, speaker: str, source_language: str, language: str,
                 glossary: Glossary, send: Callable[[Caption], None],
                 now: Callable[[], float]) -> None:
        self._key, self._speaker = key, speaker
        self._source_language, self._language = source_language, language
        self._glossary, self._send, self._now = glossary, send, now
        self._count = 0
        self._turns: list[_Turn] = []  # 訳がまだ届くかもしれない発言。最後が最新
        self._hearing: _Turn | None = None
        self._speaking: _Turn | None = None

    def _open(self) -> _Turn:
        self._count += 1
        turn = _Turn(Caption(f"{self._key}-{self._count}", self._speaker, self._source_language,
                             self._language), heard_at=self._now(), translated_at=self._now())
        self._turns = [*self._turns[-2:], turn]
        return turn

    def on_source(self, text: str, final: bool) -> None:
        now, text = self._now(), text.strip()
        turn = self._hearing
        if turn is None:
            if not text:
                return
            turn = self._turns[-1] if self._turns else None
            if turn is None or turn.done(now):
                self._turns.clear()  # 前の発言には、もう訳を付けない
                turn = self._open()
            elif _width(turn.caption.source) >= LONG_WIDTH:
                turn = self._open()
            turn.sources.append("")
            self._hearing = turn
        if text:
            turn.sources[-1] = text
        turn.heard_at = now
        caption = turn.caption
        caption.source = " ".join(filter(None, turn.sources))
        caption.source_final = final
        caption.terms = self._glossary.find(caption.source, self._source_language, self._language)
        if final:
            self._hearing = None
        self._send(caption)

    def on_translation(self, text: str, final: bool) -> None:
        now, text = self._now(), text.strip()
        turn = self._speaking
        if turn is None:
            if not text:
                return
            turn = next((t for t in self._turns if t.owes(now)), None)
            if turn is None and self._turns and self._turns[-1].recent(now):
                turn = self._turns[-1]
            turn = turn or self._open()
            turn.translations.append("")
            self._speaking = turn
        if text:
            turn.translations[-1] = text
        turn.translated_at = now
        caption = turn.caption
        caption.translation = " ".join(filter(None, turn.translations))
        caption.translation_final, caption.missed = final, False
        if final:
            self._speaking = None
        self._send(caption)

    def check_missed(self) -> int:
        """待っても訳が出ない発言に印を付け、その数を返す。ときどき呼ぶ。"""
        missed = [t.caption for t in self._turns
                  if t.caption.source_final and not t.caption.translation and not t.caption.missed
                  and self._now() - t.heard_at >= MISSED_SECONDS]
        for caption in missed:
            caption.missed = True
            self._send(caption)
        return len(missed)


def encode(caption: Caption) -> str:
    return json.dumps({"v": 1} | asdict(caption), ensure_ascii=False, separators=(",", ":"))
