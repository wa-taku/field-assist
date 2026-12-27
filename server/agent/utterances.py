"""発言を1つずつ、新しい接続で訳す。

Geminiは、同じ接続の中で前の発言を覚えている。似た文が続くと、前の訳をもう一度話したり、名前を前の発言の
ものに置き換えたりすることがある。発言ごとに接続を替えて、前の発言の影響をなくす。

- 次の発言のための接続を、先に1つ用意しておく。つなぐ時間の分だけ訳が遅れることを防ぐ
- 訳は話した順に流す。前の訳が終わるまで、次の訳は待たせる
- 訳す先の言語で話した発言の声は流さない。相手のマイクが拾った、聞く人自身の声であることが多い
"""

import asyncio
import logging
import re
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Protocol

from livekit import rtc
from livekit.agents import inference, vad
from livekit.agents.beta.translation import (
    InputTranscript,
    OutputSpeechStopped,
    OutputTranscript,
    TranslatedAudioFrame,
    TranslationCapabilities,
    TranslationModel,
    TranslationModelError,
    TranslationModelSession,
)
from livekit.agents.utils import aio

from . import hearing
from .captions import count_sentences
from .hearing import SpeechGate

log = logging.getLogger("utterances")

# 訳の音声がこの秒数だけ途切れたら、再生が終わったとみなす。Geminiは終わりをほとんど知らせない。
# スピーカーで聞く人のマイクは、この間も止まっている。長いと、返事の出だしが消える
OUTPUT_PAUSE = 0.3
PAUSE = 0.7  # この秒数だけ黙ったら、1つの発言が終わったとみなす
TICK = 0.1
UNKNOWN_SECONDS = 1.0  # 何語で話したか分からなくても、この時間待ったら訳を流す
WHOLE_LIMIT = 10.0  # 話し終えるまで待つ方式でも、この長さを超えたら待たずに送る
REFRESH_SECONDS = 120.0  # 使わないまま時間がたった接続は、切れていることがあるので替える
STARTUP_SECONDS = 30.0  # つないですぐの失敗は、設定や認証の誤りとみなして上に伝える


def spoken_in_target(text: str, source: str, target: str, detected: str | None = None) -> bool:
    """発言の全体が、訳す先の言語か。片言が混じっただけなら、訳を流すためにFalseとする。"""
    kana = len(re.findall(r"[\u3040-\u30ff]", text))
    han = len(re.findall(r"[\u3400-\u9fff]", text))
    latin = len(re.findall(r"[A-Za-z]", text))
    if not kana + han + latin:
        return False
    if target == "en":
        return not kana and not han
    if (kana + han) / (kana + han + latin) < 0.6:
        return False
    if {source, target} == {"ja", "zh"}:  # 漢字だけでは見分けられないので、Geminiの判定も使う
        if kana:
            return target == "ja"
        return (detected or "").split("-")[0].lower() == target
    return target == "ja" or not kana


# ---- 発言の区切り ----

class Detector(Protocol):
    """話している間の音声だけを on_speech に渡し、話し終えたら on_end を呼ぶ。"""

    def push(self, frame: rtc.AudioFrame) -> None: ...

    async def aclose(self) -> None: ...


MakeDetector = Callable[[Callable[[rtc.AudioFrame], None], Callable[[], None]], Detector]


class VoiceDetector:
    """声と物音を見分けるモデル（Silero）を使う。この処理の中だけで動き、音声を外に送らない。"""

    def __init__(self, on_speech: Callable[[rtc.AudioFrame], None],
                 on_end: Callable[[], None]) -> None:
        self._on_speech, self._on_end = on_speech, on_end
        self._stream = inference.VAD(min_silence_duration=PAUSE).stream()
        self._task = asyncio.create_task(self._run())

    def push(self, frame: rtc.AudioFrame) -> None:
        self._stream.push_frame(frame)

    async def _run(self) -> None:
        speaking = False
        async for event in self._stream:
            if event.type == vad.VADEventType.START_OF_SPEECH:
                speaking = True
                self._on_speech(event.frames[0])  # 声と分かる前の0.5秒も含む
            elif event.type == vad.VADEventType.END_OF_SPEECH:
                speaking = False
                self._on_end()
            elif speaking:
                self._on_speech(event.frames[0])

    async def aclose(self) -> None:
        await aio.cancel_and_wait(self._task)
        await self._stream.aclose()


class LoudnessDetector:
    """大きさだけで区切る。擬似モデルの確認に使う電子音は、声とは判定されないため。"""

    def __init__(self, on_speech: Callable[[rtc.AudioFrame], None],
                 on_end: Callable[[], None]) -> None:
        self._on_speech, self._on_end = on_speech, on_end
        self._speaking, self._quiet = False, 0.0

    def push(self, frame: rtc.AudioFrame) -> None:
        loud = hearing.loudness(frame) >= hearing.LOUD
        self._speaking = self._speaking or loud
        if not self._speaking:
            return
        self._quiet = 0.0 if loud else self._quiet + frame.duration
        self._on_speech(frame)
        if self._quiet >= PAUSE:
            self._speaking, self._quiet = False, 0.0
            self._on_end()

    async def aclose(self) -> None:
        pass


