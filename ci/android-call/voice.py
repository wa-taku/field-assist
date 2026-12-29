"""仮想端末のマイクに入れる音を作る。相手役（peer.py）が「声」として数える高さで、8秒ごとに1秒鳴らす。

使い方: voice.py 音声ファイル
"""

import math
import struct
import sys
import wave

RATE = 48000

with wave.open(sys.argv[1], "wb") as file:
    file.setnchannels(1)
    file.setsampwidth(2)
    file.setframerate(RATE)
    file.writeframes(b"".join(
        struct.pack("<h", int(9000 * math.sin(2 * math.pi * 300 * i / RATE)) if i < RATE else 0) for i in range(RATE * 8)))
