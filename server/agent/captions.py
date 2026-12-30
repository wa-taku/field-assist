"""原文と訳文を1つの字幕にまとめる。

Geminiは原文と訳文を別々に送り、どの訳がどの原文のものかは示さない。文の数も一致するとは限らないため、
訳が追いつくまでに続けて話した分は、1つの字幕にまとめる。1文ずつ対応させると、1つずれただけで
その後の訳がすべて別の原文に付いてしまう。

LiveKitの部品は、文字が1秒届かないところで区切る。続けて話すと、文の途中で切れ、次の文の出だしが
前の文に付くので、文末の記号で区切り直す。
"""

import json
import math
import re
import unicodedata
from collections import deque
from collections.abc import Callable
from dataclasses import asdict, dataclass, field
from difflib import SequenceMatcher
from functools import cache

import opencc

from . import languages
from .glossary import Glossary

TOPIC = "caption"
MISSED_TOPIC = "missed_caption"  # 通信が切れていた人に、後から渡す字幕
MISSED_SECONDS = 6.0  # 話し終えてからこの時間、訳が出なければ「訳せなかった」と知らせる
LATE_SECONDS = 15.0  # 「訳せなかった」と知らせた後でも、この時間までに届いた訳は、その発言に付ける
QUIET_SECONDS = 1.0  # 文の数が合っても、この時間は訳の続きを待つ。1文が2文に訳されることがある
SETTLED_SECONDS = 2.0  # 訳が止まってからこの時間がたてば、文の数が合わなくても訳し終えたとみなす
JOIN_SECONDS = 2.5  # 文末の記号がないまま途切れても、この時間までに届いた文字は同じ文の続きとみなす
UNTRANSLATED_SECONDS = 2.5  # 訳す必要のない発言だと決めるまで、訳を待つ時間
RECENT_SECONDS = 6.0  # マイクが拾ったほかの人の声かを、この時間までさかのぼって調べる
LONG_WIDTH = 100  # 話し続けているときに、次の字幕へ移る長さ（半角の文字数）

# 文末。小数点（0.35）と、「No. 3」のような略語は除く
_END = re.compile(r"""[。！？!?។။।۔؟։።]+["'”’」』）)]*|(?<!\d)(?<!\bNo)(?<!\bMr)(?<!\bMs)(?<!\bDr)\.(?=\s|$)"""
                  r"""|(?<=\d)\.(?=\s+\D)""")
_CJK = r"\u3000-\u30ff\u3400-\u9fff\uff01-\uff60"
_TOKEN = re.compile(r"[\[<][a-z][a-z_-]*(?:[\]>]|$)")  # 「[catch-up>」のような、Gemini内部の印
_GAP = re.compile(rf"(?<=[{_CJK}])\s+|\s+(?=[{_CJK}])")


@cache
def _convert(config: str) -> Callable[[str], str]:
    return opencc.OpenCC(config).convert


def has_words(text: str) -> bool:
    """言葉を含むか。記号や、Gemini内部の印だけならFalse。"""
    return any(c.isalnum() for c in _TOKEN.sub("", text))


def tidy(text: str, language: str) -> str:
    """Geminiの文字起こしを、読みやすい形に揃える。

    日本語と中国語には、単語の間に空白が入る。中国語は、設定と違う字体で届くことがある。
    """
    text = _GAP.sub("", " ".join(_TOKEN.sub("", text).split()))
    if languages.base(language) == "zh" and not re.search(r"[\u3040-\u30ff]", text):
        # 日本語の漢字は変えない。繁体字の文は、簡体字と同じ形の字（后、里など）まで変えない
        simplified = _convert("t2s")(text)
        if language == "zh":
            return simplified
        if simplified == text:
            return _convert("s2t")(text)
    return text


def count_sentences(text: str) -> int:
    return len(_END.findall(text.strip()))


def already_in(text: str, source: str, target: str, detected: str | None = None) -> bool:
    """訳す先の言語で話した言葉か。Geminiの判定がなければ、文字の種類で見分ける。"""
    spoken = languages.base(detected)
    if spoken in (languages.base(source), languages.base(target)):
        return spoken == languages.base(target)
    return languages.written_in(text, source, target, share=0) is True


