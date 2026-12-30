"""訳せる言語と、その文字。

Gemini 4 Live Translateの公式の一覧に合わせる。増減があったら、アプリの一覧
（app/lib/core/languages.dart）も直す。
https://docs.cloud.google.com/gemini/platform/models/gemini/4-live-translate
"""

import re
import unicodedata
from collections import Counter
from functools import cache

LATIN = frozenset({"LATIN"})

# 文字の種類（Unicodeの文字の名前の、最初の語）ごとの、言語とその言語での呼び名
_BY_SCRIPT = {
    "LATIN": {
        "af": "Afrikaans", "ak": "Akan", "az": "Azərbaycan", "ca": "Català", "cs": "Čeština",
        "da": "Dansk", "de": "Deutsch", "en": "English", "es": "Español", "et": "Eesti",
        "eu": "Euskara", "fi": "Suomi", "fil": "Filipino", "fr": "Français", "gl": "Galego",
        "ha": "Hausa", "hr": "Hrvatski", "hu": "Magyar", "id": "Bahasa Indonesia",
        "is": "Íslenska", "it": "Italiano", "jv": "Basa Jawa", "lt": "Lietuvių", "lv": "Latviešu",
        "ms": "Bahasa Melayu", "nl": "Nederlands", "no": "Norsk", "pl": "Polski",
        "pt-BR": "Português (Brasil)", "pt-PT": "Português (Portugal)", "ro": "Română",
        "rw": "Ikinyarwanda", "sk": "Slovenčina", "sl": "Slovenščina", "sq": "Shqip",
        "su": "Basa Sunda", "sv": "Svenska", "sw": "Kiswahili", "tr": "Türkçe",
        "vi": "Tiếng Việt", "zu": "isiZulu"},
    "CYRILLIC": {
        "be": "Беларуская", "bg": "Български", "kk": "Қазақ тілі", "mk": "Македонски",
        "mn": "Монгол", "ru": "Русский", "uk": "Українська"},
    "CYRILLIC LATIN": {"sr": "Српски", "uz": "O‘zbek"},  # どちらの文字でも書く
    "ARABIC": {"ar": "العربية", "fa": "فارسی", "sd": "سنڌي", "ur": "اردو"},
    "DEVANAGARI": {"hi": "हिन्दी", "mr": "मराठी", "ne": "नेपाली"},
    "CJK": {"zh": "中文（简体）", "zh-Hant": "中文（繁體）"},
    "HIRAGANA KATAKANA CJK": {"ja": "日本語"},
    "HANGUL": {"ko": "한국어"}, "THAI": {"th": "ไทย"}, "LAO": {"lo": "ລາວ"},
    "MYANMAR": {"my": "မြန်မာ"}, "KHMER": {"km": "ខ្មែរ"}, "BENGALI": {"bn": "বাংলা"},
    "GUJARATI": {"gu": "ગુજરાતી"}, "GURMUKHI": {"pa": "ਪੰਜਾਬੀ"}, "KANNADA": {"kn": "ಕನ್ನಡ"},
    "MALAYALAM": {"ml": "മലയാളം"}, "SINHALA": {"si": "සිංහල"}, "TAMIL": {"ta": "தமிழ்"},
    "TELUGU": {"te": "తెలుగు"}, "ETHIOPIC": {"am": "አማርኛ"}, "ARMENIAN": {"hy": "Հայերեն"},
    "GEORGIAN": {"ka": "ქართული"}, "GREEK": {"el": "Ελληνικά"}, "HEBREW": {"he": "עברית"},
}
NAMES = {code: name for names in _BY_SCRIPT.values() for code, name in names.items()}
SCRIPTS = {code: frozenset(scripts.split())
           for scripts, names in _BY_SCRIPT.items() for code in names}
CODES = tuple(sorted(NAMES))