class NoDetector:
    """区切らない。通話の間、1つの接続で訳し続ける。"""

    def __init__(self, on_speech: Callable[[rtc.AudioFrame], None],
                 on_end: Callable[[], None]) -> None:
        self.push = on_speech

    async def aclose(self) -> None:
        pass


# ---- 翻訳 ----

class UtteranceModel(TranslationModel):
    """innerの接続を、発言ごとに1つずつ使う。文字は、何番目の発言のものかを付けて知らせる。"""

    def __init__(self, *, source_language: str, target_language: str, inner: TranslationModel,
                 detector: MakeDetector, whole: bool = False) -> None:
        """wholeなら、話し終えてから訳し始める。遅くなるが、文の終わりまで聞いてから訳せる。"""
        super().__init__(capabilities=TranslationCapabilities(),
                         target_language=target_language, source_language=source_language)
        self.inner, self.detector, self.whole = inner, detector, whole
        self.on_audio: Callable[[rtc.AudioFrame], None] = lambda _: None
        # 発言の番号、これまでの文字、話し終えたか（、Geminiが判定した言語）
        self.on_source: Callable[[int, str, bool, str | None], None] = lambda *_: None
        self.on_translation: Callable[[int, str, bool], None] = lambda *_: None

    def session(self) -> "UtteranceSession":
        return UtteranceSession(self)

    def audio_gate(self) -> SpeechGate:
        return SpeechGate(OUTPUT_PAUSE)

    async def aclose(self) -> None:
        await self.inner.aclose()


@dataclass(eq=False)
class _Connection:
    session: TranslationModelSession
    opened_at: float
    utterance: "_Utterance | None" = None  # まだ使っていなければNone


@dataclass(eq=False)
class _Utterance:
    number: int
    connection: _Connection
    unsent: list[rtc.AudioFrame] | None  # 話し終えるまで送らずに待つ音声
    ended_at: float | None = None
    fed_until: float = 0.0  # 話し終えた後、この時刻の分まで無音を送った
    before: str = ""  # 区切りのついた原文
    source: str = ""  # これまでの原文
    language: str | None = None
    said: str = ""  # いまの区切りの訳文
    translation: str = ""  # これまでの訳文
    held: list[tuple[str, bool]] = field(default_factory=list)  # 流すと決まるまで待たせる訳文
    audio: deque[TranslatedAudioFrame] = field(default_factory=deque)
    first_at: float | None = None  # 最初に訳の声か文字が届いた時刻
    active_at: float = 0.0  # 最後に声か文字が届いた時刻


