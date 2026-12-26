"""用語集の読み込み、Geminiへの指示文、原文からの用語の検出。"""

import json
import re
import unicodedata
from pathlib import Path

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


class Glossary:
    def __init__(self, terms: list[dict]) -> None:
        self._terms = terms[:MAX_TERMS]

    @classmethod
    def load(cls, path: str | Path) -> "Glossary":
        return cls(json.loads(Path(path).read_text("utf-8"))["terms"])

    def instruction(self, src: str, tgt: str) -> str | None:
        lines = [
            f'Keep "{t[src]}" untranslated.' if t[src] == t[tgt]
            else f'Always translate "{t[src]}" as "{t[tgt]}".'
            for t in self._terms if t.get(src) and t.get(tgt)]
        return "Glossary for on-site equipment maintenance:\n" + "\n".join(lines) if lines else None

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