def same_words(text: str, others: list[str], share: float = 0.6) -> bool:
    """ほかの言葉と、ほとんど同じか。聞き取り方の細かな違いは無視する。"""
    letters = lambda s: "".join(c for c in s.lower() if c.isalnum())
    text, said = letters(text), letters("".join(others))
    blocks = SequenceMatcher(None, text, said, autojunk=False).get_matching_blocks()
    return bool(text) and sum(b.size for b in blocks if b.size > 1) >= len(text) * share


class _Sentences:
    """途中まで届いた文字を、文に分ける。"""

    def __init__(self) -> None:
        self._text = ""  # いまの区切りで、これまでに届いた文字
        self._used = 0  # そのうち、文に分け終えた長さ
        self._held = ""  # 文末の記号がないまま、前の区切りで途切れた文
        self._open = False  # 文の途中か
        self._at = -math.inf

    def push(self, text: str, final: bool, now: float) -> list[tuple[str, bool, bool]]:
        """変わった文を、（文の全文、新しい文か、話し終えたか）で返す。"""
        text = text.strip()
        if text and not self._text and now - self._at >= JOIN_SECONDS:
            self._held, self._open = "", False
        if text:
            self._text, self._at = text, now
        changed, rest = [], self._text[self._used:]
        while end := _END.search(rest):
            changed.append((f"{self._held} {rest[:end.end()]}", not self._open, True))
            self._used += end.end()
            self._held, self._open, rest = "", False, rest[end.end():]
        if rest.strip():
            changed.append((f"{self._held} {rest}", not self._open, final))
            self._open = True
        if final:
            if rest.strip():
                self._held = f"{self._held} {rest}"
                if rest.rstrip().endswith("."):  # 「number 3.」のように、数字で終わる文
                    self._held, self._open = "", False
            self._text, self._used = "", 0
        return changed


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
    untranslated: bool = False  # 訳す先の言語で話しているので、訳は届かない見込み
    settled: bool = False  # そのまま字幕にすると決めた
    shown: bool = False  # 途中まで字幕に出した

    def owes(self, now: float) -> bool:
        """まだ訳が届くはずか。"""
        return (not self.untranslated and len(self.sources) > len(self.translations)
                and self.recent(now))

    def recent(self, now: float) -> bool:
        limit = MISSED_SECONDS if self.caption.translation else LATE_SECONDS
        return now - max(self.heard_at, self.translated_at) < limit

    def done(self, now: float) -> bool:
        """次に話したことを、別の字幕にしてよいか。"""
        if not self.caption.translation:
            return now - self.heard_at >= MISSED_SECONDS
        enough = len(self.translations) >= len(self.sources)
        return now - self.translated_at >= (QUIET_SECONDS if enough else SETTLED_SECONDS)


def _width(text: str) -> int:
    return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in text)


