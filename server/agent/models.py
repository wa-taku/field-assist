"""翻訳モデルの選択。Geminiに用語集を渡す拡張と、接続なしで動作を確認するための擬似モデル。"""

import asyncio
import math
import os
import threading
from array import array

import google.auth
from google.auth.credentials import Credentials
from google.genai import types
from livekit import rtc
from livekit.agents.beta.translation import (
    InputTranscript,
    OutputSpeechStopped,
    OutputTranscript,
    TranslatedAudioFrame,
    TranslationCapabilities,
    TranslationModel,
    TranslationModelSession,
)
from livekit.agents.utils import aio
from livekit.plugins.google.beta.gemini_translation import (
    GeminiTranslationModel,
    GeminiTranslationSession,
)

from . import languages
from .glossary import Glossary
from .utterances import (
    LoudnessDetector,
    MakeDetector,
    UtteranceModel,
    VoiceDetector,
)

# 訳し始める時期。live: 話している途中から / whole: 話し終えてから
SPLITS = ("live", "whole")


class _GlossarySession(GeminiTranslationSession):
    def _build_connect_config(self) -> types.LiveConnectConfig:
        # LiveKitの部品には指示文と声を渡す項目がないため、接続設定に加える
        config = super()._build_connect_config()
        config.system_instruction = self._model.instruction
        if self._model.voice:
            config.speech_config = types.SpeechConfig(voice_config=types.VoiceConfig(
                prebuilt_voice_config=types.PrebuiltVoiceConfig(voice_name=self._model.voice)))
        return config


class GlossaryTranslationModel(GeminiTranslationModel):
    def __init__(self, *, instruction: str, voice: str = "", **kwargs) -> None:
        super().__init__(**kwargs)
        self.instruction, self.voice = instruction, voice

    def session(self) -> GeminiTranslationSession:
        return _GlossarySession(self)


# ---- 擬似モデル ----

_LINES = [
    {"ja": "配電盤の遮断器を切ってください。",
     "en": "Please turn off the circuit breaker in the distribution board.",
     "zh": "请断开配电柜里的断路器。"},
    {"ja": "圧力計の値を読み上げてください。",
     "en": "Please read out the value on the pressure gauge.",
     "zh": "请读出压力表的数值。"},
    {"ja": "まだ電源を入れないでください。",
     "en": "Do not turn on the power yet.",
     "zh": "先不要接通电源。"},
]


def _line(number: int, language: str) -> str:
    """文を用意していない言語では、その言語の文字が入るように、言語の名前を付ける。"""
    line = _LINES[number % len(_LINES)]
    return line.get(language) or f"{languages.NAMES[language]}: {line['en']}"


_RATE = 24000
_LOUD = 600  # 16bit音声で「声がある」とみなす平均の振幅
_PAUSE = 0.6  # この秒数だけ静かになったら、話し終わったとみなす


class FakeTranslationModel(TranslationModel):
    """声の有無だけを見て、決まった文と電子音を返す。実際の翻訳はしない。"""

    def __init__(self, *, source_language: str, target_language: str) -> None:
        super().__init__(
            capabilities=TranslationCapabilities(input_transcription=True,
                                                 output_transcription=True,
                                                 output_segmentation=True),
            target_language=target_language, source_language=source_language)
        self.count = 0  # 発言ごとに接続が替わっても、次の文へ進む

    def session(self) -> "_FakeSession":
        return _FakeSession(self)

    async def aclose(self) -> None:
        pass


