"""assets/silero_vad.bin を作り直す。声の検出モデル（Silero VAD 6.3、MIT）の重みを、並べ直さずにつなげるだけ。

最初の層（音を周波数に分ける計算）は式で書けるので、入れない。読み方は lib/core/silero_vad.dart にある。
使い方: python tool/silero_vad.py silero_vad-6.3-py3-none-any.whl
（配布元: https://pypi.org/project/silero-vad/ 。中の silero_vad_16k.safetensors を使う）
"""

import json
import pathlib
import struct
import sys
import zipfile

ORDER = ["conv1", "conv2", "conv3", "conv4", "lstm_cell.ih", "lstm_cell.hh", "final_conv"]

data = zipfile.ZipFile(sys.argv[1]).read("silero_vad/data/silero_vad_16k.safetensors")
start = 8 + struct.unpack("<Q", data[:8])[0]
tensors = json.loads(data[8:start])


def read(name: str) -> bytes:
    assert tensors[name]["dtype"] == "F32"
    first, last = tensors[name]["data_offsets"]
    return data[start + first:start + last]


out = b""
for layer in ORDER:
    name, _, part = layer.partition(".")
    for kind in ("weight", "bias"):
        out += read(f"{name}.{kind}_{part}" if part else f"{name}.{kind}")
pathlib.Path(__file__).parent.parent.joinpath("assets/silero_vad.bin").write_bytes(out)
print(len(out), "バイト")
