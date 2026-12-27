"""話した声が、原文の文字になったかを確かめる。

翻訳モデルは、短い発言や、間を置いた後の最初の言葉を聞き落とすことがある。何も返さないため、
話した人には伝わっていないことが分からない。声の大きさから発言を見つけ、文字にならなければ知らせる。
"""

import math
from collections.abc import Callable

import numpy as np
from livekit import rtc

TOPIC = "unheard"
LOUD = 0.02  # 声とみなす大きさ（最大を1とした実効値）
MIN_SPEECH = 0.5  # これより短い音は、物音とみなして知らせない
PAUSE = 0.6  # この秒数だけ静かになったら、話し終わったとみなす
PATIENCE = 4.0  # 話し終えてから、文字になるのを待つ時間


def loudness(frame: rtc.AudioFrame) -> float:
    samples = np.frombuffer(frame.data, dtype=np.int16).astype(np.float32)
    return float(np.sqrt(np.mean(np.square(samples)))) / 32768 if samples.size else 0.0


class HearingCheck:
    def __init__(self, now: Callable[[], float]) -> None:
        self._now = now
        self._loud = self._quiet = 0.0
        self._started = 0.0
        self._pending: list[tuple[float, float]] = []  # 話し終えた時刻と、声の長さ
        self._transcribed_at = -math.inf

    def on_audio(self, seconds: float, level: float) -> None:
        if level >= LOUD:
            if not self._loud:
                self._started = self._now()
            self._loud, self._quiet = self._loud + seconds, 0.0
        elif self._loud:
            self._quiet += seconds
            if self._quiet >= PAUSE:
                # 話している途中から文字になっていれば、聞こえている
                if self._loud >= MIN_SPEECH and self._transcribed_at < self._started:
                    self._pending.append((self._now(), self._loud))
                self._loud = self._quiet = 0.0

    def on_transcript(self) -> None:
        self._transcribed_at = self._now()
        self._pending.clear()

    def take_unheard(self) -> float:
        """文字にならなかった発言の長さ（秒）。なければ0。ときどき呼ぶ。"""
        late = [p for p in self._pending if self._now() - p[0] >= PATIENCE]
        self._pending = [p for p in self._pending if p not in late]
        return sum(seconds for _, seconds in late)
