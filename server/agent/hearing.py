"""声の大きさから、話した声が文字になったかを確かめ、訳の声と雑音を見分ける。

翻訳モデルは、短い発言や、間を置いた後の最初の言葉を聞き落とすことがある。何も返さないため、
話した人には伝わっていないことが分からない。声の大きさから発言を見つけ、文字にならなければ知らせる。
"""

import math
from collections import deque
from collections.abc import Callable, Iterable

import numpy as np
from livekit import rtc

TOPIC = "unheard"
LOUD = 0.02  # 声とみなす大きさ（最大を1とした実効値）
MIN_SPEECH = 0.5  # これより短い音は、物音とみなして知らせない
PAUSE = 0.6  # この秒数だけ静かになったら、話し終わったとみなす
PATIENCE = 4.0  # 話し終えてから、文字になるのを待つ時間
SILENCE = 0.001  # これより小さい音は、雑音としても数えない
FAINT = 0.006  # 訳の合間の雑音とみなす、大きさの上限


def loudness(frame: rtc.AudioFrame) -> float:
    samples = np.frombuffer(frame.data, dtype=np.int16).astype(np.float32)
    return float(np.sqrt(np.mean(np.square(samples)))) / 32768 if samples.size else 0.0


class HearingCheck:
    def __init__(self, now: Callable[[], float]) -> None:
        self._now = now
        self._voice = True  # 声と物音を見分ける部品が、声と判断しているか。つながなければ大きさだけで決める
        self._lead = 0.0  # 声と分かるまでに過ぎた、発言の出だしの長さ
        self._loud = self._quiet = 0.0
        self._started = 0.0
        self._pending: list[tuple[float, float]] = []  # 話し始めと、話し終わりの時刻
        self.spoken: deque[tuple[float, float]] = deque(maxlen=10)  # 話し終えた、最近の発言
        self._transcribed_at = -math.inf

    def on_audio(self, seconds: float, level: float) -> None:
        if level >= LOUD and self._voice:
            if not self._loud:
                self._started = self._now() - seconds - self._lead
                self._loud, self._lead = self._lead, 0.0
            self._loud, self._quiet = self._loud + seconds, 0.0
        elif self._loud:
            self._quiet += seconds
            if self._quiet >= PAUSE:
                self._finish(self._now() - self._quiet)

    def on_voice(self, speaking: bool, delay: float) -> None:
        """声が始まったか、終わったか。delayは、それが分かるまでにかかった秒数。

        騒音が大きいと、話し終えても静かにならず、大きさだけでは発言の終わりが分からない。
        """
        self._voice, self._lead = speaking, delay if speaking else 0.0
        if not speaking and self._loud:
            self._finish(self._now() - max(delay, self._quiet))

    def _finish(self, end: float) -> None:
        span = (self._started, end)
        # 声が終わったと分かるまでの騒音は、話した長さに数えない
        if min(self._loud, end - self._started) >= MIN_SPEECH and self._transcribed_at < self._started:
            self._pending.append(span)  # 話している途中から文字になっていれば、聞こえている
        self.spoken.append(span)
        self._loud = self._quiet = 0.0

    def on_transcript(self) -> None:
        self._transcribed_at = self._now()
        self._pending.clear()

    def recent(self) -> list[tuple[float, float]]:
        """最近の発言の、始まりと終わり。いま話しているものも含む。"""
        return [*self.spoken, *([(self._started, self._now())] if self._loud else [])]

    def take_unheard(self) -> list[tuple[float, float]]:
        """文字にならなかった発言の、始まりと終わり。ときどき呼ぶ。"""
        late = [p for p in self._pending if self._now() - p[1] >= PATIENCE]
        self._pending = [p for p in self._pending if p not in late]
        return late


def overlaps(span: tuple[float, float], others: Iterable[tuple[float, float]]) -> bool:
    """半分以上が、ほかの音と重なっているか。重なっていれば、その音をマイクが拾ったとみなす。"""
    start, end = span
    return any(min(end, e) - max(start, s) >= (end - start) / 2 for s, e in others)


class SpeechGate:
    """訳の声が流れているかを判定する。

    Geminiは、訳の合間にも雑音を流すことがある。決まった大きさで区切ると、それより大きい雑音が
    鳴り続けるので、直前の声よりずっと小さい音が続いたら雑音とみなし、その大きさを覚えておく。
    """

    def __init__(self, pause: float) -> None:
        self._pause = pause  # この秒数だけ小さい音が続いたら、訳が終わったとみなす
        self._noise = SILENCE
        self._open = False
        self._peak = self._quiet = self._sum = 0.0

    def deactivate(self) -> None:
        self._open = False

    def update(self, frame: rtc.AudioFrame) -> bool:
        level = loudness(frame)
        if not self._open:
            if level > self._noise * 3:
                self._open, self._peak, self._quiet, self._sum = True, level, 0.0, 0.0
            else:
                self._noise = max(SILENCE, self._noise * 0.9 + level * 0.1)
            return self._open
        self._peak = max(self._peak, level)
        if level < max(self._noise * 1.8, min(self._peak * 0.05, FAINT)):
            self._quiet += frame.duration
            self._sum += level * frame.duration
            if self._quiet >= self._pause:
                self._open, self._noise = False, max(SILENCE, self._sum / self._quiet)
        else:
            self._quiet = self._sum = 0.0
        return self._open