# 日本語での呼び名。AIへの指示に書く。アプリの一覧と同じにする
IN_JAPANESE = {
    "af": "アフリカーンス語", "ak": "アカン語", "am": "アムハラ語", "ar": "アラビア語",
    "az": "アゼルバイジャン語", "be": "ベラルーシ語", "bg": "ブルガリア語", "bn": "ベンガル語",
    "ca": "カタロニア語", "cs": "チェコ語", "da": "デンマーク語", "de": "ドイツ語",
    "el": "ギリシャ語", "en": "英語", "es": "スペイン語", "et": "エストニア語", "eu": "バスク語",
    "fa": "ペルシア語", "fi": "フィンランド語", "fil": "フィリピン語（タガログ語）",
    "fr": "フランス語", "gl": "ガリシア語", "gu": "グジャラート語", "ha": "ハウサ語",
    "he": "ヘブライ語", "hi": "ヒンディー語", "hr": "クロアチア語", "hu": "ハンガリー語",
    "hy": "アルメニア語", "id": "インドネシア語", "is": "アイスランド語", "it": "イタリア語",
    "ja": "日本語", "jv": "ジャワ語", "ka": "ジョージア語", "kk": "カザフ語",
    "km": "クメール語（カンボジア）", "kn": "カンナダ語", "ko": "韓国語",
    "lo": "ラオス語（ラオ語）", "lt": "リトアニア語", "lv": "ラトビア語", "mk": "マケドニア語",
    "ml": "マラヤーラム語", "mn": "モンゴル語", "mr": "マラーティー語", "ms": "マレー語",
    "my": "ミャンマー語（ビルマ語）", "ne": "ネパール語", "nl": "オランダ語", "no": "ノルウェー語",
    "pa": "パンジャブ語", "pl": "ポーランド語", "pt-BR": "ポルトガル語（ブラジル）",
    "pt-PT": "ポルトガル語（ポルトガル）", "ro": "ルーマニア語", "ru": "ロシア語",
    "rw": "キニアルワンダ語", "sd": "シンド語", "si": "シンハラ語", "sk": "スロバキア語",
    "sl": "スロベニア語", "sq": "アルバニア語", "sr": "セルビア語", "su": "スンダ語",
    "sv": "スウェーデン語", "sw": "スワヒリ語", "ta": "タミル語", "te": "テルグ語", "th": "タイ語",
    "tr": "トルコ語", "uk": "ウクライナ語", "ur": "ウルドゥー語", "uz": "ウズベク語",
    "vi": "ベトナム語", "zh": "中国語（簡体字）", "zh-Hant": "中国語（繁体字）", "zu": "ズールー語"}

# Geminiや端末が使うことのある、別の書き方
_ALIASES = {"cmn": "zh", "nb": "no", "nn": "no", "tl": "fil", "iw": "he", "in": "id", "jw": "jv"}


def gemini_code(code: str) -> str:
    """Geminiに渡す書き方。以前からあるアプリが使うので、簡体字は「zh」のままにしている。"""
    return "zh-Hans" if code == "zh" else code


def base(code: str | None) -> str:
    """地域や文字の違いを除いた言語。話し言葉としては同じなので、「pt-BR」と「pt-PT」はどちらも「pt」。"""
    code = re.split("[-_]", code or "")[0].lower()
    return _ALIASES.get(code, code)


@cache
def script(letter: str) -> str:
    name = re.split("[ -]", unicodedata.name(letter, "?"))[0]
    return "CJK" if name == "IDEOGRAPHIC" else name  # 「々」


def written_in(text: str, source: str, target: str, share: float = 0.6) -> bool | None:
    """訳す先の言語の文字で書かれているか。同じ文字を使う言語どうしで、決められなければNone。

    shareは、訳す先の言語の文字が占める割合の下限。
    """
    count = Counter(script(c) for c in unicodedata.normalize("NFKC", text) if c.isalpha())
    ours, theirs = SCRIPTS[source], SCRIPTS[target]
    letters = lambda scripts: sum(count[s] for s in scripts)
    if not letters(theirs):
        return False
    if LATIN <= theirs and not ours & theirs:  # どの言語でも、機器の名前などはラテン文字で書く
        return not letters(ours)
    if letters(theirs) < share * count.total():
        return False
    if letters(theirs - ours):
        return True
    return False if letters(ours - theirs) else None
