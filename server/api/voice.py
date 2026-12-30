"""「1人で聞く」の声。質問の聞き取りと、答えの読み上げ。

音声も文も、保存せず、記録にも出さない。残すのは、結果と、かかった時間だけ。
"""

import asyncio
import io
import json
import logging
import re
import time
import wave
from collections.abc import AsyncIterator, Awaitable, Callable
from typing import Protocol
from xml.sax.saxutils import escape

import aiohttp
import numpy as np

from . import azure_identity
from .config import VoiceConfig

log = logging.getLogger("voice")

RATE = 16000  # アプリが送る音。16ビット、1チャンネル
MAX_SECONDS = 30
MAX_SOUND_BYTES = RATE * 2 * MAX_SECONDS
WAIT_SECONDS = 10  # 聞き取りと、1文の読み上げに待つ時間
AZURE_SPEECH = "https://cognitiveservices.azure.com"

# 聞き取れる言語と、Azureの「高速文字起こし」での書き方。アカン語とルワンダ語にはない
LOCALES = {
    "af": "af-ZA", "am": "am-ET", "ar": "ar-EG", "az": "az-AZ", "be": "be-BY", "bg": "bg-BG",
    "bn": "bn-IN", "ca": "ca-ES", "cs": "cs-CZ", "da": "da-DK", "de": "de-DE", "el": "el-GR",
    "en": "en-US", "es": "es-MX", "et": "et-EE", "eu": "eu-ES", "fa": "fa-IR", "fi": "fi-FI",
    "fil": "fil-PH", "fr": "fr-FR", "gl": "gl-ES", "gu": "gu-IN", "ha": "ha-NG", "he": "he-IL",
    "hi": "hi-IN", "hr": "hr-HR", "hu": "hu-HU", "hy": "hy-AM", "id": "id-ID", "is": "is-IS",
    "it": "it-IT", "ja": "ja-JP", "jv": "jv-ID", "ka": "ka-GE", "kk": "kk-KZ", "km": "km-KH",
    "kn": "kn-IN", "ko": "ko-KR", "lo": "lo-LA", "lt": "lt-LT", "lv": "lv-LV", "mk": "mk-MK",
    "ml": "ml-IN", "mn": "mn-MN", "mr": "mr-IN", "ms": "ms-MY", "my": "my-MM", "ne": "ne-NP",
    "nl": "nl-NL", "no": "nb-NO", "pa": "pa-IN", "pl": "pl-PL", "pt-BR": "pt-BR",
    "pt-PT": "pt-PT", "ro": "ro-RO", "ru": "ru-RU", "sd": "sd-PK", "si": "si-LK", "sk": "sk-SK",
    "sl": "sl-SI", "sq": "sq-AL", "sr": "sr-RS", "su": "su-ID", "sv": "sv-SE", "sw": "sw-KE",
    "ta": "ta-IN", "te": "te-IN", "th": "th-TH", "tr": "tr-TR", "uk": "uk-UA", "ur": "ur-IN",
    "uz": "uz-UZ", "vi": "vi-VN", "zh": "zh-CN", "zh-Hant": "zh-TW", "zu": "zu-ZA"}

