"""発言を1つずつ、新しい接続で訳す。

Geminiは、同じ接続の中で前の発言を覚えている。似た文が続くと、前の訳をもう一度話したり、名前を前の発言の
ものに置き換えたりすることがある。発言ごとに接続を替えて、前の発言の影響をなくす。

- 次の発言のための接続を、先に1つ用意しておく。つなぐ時間の分だけ訳が遅れることを防ぐ。Geminiに同時に開ける
  数に余裕がないときは、用意せず、話し始めてからつなぐ。その間の声はためておくので、失われない
- 訳は話した順に流す。前の訳が終わるまで、次の訳は待たせる
- 訳す先の言語で話した発言の声は流さない。相手のマイクが拾った、聞く人自身の声であることが多い
- マイクが拾った訳の声は、訳も字幕も出さない（pickup.py）
- 訳す先の言語で聞こえた言葉が、ほかの声と重なっていれば、拾った声とみなして字幕も出さない。Geminiが別の言葉と
  聞き違えることがあるので、文字ではなく時刻で決める
- 原文の文字が届かない発言は、訳の声も流さない。せきや物音にも、Geminiが声を返すことがある
- 接続が切れたり、混んでいて断られたりしたら、その発言だけを新しい接続でやり直す。混んでいて、やり直しても
  断られたら、その発言だけを諦めて、翻訳は続ける
"""

import asyncio
import logging
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Protocol

import numpy as np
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

from . import hearing, languages
from .captions import count_sentences, has_words, same_words, tidy
from .hearing import SpeechGate
from .pickup import Sound

log = logging.getLogger("utterances")

# 訳の音声がこの秒数だけ途切れたら、再生が終わったとみなす。Geminiは終わりをほとんど知らせない。
# スピーカーで聞く人のマイクは、この間も止まっている。長いと、返事の出だしが消える
OUTPUT_PAUSE = 0.3
PAUSE = 0.7  # この秒数だけ黙ったら、1つの発言が終わったとみなす
MIN_SPEECH = 0.05  # これより短い音は、声とみなさない
VOICE_SURENESS = 0.3  # 声らしさ（最大1）がこれ以上なら声とみなす。高いと、騒音の中の「止めて」が抜ける
TICK = 0.1
CROWD_AFTER = 5.0  # 声がこの長さ途切れなければ、周りの人の声が混ざっているとみなし、大きさでも区切る
CROWD_MEMORY = 10.0  # 周りの声の大きさを、最近のこの長さから見積もる
LOUDER = 1.6  # 周りの声よりこの倍率だけ大きければ、マイクの前の人の声とみなす
CROWD_PAUSE = 1.0  # この秒数だけ周りの声と同じ大きさなら、話し終えたとみなす
RISE = 0.3  # 大きな声がこの秒数続いたら、話し始めたとみなす。周りの声の一瞬の強まりで区切らない
LEAD_IN = 0.5  # 新しい発言に含める、大きな声が続く前の長さ
CUSHION = 0.25  # 訳の声をこの長さだけためてから流す。届き方が乱れても、途切れにくくする
ALIKE = 0.6  # 流れた訳とこれ以上似ていれば、マイクが拾った音とみなす
JUDGE_AFTER = 0.8  # 話し始めてからこの長さで、拾った音かを調べる
ECHO_TAIL = 0.3  # 訳が鳴り終わってからも、響きや通信の遅れで、この時間は拾うことがある
SETTLE_SECONDS = 0.8  # 話し終えた後、この時間続きの文字が届かなければ、何語で話したかを決める
WORDLESS_SECONDS = 1.5  # 訳の声が届いた後、この時間原文が届かなければ、言葉ではなかったとみなす
WHOLE_LIMIT = 10.0  # 話し終えるまで待つ方式でも、この長さを超えたら待たずに送る
REFRESH_SECONDS = 120.0  # 使わないまま時間がたった接続は、切れていることがあるので替える
STARTUP_SECONDS = 30.0  # つないですぐの失敗は、設定や認証の誤りとみなして上に伝える
RETRY_SECONDS = 3.0  # 待機中の接続が断られたら、この時間を置いてつなぎ直す
PROBE_SECONDS = 10.0  # 接続の数に余裕がなくても、通話の始めの接続はこの時間残し、設定の誤りを早く見つける
LINGER = 6.0  # 訳し終えた接続を、遅れて届く続きのために残す時間
SHORT_LINGER = 2.5  # 接続の数に余裕がないときに残す時間


