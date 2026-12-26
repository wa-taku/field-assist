"""翻訳結果の自動採点。用語・数値は合否、否定は「人が確認すべきか」だけを判定する。"""

import re
import unicodedata

LANGS = ("ja", "en", "zh")


def normalize(text: str) -> str:
    text = unicodedata.normalize("NFKC", text).lower().replace("’", "'")
    return re.sub(r"(?<=\d),(?=\d{3}(?!\d))", "", text)  # 12,000 -> 12000


def contains(text: str, phrase: str) -> bool:
    """空白・記号・英語の複数形の違いを無視して、語句が含まれるかを調べる。"""
    text, phrase = normalize(text), normalize(phrase)
    if phrase.isascii() or not re.search(r"[^\W\d_a-z]", phrase):
        words = re.findall(r"[a-z0-9]+", phrase)
        body = r"[^a-z0-9]*".join(map(re.escape, words))
        return bool(re.search(rf"(?<![a-z]){body}(?:s|es)?(?![a-z])", text, re.ASCII))
    squash = lambda s: re.sub(r"[\W_]+", "", s)
    return squash(phrase) in squash(text)


# ---- 数値 ----

_CJK_DIGIT = {c: i for i, c in enumerate("零一二三四五六七八九")} | {"〇": 0, "两": 2}
_CJK_UNIT = {"十": 10, "百": 100, "千": 1000}
_EN = {w: i for i, w in enumerate(
    "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen "
    "fifteen sixteen seventeen eighteen nineteen".split())}
_EN |= {w: (i + 2) * 10 for i, w in enumerate(
    "twenty thirty forty fifty sixty seventy eighty ninety".split())}


def _parse_cjk(run: str) -> float | None:
    if "点" in run:
        whole, _, frac = run.partition("点")
        digits = "".join(str(_CJK_DIGIT[c]) if c in _CJK_DIGIT else c for c in frac)
        base = _parse_cjk(whole) if whole else 0.0
        return None if base is None or not digits.isdigit() else base + float(f"0.{digits}")
    total = section = 0.0
    current: float | None = None
    for token in re.findall(r"\d+(?:\.\d+)?|.", run):
        if token in _CJK_DIGIT:
            d = _CJK_DIGIT[token]
            current = d if current is None else current * 10 + d
        elif token in _CJK_UNIT:
            section += (1 if current is None else current) * _CJK_UNIT[token]
            current = None
        elif token == "万":
            total += (section + (current or 0) or 1) * 10000
            section, current = 0.0, None
        elif token[0].isdigit():
            current = float(token)
        else:
            return None
    return total + section + (current or 0)


def _parse_english(text: str) -> set[float]:
    found: set[float] = set()
    total = current = 0.0
    active = False
    tens_open = False  # "thirty" の直後だけ一の位を足せる
    frac: str | None = None

    def flush():
        nonlocal total, current, active, tens_open, frac
        if active:
            value = total + current
            found.add(value + float(f"0.{frac}") if frac else value)
        total = current = 0.0
        active = tens_open = False
        frac = None

    tokens = re.findall(r"\d+(?:\.\d+)?|[a-z']+", text)
    for i, tok in enumerate(tokens):
        following = tokens[i + 1] if i + 1 < len(tokens) else ""
        if frac is not None and _EN.get(tok, 10) < 10:
            frac += str(_EN[tok])
        elif tok in _EN:
            value = _EN[tok]
            fits = (tens_open and 0 < value < 10) or (active and current % 100 == 0 and frac is None
                                                      and (current or total))
            if active and not fits:
                flush()
            current += value
            active, tens_open = True, value >= 20
        elif tok[0].isdigit():
            flush()
            current, active = float(tok), True
        elif tok == "hundred" and active and frac is None:
            current, tens_open = current * 100, False
        elif tok == "thousand" and active and frac is None:
            total, current, tens_open = total + current * 1000, 0.0, False
        elif tok == "point" and frac is None and following in _EN:
            active, tens_open, frac = True, False, ""
        elif tok == "and" and active and tokens[i - 1] in ("hundred", "thousand"):
            pass
        else:
            flush()
    flush()
    return found


def extract_numbers(text: str, lang: str) -> set[float]:
    text = normalize(text)
    if lang == "en":
        values = _parse_english(text)
    else:
        values = {float(m) for m in re.findall(r"\d+(?:\.\d+)?", text)}
        for run in re.findall(r"(?:\d+(?:\.\d+)?|[零〇一二三四五六七八九两十百千万点])+", text):
            value = _parse_cjk(run.strip("点"))
            if value is not None:
                values.add(value)
    return {round(v, 6) for v in values}


# ---- 否定 ----

_NEGATION = {
    "en": r"\b(?:not|never|no|none|nothing|cannot|without|avoid|refrain|prohibited|forbidden)\b|n't\b",
    "ja": r"ない|ません|なく|禁止|厳禁|不可|避け|(?<![ま必])ずに|るな(?:$|[。!、])",
    "zh": r"不|别|勿|没|未|无|禁",
}


def has_negation(text: str, lang: str) -> bool:
    return bool(re.search(_NEGATION[lang], normalize(text)))


# ---- 1文の採点 ----

def score(item: dict, src: str, tgt: str, heard: str, translated: str,
          glossary: dict[str, dict], units: dict) -> dict:
    terms = [glossary[t] for t in item.get("terms", [])]
    numbers = item.get("numbers", [])
    found = extract_numbers(translated, tgt)

    def number_ok(value, unit):
        return round(float(value), 6) in found and (
            unit is None or any(contains(translated, u) for u in units[unit][tgt]))

    def heard_ok(term):
        return any(contains(heard, w) for w in [term[src], *term.get("also", {}).get(src, [])])

    return {
        "terms_total": len(terms),
        "terms_ok": sum(contains(translated, t[tgt]) for t in terms),
        "terms_missed": [t[tgt] for t in terms if not contains(translated, t[tgt])],
        "terms_heard": sum(heard_ok(t) for t in terms),
        "numbers_total": len(numbers),
        "numbers_ok": sum(number_ok(v, u) for v, u in numbers),
        "negation_suspect": has_negation(translated, tgt) != bool(item.get("negation")),
    }