# 読み上げる声。「HD」の付く声は、地域の外で処理されるので使わない。
# アカン語、ベラルーシ語、ハウサ語、ルワンダ語、シンド語には標準の声がないので、文字だけで答える
VOICES = {
    "af": "af-ZA-AdriNeural", "am": "am-ET-MekdesNeural", "ar": "ar-EG-SalmaNeural",
    "az": "az-AZ-BanuNeural", "bg": "bg-BG-KalinaNeural", "bn": "bn-BD-NabanitaNeural",
    "ca": "ca-ES-JoanaNeural", "cs": "cs-CZ-VlastaNeural", "da": "da-DK-ChristelNeural",
    "de": "de-DE-KatjaNeural", "el": "el-GR-AthinaNeural", "en": "en-US-AvaNeural",
    "es": "es-MX-DaliaNeural", "et": "et-EE-AnuNeural", "eu": "eu-ES-AinhoaNeural",
    "fa": "fa-IR-DilaraNeural", "fi": "fi-FI-SelmaNeural", "fil": "fil-PH-BlessicaNeural",
    "fr": "fr-FR-DeniseNeural", "gl": "gl-ES-SabelaNeural", "gu": "gu-IN-DhwaniNeural",
    "he": "he-IL-HilaNeural", "hi": "hi-IN-AnanyaNeural", "hr": "hr-HR-GabrijelaNeural",
    "hu": "hu-HU-NoemiNeural", "hy": "hy-AM-AnahitNeural", "id": "id-ID-GadisNeural",
    "is": "is-IS-GudrunNeural", "it": "it-IT-ElsaNeural", "ja": "ja-JP-NanamiNeural",
    "jv": "jv-ID-SitiNeural", "ka": "ka-GE-EkaNeural", "kk": "kk-KZ-AigulNeural",
    "km": "km-KH-SreymomNeural", "kn": "kn-IN-SapnaNeural", "ko": "ko-KR-SunHiNeural",
    "lo": "lo-LA-KeomanyNeural", "lt": "lt-LT-OnaNeural", "lv": "lv-LV-EveritaNeural",
    "mk": "mk-MK-MarijaNeural", "ml": "ml-IN-SobhanaNeural", "mn": "mn-MN-YesuiNeural",
    "mr": "mr-IN-AarohiNeural", "ms": "ms-MY-YasminNeural", "my": "my-MM-NilarNeural",
    "ne": "ne-NP-HemkalaNeural", "nl": "nl-NL-FennaNeural", "no": "nb-NO-PernilleNeural",
    "pa": "pa-IN-VaaniNeural", "pl": "pl-PL-AgnieszkaNeural", "pt-BR": "pt-BR-FranciscaNeural",
    "pt-PT": "pt-PT-RaquelNeural", "ro": "ro-RO-AlinaNeural", "ru": "ru-RU-SvetlanaNeural",
    "si": "si-LK-ThiliniNeural", "sk": "sk-SK-ViktoriaNeural", "sl": "sl-SI-PetraNeural",
    "sq": "sq-AL-AnilaNeural", "sr": "sr-RS-SophieNeural", "su": "su-ID-TutiNeural",
    "sv": "sv-SE-SofieNeural", "sw": "sw-KE-ZuriNeural", "ta": "ta-IN-PallaviNeural",
    "te": "te-IN-ShrutiNeural", "th": "th-TH-PremwadeeNeural", "tr": "tr-TR-EmelNeural",
    "uk": "uk-UA-PolinaNeural", "ur": "ur-PK-UzmaNeural", "uz": "uz-UZ-MadinaNeural",
    "vi": "vi-VN-HoaiMyNeural", "zh": "zh-CN-XiaoxiaoNeural", "zh-Hant": "zh-TW-HsiaoChenNeural",
    "zu": "zu-ZA-ThandoNeural"}

# 文の終わりの印。日本語、英語、インドの各言語、アラビア文字、ミャンマー、クメール、エチオピア、アルメニアの順
ENDS = "。！？" "!?" "।॥" "؟۔" "။" "។" "።፧" "։"


class VoiceError(Exception):
    """できなかった理由。話した内容や答えは入れない（記録に出すため）。"""


class Engine(Protocol):
    async def hear(self, sound: bytes, language: str, words: list[str]) -> str:
        """話した内容を文字にする。何も聞き取れなければ空。wordsは、出てきそうな用語。"""

    async def say(self, text: str, language: str) -> bytes:
        """読み上げた声。WAVかMP3で返す。languageは、VOICESにあるもの。"""


def wav(sound: bytes, rate: int = RATE) -> bytes:
    data = io.BytesIO()
    with wave.open(data, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(rate)
        f.writeframes(sound)
    return data.getvalue()


class FakeEngine:
    """声が入っていれば決まった質問を返し、読み上げの代わりに電子音を返す。"""

    HEARD = {"ja": "これはテスト用の聞き取りです。この機械の型番は？",
             "en": "This is a test transcript. What is the model number of this machine?",
             "zh": "这是测试用的识别结果。这台机器的型号是什么？",
             "zh-Hant": "這是測試用的辨識結果。這台機器的型號是什麼？"}

    async def hear(self, sound: bytes, language: str, words: list[str]) -> str:
        await asyncio.sleep(0.5)
        loud = np.abs(np.frombuffer(sound, "<i2").astype(int)).max(initial=0) > 300
        return self.HEARD.get(language, self.HEARD["en"]) if loud else ""

    async def say(self, text: str, language: str) -> bytes:
        await asyncio.sleep(0.2)
        seconds = min(3, max(0.6, len(text) * 0.08))
        at = np.arange(int(RATE * seconds)) / RATE
        tone = 0.15 * np.sin(2 * np.pi * 440 * at) * np.minimum(1, 20 * np.minimum(at, seconds - at))
        return wav((tone * 32767).astype("<i2").tobytes())


class AzureEngine:
    """Azureの音声サービス。東日本の中だけで処理し、音声も文も保存しない使い方だけを選ぶ。

    聞き取りは高速文字起こし、読み上げは標準の声を使う。一括の文字起こしは、結果が残るので使わない。
    https://learn.microsoft.com/azure/foundry/responsible-ai/speech-service/speech-to-text/data-privacy-security
    """

    def __init__(self, config: VoiceConfig) -> None:
        self._config = config

    async def _token(self, http: aiohttp.ClientSession) -> str:
        return self._config.token or await azure_identity.token(
            http, AZURE_SPEECH, self._config.client_id)

    async def hear(self, sound: bytes, language: str, words: list[str]) -> str:
        definition = {"locales": [LOCALES[language]], "profanityFilterMode": "None"}
        if words:
            definition["phraseList"] = {"phrases": words}
        form = aiohttp.FormData()
        form.add_field("audio", wav(sound), filename="question.wav", content_type="audio/wav")
        form.add_field("definition", json.dumps(definition, ensure_ascii=False),
                       content_type="application/json")
        async with aiohttp.ClientSession() as http:
            async with http.post(
                    f"{self._config.url}/speechtotext/transcriptions:transcribe", data=form,
                    params={"api-version": "2025-10-15"},
                    headers={"authorization": f"Bearer {await self._token(http)}"}) as r:
                if r.status != 200:
                    raise VoiceError(f"Azure answered {r.status}")
                return " ".join(p["text"] for p in (await r.json())["combinedPhrases"]).strip()

    async def say(self, text: str, language: str) -> bytes:
        voice = VOICES[language]
        text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]", "", text)  # XMLに書けない文字
        ssml = ('<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" '
                f'xml:lang="{voice.rpartition("-")[0]}">'
                f'<voice name="{voice}">{escape(text)}</voice></speak>')
        async with aiohttp.ClientSession() as http:
            # 読み上げの窓口は、資源のIDを付けたトークンを求める
            token = f"aad#{self._config.resource_id}#{await self._token(http)}"
            async with http.post(
                    f"{self._config.url}/tts/cognitiveservices/v1", data=ssml.encode(),
                    headers={"authorization": f"Bearer {token}", "user-agent": "remote-assist",
                             "content-type": "application/ssml+xml",
                             "x-microsoft-outputformat": "audio-24khz-48kbitrate-mono-mp3"}) as r:
                if r.status != 200:
                    raise VoiceError(f"Azure answered {r.status}")
                return await r.read()