class UtteranceSession(TranslationModelSession):
    def __init__(self, model: UtteranceModel) -> None:
        super().__init__(model)
        self._model = model
        self._now = asyncio.get_running_loop().time
        self._out = aio.Chan[TranslatedAudioFrame | OutputSpeechStopped]()
        self._queue: deque[_Utterance] = deque()  # 先頭が、いま流している発言
        self._speaking: _Utterance | None = None
        self._count = 0
        self._tasks: set[asyncio.Task] = set()
        self._standby = self._connect()
        self._detector = model.detector(self._on_speech, self._on_end)
        self._spawn(self._run())

    @property
    def audio_stream(self):
        return self._out

    def push_audio(self, frame: rtc.AudioFrame) -> None:
        self._model.on_audio(frame)
        self._detector.push(frame)

    async def aclose(self) -> None:
        self._closing = True
        await self._detector.aclose()
        connections = [self._standby, *(u.connection for u in self._queue)]
        self._queue.clear()
        await asyncio.gather(*(c.session.aclose() for c in connections), return_exceptions=True)
        await aio.cancel_and_wait(*self._tasks)
        self._out.close()

    # ---- 接続 ----

    def _connect(self) -> _Connection:
        connection = _Connection(self._model.inner.session(), self._now())
        session = connection.session
        session.on("input_transcript", lambda e: self._on_source(connection, e))
        session.on("output_transcript", lambda e: self._on_translation(connection, e))
        session.on("error", lambda e: self._on_error(connection, e))
        self._spawn(self._listen(connection))
        return connection

    def _replace_standby(self) -> None:
        old, self._standby = self._standby, self._connect()
        self._spawn(old.session.aclose())

    def _on_error(self, connection: _Connection, error: TranslationModelError) -> None:
        if self._closing:
            return
        if connection.utterance is None and self._now() - connection.opened_at > STARTUP_SECONDS:
            log.info("an idle connection was lost; opening another")
            if not error.recoverable and connection is self._standby:
                self._replace_standby()
            return
        self.emit("error", error)

    # ---- 話した声 ----

    def _on_speech(self, frame: rtc.AudioFrame) -> None:
        u = self._speaking
        if u is None:
            self._count += 1
            u = _Utterance(self._count, self._standby, [] if self._model.whole else None)
            u.connection.utterance = self._speaking = u
            self._queue.append(u)
            self._standby = self._connect()
        if u.unsent is None:
            u.connection.session.push_audio(frame)
            return
        u.unsent.append(frame)
        if sum(f.duration for f in u.unsent) >= WHOLE_LIMIT:
            self._send_unsent(u)

    def _on_end(self) -> None:
        if (u := self._speaking) is not None:
            self._speaking = None
            self._send_unsent(u)
            u.ended_at = u.fed_until = self._now()

    def _send_unsent(self, u: _Utterance) -> None:
        for frame in u.unsent or []:
            u.connection.session.push_audio(frame)
        u.unsent = None

    # ---- 訳 ----

    async def _listen(self, connection: _Connection) -> None:
        async for event in connection.session.audio_stream:
            u = connection.utterance
            if u is None or isinstance(event, OutputSpeechStopped):
                continue
            if hearing.loudness(event.frame) > hearing.FAINT:  # 合間の雑音は、訳が続いているとみなさない
                self._heard_output(u)
            u.audio.append(event)
            self._play()

    def _heard_output(self, u: _Utterance) -> None:
        u.active_at = self._now()
        u.first_at = u.first_at or u.active_at

    def _on_source(self, connection: _Connection, event: InputTranscript) -> None:
        if (u := connection.utterance) is None:
            return
        u.source, u.active_at = f"{u.before} {event.text}".strip(), self._now()
        u.language = event.language or u.language
        if event.is_final:
            u.before = u.source
        self._model.on_source(u.number, event.text, event.is_final, event.language)
        self._play()

    def _on_translation(self, connection: _Connection, event: OutputTranscript) -> None:
        if (u := connection.utterance) is None:
            return
        u.said += event.text
        u.translation += event.text
        if event.text:
            self._heard_output(u)
        u.held.append((u.said, event.is_final))
        if event.is_final:
            u.said = ""
        self._play()

    def _muted(self, u: _Utterance) -> bool:
        """この発言の訳を、まだ流さないか。訳す先の言語で話していれば、最後まで流さない。"""
        if u.source:
            return spoken_in_target(u.source, self._model.source_language,
                                    self._model.target_language, u.language)
        return u.first_at is None or self._now() - u.first_at < UNKNOWN_SECONDS

    def _play(self) -> None:
        for u in self._queue:  # 文字は、声の順番を待たずに出す
            if u.held and not self._muted(u):
                held, u.held = u.held, []
                for text, final in held:
                    self._model.on_translation(u.number, text, final)
        if self._queue and not self._muted(self._queue[0]):
            audio = self._queue[0].audio
            while audio:
                self._out.send_nowait(audio.popleft())

    # ---- 時間の管理 ----

    async def _run(self) -> None:
        while True:
            await asyncio.sleep(TICK)
            now = self._now()
            for u in self._queue:
                # Geminiは、届いた音声の長さだけ先へ進む。話し終えた後も、訳が出るまで無音を送る
                while u.ended_at is not None and u.fed_until <= now:
                    u.connection.session.push_audio(_silence())
                    u.fed_until += TICK
            self._play()
            while self._queue and self._finished(self._queue[0]):
                self._spawn(self._queue.popleft().connection.session.aclose())
                self._play()
            if now - self._standby.opened_at > REFRESH_SECONDS:
                self._replace_standby()

    def _finished(self, u: _Utterance) -> bool:
        """訳し終えたか。次の訳が待っていなければ、遅れて届く続きのために長めに待つ。"""
        if u.ended_at is None:
            return False
        if self._muted(u):
            limit = 1.0 if u.source else 3.0  # 文字にならなければ、声ではなかったとみなす
        elif u.first_at is None:
            limit = 5.0
        elif count_sentences(u.translation) >= max(1, count_sentences(u.source)):
            limit = 1.0
        else:
            limit = 2.5  # 文の途中でも、1秒以上空くことがある
        if not any(other.first_at for other in list(self._queue)[1:]):
            limit = max(limit, 6.0)
        return self._now() - max(u.active_at, u.ended_at) >= limit

    def _spawn(self, coro) -> None:
        task = asyncio.create_task(coro)
        self._tasks.add(task)

        def done(t: asyncio.Task) -> None:
            self._tasks.discard(t)
            if not t.cancelled() and t.exception():
                log.error("utterance task failed", exc_info=t.exception())

        task.add_done_callback(done)


def _silence() -> rtc.AudioFrame:
    samples = int(16000 * TICK)
    return rtc.AudioFrame(bytes(samples * 2), 16000, 1, samples)