def spoken_in_target(text: str, source: str, target: str, detected: str | None = None,
                     translation: str = "") -> bool:
    """発言の全体が、訳す先の言語か。片言が混じっただけなら、訳を流すためにFalseとする。"""
    found = languages.written_in(text, source, target)
    if found is None:  # 英語とベトナム語のように、文字では見分けられない
        # Geminiの判定は誤ることがある。訳が原文と違うなら、別の言語から訳している
        found = languages.base(detected) == languages.base(target) and (
            not has_words(translation)
            or same_words(tidy(translation, target), [tidy(text, target)], 0.8))
    return found


# ---- 発言の区切り ----

class Detector(Protocol):
    """話している間の音声だけを on_speech に渡し、話し終えたら on_end を呼ぶ。"""

    def push(self, frame: rtc.AudioFrame) -> None: ...

    async def aclose(self) -> None: ...


# on_speech、on_end、on_quiet（周りの声だけになった。発言は、次に話し始めるまで終わらせない）
MakeDetector = Callable[[Callable[[rtc.AudioFrame], None], Callable[[], None],
                         Callable[[], None]], Detector]


class CrowdSplitter:
    """周りの人が話し続けて声が途切れないとき、マイクの前の人が話し始めた所で発言を区切る。

    周りの声だけになっても、音は捨てずに前の発言として送る。小さな声で話した本人の言葉を、失わないため。
    """

    def __init__(self, on_speech: Callable[[rtc.AudioFrame], None], on_end: Callable[[], None],
                 on_quiet: Callable[[], None]) -> None:
        self._on_speech, self._on_end, self._on_quiet = on_speech, on_end, on_quiet
        self._reset()

    def _reset(self) -> None:
        self._seconds = self._low = self._high = self._crowd = self._next = 0.0
        self._level = 0.0  # ならした音の強さ（2乗）
        self._levels: deque[tuple[float, float]] = deque()  # 最近の時刻と大きさ
        self._quiet = False
        self._held: deque[rtc.AudioFrame] = deque()  # 次の発言の出だしかもしれない音

    def push(self, frame: rtc.AudioFrame) -> None:
        """声が続いている間の音を、順に渡す。"""
        self._seconds += frame.duration
        mix = min(1.0, frame.duration / 0.15)
        self._level += (hearing.loudness(frame) ** 2 - self._level) * mix
        level = self._level ** 0.5
        self._levels.append((self._seconds, level))
        while self._levels[0][0] < self._seconds - CROWD_MEMORY:
            self._levels.popleft()
        if self._seconds >= CROWD_AFTER:
            if self._seconds >= self._next:  # 周りの声の大きさは、ときどき見積もり直せば足りる
                self._crowd = float(np.percentile([x for _, x in self._levels], 20))
                self._next = self._seconds + 0.2
            loud = level > self._crowd * LOUDER
            self._low = 0.0 if loud else self._low + frame.duration
            self._high = self._high + frame.duration if loud else 0.0
            if not self._quiet and self._low >= CROWD_PAUSE:
                self._quiet = True
                self._on_quiet()
            elif self._quiet and self._high >= RISE:
                self._quiet = False
                self._on_end()
                self._release()
        if not self._quiet:
            self._on_speech(frame)
            return
        self._held.append(frame)
        while sum(f.duration for f in self._held) > LEAD_IN + RISE:
            self._on_speech(self._held.popleft())

    def _release(self) -> None:
        while self._held:
            self._on_speech(self._held.popleft())

    def end(self) -> None:
        self._release()
        self._reset()
        self._on_end()


