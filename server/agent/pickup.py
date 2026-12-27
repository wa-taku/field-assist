"""マイクが拾った、ほかの人の声や訳の声を見分ける。

2台の端末が近くにあると、相手の声や、スピーカーから出た訳を自分のマイクが拾う。小さく途切れた音なので、
Geminiは、誰も話していない言葉として文字にすることがある。元の言葉とは違う文字になるため、音そのものを比べる。
同時に話しただけの声を消さないように、時間が重なっていても、似ていなければ拾った音とはみなさない。

2人のマイクに同じ声が入ったとき、どちらが話した本人かは、音からは決められない。端末は、拾った小さな音を
自動で大きくするため。そこで、訳に似ている場合と、人の声に似ている場合を分けて返す。
"""

from collections import deque
from collections.abc import Callable, Iterable

import numpy as np
from livekit import rtc

HOP = 0.02  # 比べる細かさ（秒）
EDGES = (150, 300, 450, 650, 900, 1200, 1600, 2100, 2800, 3700, 5000, 7000)  # 帯域の境目（Hz）
KEEP = 12.0  # 覚えておく長さ（秒）
BEFORE, AFTER = 1.2, 0.6  # 拾うまでの遅れの見込み（秒）。この範囲で鳴った音とだけ比べる
ENOUGH = 0.4  # これより短い音は、似ているかを決められない
MARGIN = 0.4  # 比べる相手の前後に足す無音（秒）。訳は鳴っている間しか覚えていないため
UNSURE = 0.5  # 短すぎて決められず、ほかの音と重なっているときの値
DEPTH = 2.5  # いちばん強いところから、この桁数より弱い音は比べない。部屋の雑音の違いを無視する


class Sound:
    """音を、短い時間ごとの帯域別の強さに直して覚える。"""

    def __init__(self, keep: float = KEEP) -> None:
        self._rows: deque[tuple[float, np.ndarray]] = deque(maxlen=round(keep / HOP))
        self._rest = np.zeros(0, np.float32)
        self._rate = 0

    def push(self, frame: rtc.AudioFrame, at: float) -> None:
        """atは、この音が鳴り始めた時刻。"""
        if frame.sample_rate != self._rate:
            self._rate, self._rest = frame.sample_rate, np.zeros(0, np.float32)
            n = 2 * round(HOP * self._rate)
            self._window = np.hanning(n).astype(np.float32)
            self._bins = np.searchsorted(np.fft.rfftfreq(n, 1 / self._rate), EDGES)
        samples = np.frombuffer(frame.data, np.int16).astype(np.float32) / 32768
        at -= len(self._rest) / self._rate
        x, n = np.concatenate([self._rest, samples]), len(self._window)
        while len(x) >= n:
            power = np.abs(np.fft.rfft(x[:n] * self._window)) ** 2
            sums = np.add.reduceat(power, self._bins[:-1])[: len(EDGES) - 1]
            self._rows.append((at, np.log10(sums + 1e-6)))
            x, at = x[n // 2:], at + HOP
        self._rest = x

    def between(self, start: float, end: float) -> np.ndarray:
        return np.array([row for at, row in self._rows if start <= at <= end],
                        np.float32).reshape(-1, len(EDGES) - 1)

    def spoken(self) -> tuple[float, float]:
        """声が入っている範囲の、始まりと終わりの時刻。"""
        levels = [(at, row.max()) for at, row in self._rows]
        peak = max((level for _, level in levels), default=0.0)
        loud = [at for at, level in levels if level > peak - DEPTH / 2]
        return (loud[0], loud[-1]) if loud else (0.0, 0.0)


def likeness(part: np.ndarray, whole: np.ndarray) -> float:
    """partがwholeのどこかと、どれだけ似ているか（最大1）。大きさの違いは無視する。"""
    if not len(part) or not len(whole):
        return 0.0
    whole = np.pad(whole, ((round(MARGIN / HOP),) * 2, (0, 0)), constant_values=whole.min())
    if len(whole) < len(part):
        return 0.0
    a = np.maximum(part, part.max() - DEPTH)
    a = a - a.mean(0)
    b = np.maximum(whole, whole.max() - DEPTH)
    pieces = np.lib.stride_tricks.sliding_window_view(b, len(a), axis=0)  # ずらした位置、帯域、時間
    pieces = pieces - pieces.mean(2, keepdims=True)
    product = np.einsum("obt,tb->o", pieces, a)
    size = np.sqrt((pieces ** 2).sum((1, 2)) * (a ** 2).sum())
    return float(np.max(product / np.maximum(size, 1e-3)))


class Nearby:
    """通話で鳴っている音を覚え、ある人のマイクの音が、そのどれかを拾ったものかを調べる。"""

    def __init__(self, now: Callable[[], float]) -> None:
        self._now = now
        self._mics: dict[str, Sound] = {}  # 話した人ごと
        self._voices: dict[tuple[str, str], Sound] = {}  # 話した人と、訳の言語ごと

    def on_mic(self, speaker: str, frame: rtc.AudioFrame) -> None:
        self._mics.setdefault(speaker, Sound()).push(frame, self._now() - frame.duration)

    def on_voice(self, speaker: str, language: str, frame: rtc.AudioFrame, at: float) -> None:
        self._voices.setdefault((speaker, language), Sound()).push(frame, at)

    def likeness(self, speaker: str, sound: Sound) -> tuple[float, float]:
        """流れた訳と、ほかの人のマイクの音に、どれだけ似ているか。

        同じ部屋なら、どちらの端末から出た訳も拾うので、すべての訳と比べる。
        """
        start, end = sound.spoken()
        part = sound.between(start, end)

        def closest(others: Iterable[Sound]) -> float:
            found = 0.0
            for other in others:
                whole = other.between(start - BEFORE, end + AFTER)
                if end - start >= ENOUGH:
                    found = max(found, likeness(part, whole))
                elif len(whole) and whole.max() > -2:  # 無音ではない
                    found = max(found, UNSURE)
            return found

        return (closest(self._voices.values()),
                closest(s for who, s in self._mics.items() if who != speaker))