class CaptionBuilder:
    def __init__(self, *, key: str, speaker: str, source_language: str, language: str,
                 glossary: Glossary, send: Callable[[Caption], None], now: Callable[[], float],
                 heard_nearby: Callable[[], list[str]] = list) -> None:
        """heard_nearbyは、訳す先の言語で最近話された言葉と、流れた訳を返す。"""
        self._key, self._speaker = key, speaker
        self._source_language, self._language = source_language, language
        self._glossary, self._send, self._now = glossary, send, now
        self._heard_nearby = heard_nearby
        self._recent: deque[_Turn] = deque(maxlen=6)
        self._count = 0
        self._turns: list[_Turn] = []  # 訳がまだ届くかもしれない発言。最後が最新
        self._heard, self._said = _Sentences(), _Sentences()
        self._hearing: _Turn | None = None  # いまの原文が入る字幕
        self._speaking: _Turn | None = None  # いまの訳文が入る字幕

    def _open(self) -> _Turn:
        self._count += 1
        turn = _Turn(Caption(f"{self._key}-{self._count}", self._speaker, self._source_language,
                             self._language), heard_at=self._now(), translated_at=self._now())
        self._turns = [*self._turns[-2:], turn]
        self._recent.append(turn)
        return turn

    def recent_words(self, *, translated: bool) -> list[str]:
        """最近の発言の、原文または訳文。"""
        since = self._now() - RECENT_SECONDS
        if translated:
            return [t.caption.translation for t in self._recent if t.translated_at >= since]
        return [t.caption.source for t in self._recent if t.heard_at >= since]

    def on_source(self, text: str, final: bool, language: str | None = None) -> None:
        now = self._now()
        for sentence, new, ended in self._heard.push(text, final, now):
            untranslated = already_in(sentence, self._source_language, self._language, language)
            if new or self._hearing is None:
                turn = self._turns[-1] if self._turns else None
                if turn is None or turn.done(now):
                    self._turns.clear()  # 前の発言には、もう訳を付けない
                    turn = self._open()
                elif (_width(turn.caption.source) >= LONG_WIDTH
                      or turn.untranslated != untranslated):
                    turn = self._open()
                turn.sources.append("")
                self._hearing = turn
            turn = self._hearing
            turn.sources[-1], turn.heard_at = sentence, now
            turn.untranslated = untranslated and not turn.caption.translation
            caption = turn.caption
            caption.source = tidy(" ".join(turn.sources), self._source_language)
            caption.source_final = ended
            caption.terms = self._glossary.find(caption.source, self._source_language,
                                                self._language)
            if not turn.untranslated:  # 訳す必要のない発言は、check_missedで扱いを決める
                turn.shown = True
                self._send(caption)

    def on_translation(self, text: str, final: bool) -> None:
        now = self._now()
        for sentence, new, ended in self._said.push(text, final, now):
            if new or self._speaking is None:
                turn = next((t for t in self._turns if t.owes(now)), None)
                if turn is None and self._turns and self._turns[-1].recent(now):
                    turn = self._turns[-1]
                turn = turn or self._open()
                turn.translations.append("")
                self._speaking = turn
            turn = self._speaking
            turn.translations[-1], turn.translated_at = sentence, now
            turn.untranslated = False
            caption = turn.caption
            caption.translation = tidy(" ".join(turn.translations), self._language)
            caption.translation_final, caption.missed = ended, False
            self._send(caption)

    def check_missed(self) -> int:
        """待っても訳が出ない発言に印を付け、その数を返す。ときどき呼ぶ。"""
        self._settle_untranslated()
        missed = [t.caption for t in self._turns if not t.untranslated
                  and t.caption.source_final and not t.caption.translation and not t.caption.missed
                  and self._now() - t.heard_at >= MISSED_SECONDS]
        for caption in missed:
            caption.missed = True
            self._send(caption)
        return len(missed)

    def _settle_untranslated(self) -> None:
        """訳す先の言語で話した発言は、そのまま字幕にする。マイクが拾ったほかの人の声なら出さない。"""
        for turn in [t for t in self._turns if t.untranslated and not t.settled
                     and self._now() - t.heard_at >= UNTRANSLATED_SECONDS]:
            if self._hearing is turn:
                self._hearing = None  # 続きは、別の字幕として扱う
            caption = turn.caption
            if not turn.shown and same_words(caption.source, self._heard_nearby()):
                self._turns.remove(turn)
                continue
            turn.settled = True
            caption.translation = tidy(caption.source, self._language)
            caption.source_final = caption.translation_final = True
            self._send(caption)


class UtteranceCaptions:
    """発言ごとに字幕を分ける。前の発言の訳が、次の発言に付くことがない。"""

    def __init__(self, make: Callable[[int], CaptionBuilder]) -> None:
        self._make = make
        self._builders: dict[int, CaptionBuilder] = {}

    def __getitem__(self, number: int) -> CaptionBuilder:
        if number not in self._builders:
            self._builders[number] = self._make(number)
            for old in sorted(self._builders)[:-6]:  # もう訳は届かない
                del self._builders[old]
        return self._builders[number]

    def recent_words(self, *, translated: bool) -> list[str]:
        return [w for b in self._builders.values() for w in b.recent_words(translated=translated)]

    def check_missed(self) -> int:
        return sum(b.check_missed() for b in self._builders.values())


def encode(caption: Caption) -> str:
    return json.dumps({"v": 1} | asdict(caption), ensure_ascii=False, separators=(",", ":"))