class VoiceDetector:
    """声と物音を見分けるモデル（Silero）を使う。この処理の中だけで動き、音声を外に送らない。"""

    def __init__(self, on_speech: Callable[[rtc.AudioFrame], None],
                 on_end: Callable[[], None], on_quiet: Callable[[], None] = lambda: None) -> None:
        self._splitter = CrowdSplitter(on_speech, on_end, on_quiet)
        self._stream = inference.VAD(min_speech_duration=MIN_SPEECH,
                                     min_silence_duration=PAUSE, activation_threshold=VOICE_SURENESS).stream()
        self._task = asyncio.create_task(self._run())

    def push(self, frame: rtc.AudioFrame) -> None:
        self._stream.push_frame(frame)

    async def _run(self) -> None:
        speaking = False
        async for event in self._stream:
            if event.type == vad.VADEventType.START_OF_SPEECH:
                speaking = True
                self._splitter.push(event.frames[0])  # 声と分かる前の0.5秒も含む
            elif event.type == vad.VADEventType.END_OF_SPEECH:
                speaking = False
                self._splitter.end()
            elif speaking:
                self._splitter.push(event.frames[0])

    async def aclose(self) -> None:
        await aio.cancel_and_wait(self._task)
        await self._stream.aclose()


class LoudnessDetector:
    """大きさだけで区切る。擬似モデルの確認に使う電子音は、声とは判定されないため。"""

    def __init__(self, on_speech: Callable[[rtc.AudioFrame], None],
                 on_end: Callable[[], None], on_quiet: Callable[[], None] = lambda: None) -> None:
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
        # 声が始まったか終わったかと、それが分かるまでにかかった秒数
        self.on_speaking: Callable[[bool, float], None] = lambda *_: None
        # 発言の番号、これまでの文字、話し終えたか（、Geminiが判定した言語）
        self.on_source: Callable[[int, str, bool, str | None], None] = lambda *_: None
        self.on_translation: Callable[[int, str, bool], None] = lambda *_: None
        self.on_picked_up: Callable[[str], None] = lambda _: None  # 拾った音なので捨てた。その理由
        self.on_voice: Callable[[rtc.AudioFrame, float], None] = lambda *_: None  # 流す訳と、その時刻
        self.likeness: Callable[[Sound], float] = lambda _: 0.0  # 流れた訳と、どれだけ似ているか
        self.voices_end: Callable[[], float] = lambda: 0.0  # いまの訳が鳴り終わる時刻
        # この時刻の間に、ほかの人の声か訳が鳴っていたか
        self.overlapped: Callable[[float, float], bool] = lambda *_: False
        # 次の発言のための接続を、先に開いておいてよいか。Geminiに同時に開ける数に余裕がなければFalse
        self.roomy: Callable[[], bool] = lambda: True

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
    failed_at: float | None = None


@dataclass(eq=False)
class _Utterance:
    number: int
    connection: _Connection
    waiting: bool  # 話し終えるまで、音声を送らずに待つ
    frames: list[rtc.AudioFrame] | None = field(default_factory=list)  # やり直すときのための音声
    retried: bool = False
    failed: bool = False  # 混んでいて、やり直しても断られた
    sound: Sound = field(default_factory=Sound)
    started_at: float = 0.0
    seconds: float = 0.0  # 話した長さ
    judged: float = 0.0  # 拾った音かを、この長さまで調べた
    alike: float = 0.0
    shown: bool = False  # 本人の声として、字幕を出し始めた
    dropped: bool = False  # 拾った音なので捨てた
    ended_at: float | None = None
    fed_until: float = 0.0  # 話し終えた後、この時刻の分まで無音を送った
    before: str = ""  # 区切りのついた原文
    source: str = ""  # これまでの原文
    language: str | None = None
    said: str = ""  # いまの区切りの訳文
    translation: str = ""  # これまでの訳文
    heard: list[tuple[str, bool, str | None]] = field(default_factory=list)  # 待たせている原文
    held: list[tuple[str, bool]] = field(default_factory=list)  # 流すと決まるまで待たせる訳文
    audio: deque[TranslatedAudioFrame] = field(default_factory=deque)
    source_at: float = 0.0  # 最後に原文が届いた時刻
    first_at: float | None = None  # 最初に訳の声か文字が届いた時刻
    active_at: float = 0.0  # 最後に声か文字が届いた時刻
    voice_at: float | None = None  # 最初に訳の声が届いた時刻
    voiced: float = 0.0  # 届いた訳の声の長さ
    playing: bool = False


