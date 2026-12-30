"""用語集と作業の場面の読み込み、Geminiへの指示文、原文からの用語の検出。"""

import json
import os
import re
import unicodedata
from pathlib import Path

GLOSSARY = os.environ.get("GLOSSARY_PATH") or Path(__file__).parent.parent / "glossary.json"
MAX_TERMS = 100  # 多すぎると守られにくくなるため、1回の通話で渡す数を制限する


def _normalize(text: str) -> str:
    return unicodedata.normalize("NFKC", text).lower()


def contains(text: str, phrase: str) -> bool:
    """空白・記号・英語の複数形の違いを無視して、語句が含まれるかを調べる。"""
    text, phrase = _normalize(text), _normalize(phrase)
    if re.search(r"[^\W\d_a-z]", phrase):  # 日本語や中国語
        squash = lambda s: re.sub(r"[\W_]+", "", s)
        return squash(phrase) in squash(text)
    words = re.findall(r"[a-z0-9]+", phrase)
    body = r"[^a-z0-9]*".join(map(re.escape, words))
    return bool(words) and bool(
        re.search(rf"(?<![a-z]){body}(?:s|es)?(?![a-z])", text, re.ASCII))


def _rule(term: dict, src: str, tgt: str) -> str:
    """用語の訳し方の指示。片方の言語でしか登録していない用語は、英語の訳で意味を伝える。"""
    said, wanted, meaning = term.get(src), term.get(tgt), term.get("en")
    if said and wanted:
        return (f'Keep "{said}" untranslated.' if said == wanted
                else f'Always translate "{said}" as "{wanted}".')
    if said and meaning:
        return f'"{said}" means "{meaning}" in English. Translate that meaning.'
    if wanted and meaning:
        return f'For the technical term "{meaning}" (in English), always say "{wanted}".'
    return ""


def load_scenes(path: str | Path) -> list[dict]:
    """配信を始める前に選べる、作業の場面。"""
    return json.loads(Path(path).read_text("utf-8"))["scenes"]


class Glossary:
    """1回の通話で使う用語と、その通話の背景。"""

    def __init__(self, terms: list[dict], setting: str = "", topic: str = "") -> None:
        self._terms = terms[:MAX_TERMS]
        self._setting, self._topic = setting, " ".join(topic.split())

    @classmethod
    def load(cls, path: str | Path, scene: str | None = None, topic: str = "") -> "Glossary":
        """sceneを選ぶと、その場面だけの用語を加える。同じ言葉でも、場面によって訳が違うため。"""
        terms = json.loads(Path(path).read_text("utf-8"))["terms"]
        own = [t for t in terms if scene in t.get("scenes", [])]
        common = [t for t in terms if "scenes" not in t]
        setting = next((s["setting"] for s in load_scenes(path) if s["id"] == scene), "")
        return cls(own + common, setting, topic)

    def with_setting(self, setting: str) -> "Glossary":
        return Glossary(self._terms, setting, self._topic)

    def instruction(self, src: str, tgt: str) -> str:
        """Geminiに渡せるのは、訳し方の指示だけ。訳す以外のことを頼むと、訳が悪くなることがある。"""
        lines = ["This is a live video call between a worker on site and a remote supporter."]
        if self._setting:
            lines.append(f"Setting: {self._setting}")
        if self._topic:
            lines.append(f'What they will talk about, in the worker\'s words: "{self._topic}"')
        if self._setting or self._topic:
            lines.append("Choose the meaning of ambiguous words and jargon that fits this call.")
        lines.append('Never drop numbers, units, negations, or conditions such as "yet", "until" '
                     'and "only".')
        if src == "ja":  # 動詞が最後に来るので、早く訳し始めると、依頼が報告に、「外す」が「付ける」になる
            lines.append("Japanese puts the verb at the end: wait for it before choosing the verb. "
                         "Translate requests (…てください) as requests, never as statements.")
        lines += [line for t in self._terms if (line := _rule(t, src, tgt))]
        return "\n".join(lines)

    def vocabulary(self, language: str) -> list[str]:
        """ほかの言語の呼び方と、その言語での呼び方。"""
        return [f'{" / ".join(others)} = {t[language]}' for t in self._terms if t.get(language)
                and (others := [t[code] for code in ("ja", "en", "zh")
                                if code != language and t.get(code) and t[code] != t[language]])]

    def words(self, language: str) -> list[str]:
        """その言語での用語。聞き取りの手がかりに使う。"""
        return [w for t in self._terms if t.get(language)
                for w in (t[language], *t.get("also", {}).get(language, []))]

    def find(self, text: str, src: str, tgt: str) -> list[dict]:
        """原文に出てきた用語と、登録済みの訳を返す（用語カード）。"""
        found = []
        for t in self._terms:
            if t.get(src) and t.get(tgt):
                if any(contains(text, w) for w in [t[src], *t.get("also", {}).get(src, [])]):
                    found.append({"source": t[src], "target": t[tgt]})
        # 「冷却水ポンプ」が見つかったときに、その一部の「ポンプ」は出さない
        return [f for f in found
                if not any(f is not g and f["source"] in g["source"] for g in found)]
