"""通話に見えない参加者として入り、配信者の映像と全員の声を録る。"""

import asyncio
import contextlib
import logging
from collections import deque
from collections.abc import Callable

import numpy as np
from livekit import rtc

from agent.listening import keep_subscribed

from .movie import BLOCK, FPS, RATE, Movie

log = logging.getLogger("recorder")

CONNECT_SECONDS = 15
FIRST_PICTURE_SECONDS = 3  # 黒い画面から始まらないように、最初の映像を待つ時間
DELAY = RATE * 60 // 1000  # 音の届き方のむらをならすため、ためてから書く量
TOO_MUCH = RATE // 5       # これより多くたまったら、映像とのずれを戻すために捨てる
TOO_BUSY = FPS * 4         # 圧縮がこれより遅れたら、追いつくまで映像を間引く


class Voice:
    """1つの音声。届いた順に、途切れなく書けるようにためる。"""

    def __init__(self, side: int) -> None:
        self.side = side  # 0 = 左（原音）、1 = 右（翻訳）
        self._samples: deque[np.ndarray] = deque()
        self._size = 0
        self._flowing = False

    def add(self, samples: np.ndarray) -> None:
        self._samples.append(samples)
        self._size += len(samples)

    def read(self) -> np.ndarray | None:
        """1回に書く分。たまるまではNone。"""
        self._flowing = self._size >= (BLOCK if self._flowing else DELAY)
        return self._take(BLOCK) if self._flowing else None

    def catch_up(self) -> None:
        if self._size > TOO_MUCH:
            self._take(self._size - DELAY)

    def _take(self, count: int) -> np.ndarray:
        out, at = np.zeros(count, np.int16), 0
        while at < count and self._samples:
            head = self._samples.popleft()
            n = min(len(head), count - at)
            out[at:at + n] = head[:n]
            if n < len(head):
                self._samples.appendleft(head[n:])
            at += n
        self._size -= at
        return out


def mix(voices: list[Voice]) -> np.ndarray:
    """左に原音、右に翻訳を重ねた、1回に書く分の音。"""
    both = np.zeros((BLOCK, 2), np.int32)
    for voice in voices:
        if (samples := voice.read()) is not None:
            both[:, voice.side] += samples
    return np.clip(both, -32768, 32767).astype(np.int16)


class Capture:
    def __init__(self, broadcaster_id: str, movie: Movie) -> None:
        self.seconds = 0.0
        self._broadcaster, self._movie = broadcaster_id, movie
        self._room = rtc.Room()
        self._over = asyncio.Event()
        self._picture: tuple[rtc.VideoFrame, int] | None = None  # 最後に届いた映像と、その向き
        self._first_picture = asyncio.Event()
        self._voices: dict[str, Voice] = {}
        self._tasks: dict[str, asyncio.Task] = {}  # トラックごと

    async def run(self, url: str, token: str, finished: Callable[[], bool]) -> None:
        """finished() がTrueになるか、通話が終わるまで録る。"""
        self._room.on("track_subscribed", self._on_track)
        self._room.on("track_unsubscribed", lambda track, *_: self._forget(track.sid))
        self._room.on("track_muted", self._on_muted)
        self._room.on("reconnecting", lambda: log.warning("the connection was lost; reconnecting"))
        self._room.on("reconnected", lambda: log.info("reconnected"))
        self._room.on("disconnected", self._on_disconnected)
        async with asyncio.timeout(CONNECT_SECONDS):
            await self._room.connect(url, token)
        watching = asyncio.create_task(keep_subscribed(self._room, self._wants))
        try:
            with contextlib.suppress(TimeoutError):
                async with asyncio.timeout(FIRST_PICTURE_SECONDS):
                    await self._first_picture.wait()
            await self._write(lambda: self._over.is_set() or finished())
        finally:
            for task in (watching, *self._tasks.values()):
                task.cancel()
            await self._room.disconnect()

    async def _write(self, finished: Callable[[], bool]) -> None:
        """時計に合わせて、いまの映像と、たまった音を書く。"""
        clock = asyncio.get_running_loop().time
        begin, pictures, samples = clock(), 0, 0
        while not finished():
            if self._movie.error:
                raise self._movie.error
            now = clock() - begin
            due = int(now * FPS)
            if self._movie.waiting > TOO_BUSY:
                pictures = due + 1
            while pictures <= due:
                self._movie.add_video(pictures, *(self._picture or (None, 0)))
                pictures += 1
            while samples + BLOCK <= now * RATE - DELAY:
                self._movie.add_audio(samples, mix(list(self._voices.values())))
                samples += BLOCK
            for voice in self._voices.values():
                voice.catch_up()
            self.seconds = samples / RATE
            await asyncio.sleep(0.005)

    def _wants(self, person: rtc.RemoteParticipant, track: rtc.RemoteTrackPublication) -> bool:
        return track.kind == rtc.TrackKind.KIND_AUDIO or person.identity == self._broadcaster

    def _on_track(self, track: rtc.RemoteTrack, publication: rtc.RemoteTrackPublication,
                  person: rtc.RemoteParticipant) -> None:
        if not self._wants(person, publication):
            return
        if track.kind == rtc.TrackKind.KIND_VIDEO:
            work = self._watch(track)
        else:
            translated = person.kind == rtc.ParticipantKind.PARTICIPANT_KIND_AGENT
            voice = self._voices[track.sid] = Voice(1 if translated else 0)
            work = self._listen(track, voice)
        self._tasks[track.sid] = asyncio.create_task(work)

    def _on_disconnected(self, reason) -> None:
        log.info("disconnected: %s", rtc.DisconnectReason.Name(reason))
        self._over.set()

    def _on_muted(self, person: rtc.Participant, publication: rtc.TrackPublication) -> None:
        if (person.identity == self._broadcaster
                and publication.kind == rtc.TrackKind.KIND_VIDEO):
            self._picture = None  # カメラを止めた後に、最後の映像を映し続けない

    def _forget(self, sid: str) -> None:
        self._voices.pop(sid, None)
        if task := self._tasks.pop(sid, None):
            task.cancel()

    async def _watch(self, track: rtc.RemoteTrack) -> None:
        async for event in rtc.VideoStream(track, format=rtc.VideoBufferType.I420, capacity=1):
            self._picture = event.frame, event.rotation
            self._first_picture.set()

    async def _listen(self, track: rtc.RemoteTrack, voice: Voice) -> None:
        async for event in rtc.AudioStream(track, sample_rate=RATE, num_channels=1):
            voice.add(np.frombuffer(event.frame.data, np.int16))
