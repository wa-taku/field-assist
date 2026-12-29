"""録画ファイル（MP4）を作る。映像と、左に原音・右に翻訳音声を書く。"""

import asyncio
import itertools
import queue
import threading
from fractions import Fraction

import av
import av.filter
import numpy as np
from livekit import rtc

FPS = 30
RATE = 48000
BLOCK = RATE // 50  # 音を書く単位。20ミリ秒
KEYFRAME_SECONDS = 2  # この間隔でまとまりになる。途中で止まると、最後のまとまりだけを失う

# 録っている間は、途中で止まっても再生できる形。最後まで書くと、早送りできる普通のMP4に変わる
MOVFLAGS = "hybrid_fragmented+frag_keyframe+empty_moov+default_base_moof"

_ROTATE = {
    rtc.VideoRotation.VIDEO_ROTATION_90: [("transpose", "clock")],
    rtc.VideoRotation.VIDEO_ROTATION_180: [("hflip", ""), ("vflip", "")],
    rtc.VideoRotation.VIDEO_ROTATION_270: [("transpose", "cclock")],
}


class Output:
    """MP4の書き出し先。書き終わった所から、保存先に送れるように渡す。

    最後まで書くと、先頭の目印だけが直される。その部分は head に残しておき、送り直せるようにする。
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()  # 書くのは別のスレッド
        self._head = bytearray()
        self._rest = bytearray()  # まだ渡していない続き
        self._start = 0           # _rest の先頭が、ファイルの何バイト目か
        self._at = 0

    @property
    def head(self) -> bytes:
        with self._lock:
            return bytes(self._head)

    def write(self, data) -> int:
        with self._lock:
            size = len(data)
            into, at = ((self._rest, self._at - self._start) if self._at >= self._start
                        else (self._head, self._at))
            if into is self._head and at + size > len(self._head):
                raise OSError("渡し終えた部分を書き換えようとしました")
            into[at:at + size] = data
            self._at += size
            return size

    def seek(self, offset: int, whence: int = 0) -> int:
        with self._lock:
            base = (0, self._at, self._start + len(self._rest))[whence]
            self._at = base + offset
            return self._at

    def tell(self) -> int:
        return self._at

    def take(self, everything: bool = False) -> bytes:
        """まだ渡していない続き。途中で終わっても再生できるように、映像のまとまりの終わりで切る。"""
        with self._lock:
            end = len(self._rest) if everything else 0
            at = 0
            while (box := self._box(at)) is not None:
                kind, at = box
                if kind == b"moov" and not self._head:
                    self._head = self._rest[:at]
                    del self._rest[:at]
                    self._start += at
                    end, at = max(end - at, 0), 0
                elif kind == b"mdat":
                    end = max(end, at)
            data = bytes(self._rest[:end])
            del self._rest[:end]
            self._start += end
            return data

    def _box(self, at: int) -> tuple[bytes, int] | None:
        """atから始まる部品の種類と、その終わり。まだ書き終わっていなければNone。"""
        header = self._rest[at:at + 16]
        if len(header) < 8:
            return None
        size = int.from_bytes(header[:4])
        if size == 1:  # 4GBを超える部品
            size = int.from_bytes(header[8:16])
        if size < 8 or at + size > len(self._rest):
            return None
        return bytes(header[4:8]), at + size


class Fit:
    """向きや大きさの違う映像を、録画の大きさに収める。余った所は黒くする。"""

    def __init__(self, width: int, height: int) -> None:
        self._size = width, height
        self._shape, self._graph = None, None
        self._black = av.VideoFrame(width, height, "yuv420p")
        for plane, value in zip(self._black.planes, (16, 128, 128), strict=True):
            plane.update(bytes([value]) * plane.buffer_size)

    def __call__(self, frame: rtc.VideoFrame | None, rotation: int) -> av.VideoFrame:
        if frame is None:
            return self._black
        shape = frame.width, frame.height, rotation
        picture = _to_av(frame)
        if shape[:2] == self._size and rotation not in _ROTATE:
            return picture
        if shape != self._shape:
            self._shape, self._graph = shape, self._build(*shape)
        self._graph.push(picture)
        return self._graph.pull()

    def _build(self, width: int, height: int, rotation: int) -> av.filter.Graph:
        w, h = self._size
        graph = av.filter.Graph()
        nodes = [graph.add_buffer(width=width, height=height, format="yuv420p",
                                  time_base=Fraction(1, FPS))]
        for name, options in [
                *_ROTATE.get(rotation, []),
                ("scale", f"{w}:{h}:force_original_aspect_ratio=decrease:force_divisible_by=2"),
                ("pad", f"{w}:{h}:(ow-iw)/2:(oh-ih)/2"), ("setsar", "1"), ("buffersink", "")]:
            nodes.append(graph.add(name, options))
        graph.link_nodes(*nodes).configure()
        return graph


def _to_av(frame: rtc.VideoFrame) -> av.VideoFrame:
    """I420の映像を写す。縮小された映像は、幅や高さが奇数のことがある。"""
    picture = av.VideoFrame(frame.width, frame.height, "yuv420p")
    data = np.frombuffer(frame.data, np.uint8)
    at = 0
    for i, plane in enumerate(picture.planes):
        w, h = ((frame.width, frame.height) if i == 0
                else ((frame.width + 1) // 2, (frame.height + 1) // 2))
        np.frombuffer(plane, np.uint8).reshape(-1, plane.line_size)[:h, :w] = (
            data[at:at + w * h].reshape(h, w))
        at += w * h
    return picture


def _turned(size: tuple[int, int], frame: rtc.VideoFrame, rotation: int) -> tuple[int, int]:
    """録画の大きさを、映像に合わせて縦長か横長にする。"""
    sideways = rotation in (rtc.VideoRotation.VIDEO_ROTATION_90,
                            rtc.VideoRotation.VIDEO_ROTATION_270)
    width, height = (frame.height, frame.width) if sideways else (frame.width, frame.height)
    if width == height:
        return size
    return (max(size), min(size)) if width > height else (min(size), max(size))


class Movie:
    """別のスレッドで圧縮しながら、output に書く。

    縦長か横長かは、最初の映像で決める。幅と高さの指定は、カメラが止まっているときに使う。
    """

    def __init__(self, width: int, height: int) -> None:
        self.output = Output()
        self.error: Exception | None = None
        self._size = width, height
        self._queue: queue.SimpleQueue = queue.SimpleQueue()
        self._thread = threading.Thread(target=self._run, name="movie", daemon=True)
        self._thread.start()

    @property
    def waiting(self) -> int:
        """圧縮を待っている数。"""
        return self._queue.qsize()

    def add_video(self, at: int, frame: rtc.VideoFrame | None, rotation: int = 0) -> None:
        """at枚目の映像。Noneなら黒。"""
        self._queue.put((at, frame, rotation))

    def add_audio(self, at: int, samples: np.ndarray) -> None:
        """at番目の音。形は（BLOCK, 2）の16ビット。"""
        self._queue.put((at, samples, None))

    async def close(self) -> None:
        """残りを圧縮し、ファイルを仕上げる。"""
        self._queue.put(None)
        await asyncio.to_thread(self._thread.join)

    def _run(self) -> None:
        try:
            self._encode()
        except Exception as e:
            self.error = e

    def _encode(self) -> None:
        items = iter(self._queue.get, None)
        first = next(items, None)
        width, height = self._size
        if first and isinstance(first[1], rtc.VideoFrame):
            width, height = _turned(self._size, *first[1:])
        fit = Fit(width, height)
        with av.open(self.output, "w", format="mp4", options={"movflags": MOVFLAGS}) as file:
            video, audio = file.add_stream("libx264", rate=FPS), file.add_stream("aac", rate=RATE)
            v, a = video.codec_context, audio.codec_context
            v.width, v.height, v.pix_fmt = width, height, "yuv420p"
            v.gop_size, v.thread_count = FPS * KEYFRAME_SECONDS, 1
            # 動きの少ない映像は小さく、多くても1時間に約1.2GBに収める
            v.bit_rate = 0
            v.options = {"preset": "veryfast", "crf": "24", "maxrate": "2500k", "bufsize": "5000k"}
            a.layout, a.bit_rate = "stereo", 128_000
            for at, data, rotation in itertools.chain([first] if first else [], items):
                if rotation is None:
                    frame = av.AudioFrame.from_ndarray(data.reshape(1, -1), "s16", "stereo")
                    frame.sample_rate, frame.time_base = RATE, Fraction(1, RATE)
                    stream = audio
                else:
                    frame = fit(data, rotation)
                    frame.time_base = Fraction(1, FPS)
                    stream = video
                frame.pts = at
                file.mux(stream.encode(frame))
            for stream in (video, audio):
                file.mux(stream.encode(None))
