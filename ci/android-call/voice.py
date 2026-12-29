"""仮想端末のマイクに、相手役（peer.py）が「声」として数える高さの音を、8秒ごとに1秒入れ続ける。

仮想端末を操作する窓口（-grpc 8554）の injectAudio を使う。音声装置のないマシンでも動く。
アプリは、訳の音を流している間はマイクを止める。相手役の声の訳と重ならないよう、相手役から6秒ずらす。
"""

import itertools
import math
import struct
import time

import grpc

RATE, STEP = 48000, 0.02  # 1回に送る長さは20ミリ秒
SIZE = int(RATE * STEP)
TONE = struct.pack(f"<{SIZE}h", *(int(9000 * math.sin(2 * math.pi * 300 * i / RATE)) for i in range(SIZE)))


def number(value):
    """Protocol Buffersの可変長の整数。"""
    out = b""
    while value > 127:
        out += bytes([value & 127 | 128])
        value >>= 7
    return out + bytes([value])


def packet(sound):
    """emulator_controller.proto の AudioPacket。形式は、48kHz、1チャンネル、16ビット。"""
    form = b"\x08" + number(RATE) + b"\x18\x01"
    return b"\x0a" + number(len(form)) + form + b"\x1a" + number(len(sound)) + sound


def voice():
    start, sounds = time.time(), {True: packet(TONE), False: packet(bytes(len(TONE)))}
    for i in itertools.count():
        time.sleep(max(0, start + i * STEP - time.time()))
        yield sounds[6 <= time.time() % 8 < 7]


with grpc.insecure_channel("127.0.0.1:8554") as channel:
    inject = channel.stream_unary("/android.emulation.control.EmulatorController/injectAudio")
    while True:
        try:
            inject(voice())
            print(time.strftime("%H:%M:%S"), "終わった", flush=True)
        except grpc.RpcError as error:
            print(time.strftime("%H:%M:%S"), error.code(), error.details(), flush=True)
        time.sleep(1)
