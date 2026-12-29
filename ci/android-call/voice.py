"""仮想端末のマイクに、相手役（peer.py）が「声」として数える高さの音を、8秒ごとに1秒鳴らす。

アプリは、訳の音を流している間はマイクを止める。相手役の声の訳と重ならないよう、相手役から6秒ずらす。
使い方: voice.py 音声装置の名前
"""

import math
import struct
import subprocess
import sys
import tempfile
import time
import wave

RATE = 48000

with tempfile.NamedTemporaryFile(suffix=".wav") as sound:
    with wave.open(sound.name, "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(b"".join(struct.pack("<h", int(9000 * math.sin(2 * math.pi * 300 * i / RATE))) for i in range(RATE)))
    while True:
        time.sleep((6 - time.time()) % 8)
        subprocess.run(["paplay", f"--device={sys.argv[1]}", sound.name], check=True)
