"""iPhoneシミュレーターのマイクに声の代わりの音を入れ、スピーカーから出た音を2秒ごとに測る。

仮想の音声装置（BlackHole）を2つ使う。Macの入力を2ch、出力を16chにしておく。
"""

import time

import numpy as np
import sounddevice as sd

RATE, CYCLE = 48000, 8


def device(name, key):
    return next(i for i, d in enumerate(sd.query_devices()) if name in d["name"] and d[key])


phase = 0
heard = []


def play(out, frames, *_):
    """4〜5秒の間だけ鳴らす。相手（peer.py）が話すのは0〜1秒。"""
    global phase
    t = (phase + np.arange(frames)) / RATE
    phase += frames
    level = 0.3 if 4 <= time.time() % CYCLE < 5 else 0
    out[:] = (level * np.sin(2 * np.pi * 300 * t))[:, None]


def record(data, *_):
    heard.append(data[:, 0].copy())


def strength(x, hz):
    """その高さの音の大きさ。1なら最大。"""
    t = np.arange(len(x)) / RATE
    return 2 * abs(np.mean(x * np.exp(-2j * np.pi * hz * t)))


with (sd.OutputStream(RATE, device=device("BlackHole 2ch", "max_output_channels"), channels=2, callback=play),
      sd.InputStream(RATE, device=device("BlackHole 16ch", "max_input_channels"), channels=2, callback=record)):
    while True:
        time.sleep(2)
        chunk, heard = np.concatenate(heard) if heard else np.zeros(1), []
        blocks = [chunk[i:i + RATE // 10] for i in range(0, len(chunk) - RATE // 10 + 1, RATE // 10)]
        translated = sum(strength(b, 440) > 0.002 for b in blocks) / 10
        any_sound = sum(np.sqrt(np.mean(b * b)) > 0.0005 for b in blocks) / 10
        print(time.strftime("%H:%M:%S", time.gmtime()),
              f"iPhoneのスピーカー: 訳の声 {translated:3.1f}秒 何かの音 {any_sound:3.1f}秒", flush=True)