class Voice:
    def __init__(self, config: VoiceConfig, engine: Engine | None = None) -> None:
        self._engine = engine or {"fake": lambda _: FakeEngine(),
                                  "azure": AzureEngine}[config.engine](config)

    async def hear(self, sound: bytes, language: str, words: list[str]) -> str:
        text = await self._timed(f"heard {len(sound) / 2 / RATE:.1f}s of speech",
                                 self._engine.hear(sound, language, words))
        return text if re.search(r"\w", text) else ""  # 雑音だけのときに、「。」などが返ることがある

    async def say(self, text: str, language: str) -> bytes:
        if language not in VOICES:
            raise VoiceError("no voice for the language")
        return await self._timed("said", self._engine.say(text, language))

    async def _timed[T](self, what: str, work: Awaitable[T]) -> T:
        began, state = time.monotonic(), "canceled"
        try:
            async with asyncio.timeout(WAIT_SECONDS):
                result = await work
            state = "ok"
            return result
        except TimeoutError:
            state = "timeout"
            raise VoiceError(state) from None
        except VoiceError as e:
            state = str(e)
            raise
        except Exception as e:  # 例外の文には話した内容が入りうるので、種類だけを記録する
            state = type(e).__name__
            raise VoiceError(state) from None
        finally:
            log.log(logging.INFO if state in ("ok", "canceled") else logging.ERROR,
                    "%s: %s (%.1fs)", what, state, time.monotonic() - began)


def sentences(text: str) -> list[str]:
    """文ごとに分ける。最後の1つは、まだ続きがあるかもしれない分で、空のこともある。

    「No. 3」のような短い区切りで声が途切れないよう、短いものは次とつなげる。数字の後の「.」は、
    「3. Januar」のような順番の印かもしれないので、区切りとみなさない。
    """
    done, start = [], 0
    for end in re.finditer(rf"[{ENDS}\n]+|(?<!\d)\.\s", text):
        if len(text[start:end.end()].strip()) >= 8:
            done.append(text[start:end.end()].strip())
            start = end.end()
    return [*done, text[start:]]


async def aloud(parts: AsyncIterator[dict],
                say: Callable[[str], Awaitable[bytes]]) -> AsyncIterator[dict]:
    """答えの文が1つできるたびに、その声を {"sound"} で足す。文字は、声を待たずに先に返す。

    読み上げられなかったら {"silent"} を1回返し、残りは文字だけを返す。
    """
    out: asyncio.Queue[dict] = asyncio.Queue()
    ready: asyncio.Queue[str | dict] = asyncio.Queue()

    async def read() -> None:
        rest = ""
        async for part in parts:
            if "text" in part:
                out.put_nowait(part)
                *whole, rest = sentences(rest + part["text"])
                for sentence in whole:
                    ready.put_nowait(sentence)
            elif "done" in part:  # 最後の知らせは、声がそろってから返す
                if rest.strip():
                    ready.put_nowait(rest.strip())
                ready.put_nowait(part)
            else:
                out.put_nowait(part)

    async def speak() -> None:
        silent = False
        while isinstance(sentence := await ready.get(), str):
            if silent:
                continue
            try:
                out.put_nowait({"sound": await say(sentence)})
            except VoiceError:
                silent = True
                out.put_nowait({"silent": True})
        out.put_nowait(sentence)

    tasks = [asyncio.create_task(read()), asyncio.create_task(speak())]
    try:
        while True:
            part = await out.get()
            yield part
            if "done" in part or "error" in part:
                return
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