class _FakeSession(TranslationModelSession):
    def __init__(self, model: FakeTranslationModel) -> None:
        super().__init__(model)
        self._audio = aio.Chan[TranslatedAudioFrame | OutputSpeechStopped]()
        self._tasks: set[asyncio.Task] = set()
        self._loud = self._quiet = 0.0

    @property
    def audio_stream(self):
        return self._audio

    def push_audio(self, frame: rtc.AudioFrame) -> None:
        samples = array("h", frame.data.tobytes())
        if not samples:
            return
        seconds = frame.samples_per_channel / frame.sample_rate
        if sum(map(abs, samples)) / len(samples) > _LOUD:
            self._loud, self._quiet = self._loud + seconds, 0.0
        elif self._loud:
            self._quiet += seconds
            if self._quiet >= _PAUSE:
                spoken, self._loud, self._quiet = self._loud, 0.0, 0.0
                if spoken >= 0.3:
                    task = asyncio.create_task(self._reply())
                    self._tasks.add(task)
                    task.add_done_callback(self._tasks.discard)

    async def _reply(self) -> None:
        model = self.translation_model
        number, model.count = model.count, model.count + 1
        self.emit("input_transcript",
                  InputTranscript(_line(number, model.source_language), True))
        await asyncio.sleep(0.5)
        self.emit("output_transcript",
                  OutputTranscript(_line(number, model.target_language), False))
        tone = array("h", (int(5000 * math.sin(2 * math.pi * 440 * i / _RATE))
                           for i in range(_RATE // 50)))
        for _ in range(60):  # 20ミリ秒 x 60 = 1.2秒
            self._audio.send_nowait(TranslatedAudioFrame(
                rtc.AudioFrame(tone.tobytes(), _RATE, 1, len(tone))))
        self._audio.send_nowait(OutputSpeechStopped())
        self.emit("output_transcript", OutputTranscript("", True))

    async def aclose(self) -> None:
        await aio.cancel_and_wait(*self._tasks)
        self._audio.close()


# ---- 選択 ----

def engine_name() -> str:
    """TRANSLATION_ENGINE の値。擬似モデルが気づかれずに使われないよう、省略は認めない。"""
    engine = os.environ.get("TRANSLATION_ENGINE", "")
    if engine not in ("gemini", "fake"):
        raise RuntimeError("TRANSLATION_ENGINE に gemini または fake を設定してください")
    if engine == "gemini" and not os.environ.get("GOOGLE_CLOUD_PROJECT"):
        raise RuntimeError("Geminiを使うには GOOGLE_CLOUD_PROJECT が必要です")
    return engine


def split_name() -> str:
    """TRANSLATION_SPLIT の値。"""
    split = os.environ.get("TRANSLATION_SPLIT", "").strip() or "live"
    if split not in SPLITS:
        raise RuntimeError(f"TRANSLATION_SPLIT には {'、'.join(SPLITS)} のどれかを設定してください")
    return split


def create_model(source: str, target: str, glossary: Glossary,
                 split: str | None = None) -> UtteranceModel:
    split = split or split_name()
    detector: MakeDetector = VoiceDetector
    if engine_name() == "fake":
        inner, detector = FakeTranslationModel(source_language=source,
                                               target_language=target), LoudnessDetector
    else:
        inner = _gemini(source, target, glossary)
    return UtteranceModel(source_language=source, target_language=target, inner=inner,
                          detector=detector, whole=split == "whole")


def model_name() -> str:
    return os.environ.get("TRANSLATION_MODEL", "gemini-4-live-translate")


class _SharedCredentials(Credentials):
    """どの接続でも使い回す、Google Cloudの権限。

    渡さなければ、部品が接続のたびに取り直し、そのやり取りの分だけ訳が遅れる。期限が近づいたときは、
    部品が、翻訳を止めない別のスレッドで refresh を呼ぶ。
    """

    def __init__(self) -> None:
        super().__init__()
        self._lock, self._found = threading.Lock(), None

    def refresh(self, request) -> None:
        with self._lock:
            if self.token and not self.expired:
                return  # 待っている間に、ほかの接続が取り直した
            if self._found is None:
                self._found, _ = google.auth.default(
                    scopes=["https://www.googleapis.com/auth/cloud-platform"])
            self._found.refresh(request)
            self._quota_project_id = self._found.quota_project_id
            self.expiry, self.token = self._found.expiry, self._found.token


_CREDENTIALS = _SharedCredentials()


def _gemini(source: str, target: str, glossary: Glossary) -> GlossaryTranslationModel:
    return GlossaryTranslationModel(
        model=model_name(),
        credentials=_CREDENTIALS,
        target_language=languages.gemini_code(target),
        # 訳す必要のない言葉を、復唱させない。オンにすると、相手のマイクが拾った自分の声が復唱されて
        # 戻ってくる。Googleも、周りの音で訳の音声に雑音が混ざることがあるとしている。
        # オフの間に相手の言語で話した言葉は、字幕だけで届ける（captions.py）
        echo_target_language=False,
        instruction=glossary.instruction(source, target),
        voice=os.environ.get("TRANSLATION_VOICE", "").strip(),
        vertexai=True)