class UtteranceSession(TranslationModelSession):
    def __init__(self, model: UtteranceModel) -> None:
        super().__init__(model)
        self._model = model
        self._now = asyncio.get_running_loop().time
        self._out = aio.Chan[TranslatedAudioFrame | OutputSpeechStopped]()
        self._queue: deque[_Utterance] = deque()  # 先頭が、いま流している発言
        self._speaking: _Utterance | None = None
        self._voice = False  # 声が続いているか。拾った音も含む
        self._quiet = False  # 周りの声だけになり、次に話し始めるのを待っている
        model.on_speaking(False, 0.0)
        self._count = 0
        self._worked = False  # 一度でも文字か訳が届いた。その後の失敗は、設定の誤りではない
        self._plays_until = self._loud_until = 0.0  # 流した訳が鳴り終わる時刻
        self._tasks: set[asyncio.Task] = set()
        self._refused = 0  # 混んでいて訳せなかった発言が、続いた数
        self._standby: _Connection | None = self._connect()
        self._detector = model.detector(self._on_speech, self._on_end, self._on_quiet)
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
        connections = [u.connection for u in self._queue]
        if self._standby is not None:
            connections.append(self._standby)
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

    def _drop_standby(self) -> None:
        if (old := self._standby) is not None:
            self._standby = None
            self._spawn(old.session.aclose())

    def _replace_standby(self) -> None:
        self._drop_standby()
        self._standby = self._connect()

    def _tend_standby(self) -> None:
        """次の発言のための接続を、余裕があれば開いておき、なければ閉じる。"""
        spare, now = self._standby, self._now()
        if spare is None:
            if self._model.roomy():
                self._standby = self._connect()
        elif not self._model.roomy():
            if spare.failed_at is not None or now - spare.opened_at > PROBE_SECONDS:
                self._drop_standby()
        elif (now - spare.opened_at > REFRESH_SECONDS
              or (spare.failed_at is not None and now - spare.failed_at > RETRY_SECONDS)):
            self._replace_standby()

    def _take_connection(self) -> _Connection:
        """新しい発言に使う接続。待たせてあれば使い、なければいま開く。その間の声は、部品がためておく。"""
        if self._standby is not None and self._standby.failed_at is not None:
            self._drop_standby()
        connection, self._standby = self._standby or self._connect(), None
        if self._model.roomy():
            self._standby = self._connect()
        return connection

    def _on_error(self, connection: _Connection, error: TranslationModelError) -> None:
        if self._closing:
            return
        u = connection.utterance
        if u is None and self._now() - connection.opened_at > STARTUP_SECONDS:
            log.info("an idle connection was lost; opening another")
            if not error.recoverable and connection is self._standby:
                self._replace_standby()
            return
        if u is not None:
            if u not in self._queue or u.connection is not connection or u.dropped:
                return  # もう使っていない
            u.active_at = self._now()  # つなぎ直しを待つ
        full = "RESOURCE_EXHAUSTED" in str(error.error)  # 混んでいるだけで、設定の誤りではない
        if (self._worked or full) and not error.recoverable:
            if u is None:
                log.warning("a spare connection was refused: %s", error.error)
                connection.failed_at = self._now()
                return
            if u.frames is not None and not u.source and not u.retried:
                log.warning("a connection was refused; trying the utterance again: %s", error.error)
                self._retry(u)
                return
            if full and self._refused == 0:
                # 1つの発言のために、翻訳の全体を止めない。話した人には「もう一度」と知らせる
                log.warning("gave up an utterance: %s", error.error)
                self._refused, u.failed = 1, True
                return
        self.emit("error", error)

    def _retry(self, u: _Utterance) -> None:
        u.retried = True
        self._spawn(u.connection.session.aclose())
        u.connection = self._connect()
        u.connection.utterance = u
        if not u.waiting:
            self._send_all(u)

    # ---- 話した声 ----

    def _on_speech(self, frame: rtc.AudioFrame) -> None:
        if not self._voice and not self._quiet:
            self._voice = True
            self._model.on_speaking(True, MIN_SPEECH)
        u = self._speaking
        if u is not None and u.dropped:
            if self._now() <= self._model.voices_end() + ECHO_TAIL:
                return
            u.frames.append(frame)
            if hearing.loudness(frame) < hearing.LOUD:
                return
            # 拾った訳が終わっても、声が続いている。本人が続けて話したので、別の発言として訳す
            frame = rtc.combine_audio_frames(u.frames)
            u.ended_at = u.fed_until = self._now()
            u = None
        if u is None:
            self._count += 1
            u = _Utterance(self._count, self._take_connection(), self._model.whole)
            u.started_at = self._now() - frame.duration
            u.connection.utterance = self._speaking = u
            self._queue.append(u)
        u.sound.push(frame, u.started_at + u.seconds)
        u.seconds += frame.duration
        if u.frames is not None:
            u.frames.append(frame)
        if not u.waiting:
            u.connection.session.push_audio(frame)
        elif u.seconds >= WHOLE_LIMIT:
            self._send_all(u)

    def _on_quiet(self) -> None:
        self._voice, self._quiet = False, True
        self._model.on_speaking(False, CROWD_PAUSE)

    def _on_end(self) -> None:
        self._voice = self._quiet = False
        self._model.on_speaking(False, PAUSE)
        if (u := self._speaking) is not None:
            self._speaking = None
            if u.waiting and not u.dropped:
                self._send_all(u)
            u.ended_at = u.fed_until = self._now()

    def _send_all(self, u: _Utterance) -> None:
        u.waiting = False
        for frame in u.frames or []:
            u.connection.session.push_audio(frame)

    # ---- 訳 ----

    async def _listen(self, connection: _Connection) -> None:
        async for event in connection.session.audio_stream:
            u = connection.utterance
            if u is None or isinstance(event, OutputSpeechStopped):
                continue
            if hearing.loudness(event.frame) > hearing.FAINT:  # 合間の雑音は、訳が続いているとみなさない
                self._heard_output(u)
                u.voice_at = u.voice_at or u.active_at
                u.voiced += event.frame.duration
            if u.voice_at:
                u.audio.append(event)
            self._play()

    def _heard_output(self, u: _Utterance) -> None:
        u.active_at = self._now()
        u.first_at = u.first_at or u.active_at
        self._worked, self._refused = True, 0
        if not u.dropped:
            u.frames = None

    def _on_source(self, connection: _Connection, event: InputTranscript) -> None:
        if (u := connection.utterance) is None:
            return
        u.source = f"{u.before} {event.text}".strip()
        u.source_at = u.active_at = self._now()
        self._worked, self._refused = True, 0
        u.language = event.language or u.language
        if event.is_final:
            u.before = u.source
        u.heard.append((event.text, event.is_final, event.language))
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

    def _judge(self, u: _Utterance) -> bool:
        """本人の声か。まだ決められなければFalse。拾った音なら、捨てる。"""
        if u.shown or u.dropped:  # 出し始めた字幕は、途中で消さない
            return u.shown
        ended = u.ended_at is not None
        if u.seconds - u.judged >= 0.3 or (ended and u.seconds > u.judged):
            u.alike, u.judged = self._model.likeness(u.sound), u.seconds
        in_target, reason = self._in_target(u), ""
        if u.alike >= ALIKE:
            reason = f"like the translation, {u.alike:.2f}"
        elif in_target and ended and self._model.overlapped(*u.sound.spoken()):
            if self._now() - max(u.ended_at, u.source_at) < SETTLE_SECONDS:
                return False  # 「OK、開けました」のように、続きで変わることがある
            reason = "at the same time as another voice"
        if reason:
            u.dropped, u.frames = True, []
            self._model.on_picked_up(reason)
            return False
        # 訳す先の言語なら、話し終えるまで重なりを確かめる
        return ended or (u.seconds >= JUDGE_AFTER and not in_target)

    def _in_target(self, u: _Utterance) -> bool:
        return spoken_in_target(u.source, self._model.source_language,
                                self._model.target_language, u.language, u.translation)

    def _muted(self, u: _Utterance) -> bool:
        """この発言の訳を流さないか。原文が届くまでと、訳す先の言語で話していたときは流さない。"""
        return not u.playing and (not has_words(u.source) or self._in_target(u))

    def _play(self) -> None:
        for u in self._queue:  # 文字は、声の順番を待たずに出す
            if not has_words(u.source) or not self._judge(u):
                continue
            heard, u.heard = u.heard, []
            if heard and not u.shown and self._in_target(u):
                log.info("showing words already in %s (likeness %.2f)",
                         self._model.target_language, u.alike)
            u.shown = u.shown or bool(heard)
            for text, final, language in heard:
                self._model.on_source(u.number, text, final, language)
            if u.held and not self._muted(u):
                held, u.held = u.held, []
                for text, final in held:
                    self._model.on_translation(u.number, text, final)
        if self._queue and self._judge(u := self._queue[0]) and not self._muted(u) and u.voice_at:
            u.playing = u.playing or (sum(e.frame.duration for e in u.audio) >= CUSHION
                                      or self._now() - u.voice_at >= CUSHION)
            while u.playing and u.audio:
                event = u.audio.popleft()
                self._note_playback(event.frame)
                self._out.send_nowait(event)

    def _note_playback(self, frame: rtc.AudioFrame) -> None:
        """訳が鳴る時刻を見積もって知らせる。届いた訳は、前の分が鳴り終わってから鳴る。"""
        at = max(self._now(), self._plays_until)
        if hearing.loudness(frame) > hearing.FAINT:
            self._loud_until = at + frame.duration
        if at - self._loud_until < OUTPUT_PAUSE:  # 長い合間は、流れずに飛ばされる
            self._plays_until = at + frame.duration
            self._model.on_voice(frame, at)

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
                self._report(u := self._queue.popleft())
                self._spawn(u.connection.session.aclose())
                self._play()
            self._tend_standby()

    def _report(self, u: _Utterance) -> None:
        """聞こえ方を後から調べるための記録。話した内容は残さない。"""
        if u.dropped:
            return  # 捨てた理由を記録してある
        what = "utterance" if has_words(u.source) else "ignored a voice without words"
        if u.source or u.voiced:
            log.info("%s: %s -> %s, spoke %.1fs (%d chars), voice %.1fs (%d chars)",
                     what, self._model.source_language, self._model.target_language,
                     u.seconds, len(u.source), u.voiced, len(u.translation))

    def _finished(self, u: _Utterance) -> bool:
        """訳し終えたか。次の訳が待っていなければ、遅れて届く続きのために長めに待つ。"""
        if u.ended_at is None:
            return False
        if u.dropped or u.failed:
            return True
        if self._muted(u):
            # 文字にならなければ、声ではなかったとみなす
            limit = 1.0 if has_words(u.source) else 3.0 if u.first_at is None else WORDLESS_SECONDS
        elif u.first_at is None:
            limit = 5.0
        elif count_sentences(u.translation) >= max(1, count_sentences(u.source)):
            limit = 1.0
        else:
            limit = 2.5  # 文の途中でも、1秒以上空くことがある
        if not any(other.first_at for other in list(self._queue)[1:]):
            # 何も届いていない間は縮めない。つなぐのに時間がかかり、返事が遅れているだけのことがある
            limit = max(limit, LINGER if u.first_at is None or self._model.roomy() else SHORT_LINGER)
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
