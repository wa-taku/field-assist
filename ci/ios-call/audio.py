"""iPhoneシミュレーターのマイクに声の代わりの音を入れ、スピーカーから出た音を2秒ごとに測る。

仮想の音声装置（BlackHole）を使う。ふだんは、Macの入力を2ch、出力を16chにしておく。
64chは、通話中に替える先（イヤホンの代わり）で、入力と出力の両方に使う。
使い方: audio.py 合図のファイルを置くフォルダ usual（ふだんの装置）か other（替える先）
  echo   があると、スピーカーの音をマイクに戻す（イヤホンなしで使うときの回り込み）
  other  の中身が変わると、64chを開き直す（周波数を変えた後に使う）
  quiet  があると、声の代わりの音を止める
  talk   を置くと、Macが読み上げた英語を、1回だけマイクに入れる
"""

import faulthandler
import pathlib
import subprocess
import sys
import time
import wave

import numpy as np
import sounddevice as sd

RATE, CYCLE = 48000, 8
TONE = 450  # 訳の声の高さ。擬似翻訳は、440Hzの音を20ミリ秒ずつつなぐので、この高さが一番強い
LAG = RATE // 8  # スピーカーの音がマイクに戻るまでの遅れ
ECHO = 0.1  # 戻す音の大きさ。声は0.3
folder = pathlib.Path(sys.argv[1])


class Loop:
    """スピーカーの音を、0.1秒ほど遅らせてマイクに戻す。"""

    def __init__(self):
        self.on, self.ring, self.wrote, self.read = False, np.zeros(RATE), 0, 0

    def put(self, x):
        self.ring[(self.wrote + np.arange(len(x))) % len(self.ring)] = x
        self.wrote += len(x)

    def take(self, frames):
        if not self.on:
            return 0
        if not 0 <= self.wrote - self.read - frames <= 4 * LAG:
            self.read = max(self.wrote - LAG - frames, 0)
        x = self.ring[(self.read + np.arange(frames)) % len(self.ring)]
        self.read += frames
        # シミュレーターの音は小さい。相手に届けば必ず測れるよう、大きさをそろえて戻す
        loudest = np.abs(self.ring).max()
        return x * ECHO / loudest if loudest > 0.0005 else 0


def device(name, key):
    return next(i for i, d in enumerate(sd.query_devices()) if name in d["name"] and d[key])


def strength(x, hz):
    """その高さの音の大きさ。1なら最大。"""
    t = np.arange(len(x)) / RATE
    return 2 * abs(np.mean(x * np.exp(-2j * np.pi * hz * t)))


class Speech:
    """人の言葉を、頼まれたときだけマイクに入れる。"""

    def __init__(self):
        file = str(folder / "speech.wav")
        subprocess.run(["say", "-o", file, f"--data-format=LEI16@{RATE}",
                        "Could you translate this sign into Japanese for me?"], check=True, timeout=60)
        with wave.open(file) as f:
            assert (f.getframerate(), f.getsampwidth(), f.getnchannels()) == (RATE, 2, 1)
            self.sound = np.frombuffer(f.readframes(f.getnframes()), "<i2") / 32768
        self.at, self.quiet = len(self.sound), False

    def look(self):
        self.quiet = (folder / "quiet").exists()
        if (folder / "talk").exists():
            (folder / "talk").unlink()
            self.at = 0
            report(f"マイクに、人の言葉を{len(self.sound) / RATE:.1f}秒入れる")

    def take(self, frames):
        x = self.sound[self.at:self.at + frames]
        self.at += len(x)
        return np.pad(x, (0, frames - len(x)))


def voice(loop=None, speech=None):
    """6〜7秒の間だけ鳴らす。相手（peer.py）が話すのは0〜1秒で、その訳は、5秒ごろまでに再生が終わる。"""
    phase = 0

    def play(out, frames, *_):
        nonlocal phase
        t = (phase + np.arange(frames)) / RATE
        phase += frames
        level = 0.3 if 6 <= time.time() % CYCLE < 7 and not (speech and speech.quiet) else 0
        x = level * np.sin(2 * np.pi * 300 * t)
        if speech:
            x = x + speech.take(frames)
        out[:] = (x + loop.take(frames) if loop else x)[:, None]

    return play


def listener(heard, loop=None):
    def record(data, *_):
        heard.append(data[:, 0].copy())
        if loop:
            loop.put(data[:, 0])

    return record


def opened(name, heard, loop=None, speech=None):
    """nameが2つなら、マイクになる装置とスピーカーになる装置。"""
    microphone, speaker = name
    streams = [
        sd.OutputStream(RATE, device=device(microphone, "max_output_channels"), channels=2, callback=voice(loop, speech)),
        sd.InputStream(RATE, device=device(speaker, "max_input_channels"), channels=2, callback=listener(heard, loop))]
    for stream in streams:
        stream.start()
    return streams


def measure(heard):
    chunk = np.concatenate(heard) if heard else np.zeros(1)
    heard.clear()
    blocks = [chunk[i:i + RATE // 10] for i in range(0, len(chunk) - RATE // 10 + 1, RATE // 10)]
    return (sum(strength(b, TONE) > 0.002 for b in blocks) / 10,
            sum(np.sqrt(np.mean(b * b)) > 0.0005 for b in blocks) / 10, np.abs(chunk).max())


def report(*words):
    print(time.strftime("%H:%M:%S", time.gmtime()), *words, flush=True)


def usual():
    loop, heard, speech = Loop(), [], Speech()
    streams = opened(("BlackHole 2ch", "BlackHole 16ch"), heard, loop, speech)
    while streams:
        time.sleep(2)
        speech.look()
        loop.on = (folder / "echo").exists()
        translated, any_sound, loudest = measure(heard)
        report(f"iPhoneのスピーカー: 訳の声 {translated:3.1f}秒 何かの音 {any_sound:3.1f}秒 最大 {loudest:.3f}"
               f"{' | 回り込みあり' if loop.on else ''}")


def other():
    heard, order, name = [], "", ("BlackHole 64ch", "BlackHole 64ch")
    streams = opened(name, heard)
    while True:
        time.sleep(2)
        wanted = (folder / "other").read_text() if (folder / "other").exists() else ""
        if wanted != order:
            for stream in streams:
                stream.close()
            heard.clear()
            streams, order = opened(name, heard), wanted
        report(f"替えた先のスピーカー: 訳の声 {measure(heard)[0]:3.1f}秒")


if __name__ == "__main__":
    faulthandler.dump_traceback_later(15)  # 装置を開くところで固まったら、どこで止まったかを残す
    {"usual": usual, "other": other}[sys.argv[2]]()
