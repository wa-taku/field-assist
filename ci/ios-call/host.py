"""試験（CallTests.swift）の中からはできない操作を、Macの側で代わりに行う。

操作の記録（steps.log）に「頼む: 操作」と書かれたら動く。
使い方: host.py 操作の記録 合図のファイルを置くフォルダ
"""

import ctypes
import json
import pathlib
import re
import subprocess
import sys
import threading
import time

steps, folder = map(pathlib.Path, sys.argv[1:])
name = steps.name.removesuffix("-steps.log")
SERVERS = "livekit-server|uvicorn"


def run(*command):
    done = subprocess.run(command, capture_output=True, text=True)
    return (done.stdout + done.stderr).strip().replace("\n", " / ")


def switch(kind, name):
    return run("SwitchAudioSource", "-t", kind, "-s", name)


def switch_both(microphone, speaker):
    """続けて替えると、シミュレーターの音声の部品がまれに固まるので、間を空ける。"""
    first = switch("input", microphone)
    time.sleep(3)
    return f"{first} / {switch('output', speaker)}"


def set_rate(name, rate):
    """音声装置の周波数を変える。Bluetoothのイヤホンでマイクを使うと、16000Hzなどになる。"""
    listed = subprocess.run(["SwitchAudioSource", "-a", "-f", "json"], capture_output=True, text=True).stdout
    number = next(int(d["id"]) for d in map(json.loads, listed.splitlines()) if d["name"] == name)
    code = lambda text: int.from_bytes(text.encode(), "big")
    address = (ctypes.c_uint32 * 3)(code("nsrt"), code("glob"), 0)
    core = ctypes.CDLL("/System/Library/Frameworks/CoreAudio.framework/CoreAudio")
    return core.AudioObjectSetPropertyData(
        ctypes.c_uint32(number), address, ctypes.c_uint32(0), None, ctypes.c_uint32(8),
        ctypes.byref(ctypes.c_double(rate)))


def look_inside():
    """アプリが固まったときに、どの処理が何を待っているかを残す。

    アプリがOSの返事を待っていることもあるので、Mac全体を調べる。時間がかかるので、終わるのは待たない。
    """
    app = run("pgrep", "-x", "Runner")
    if not app:
        return "アプリが動いていない"
    record = folder / f"{name}-stack-{time.strftime('%H%M%S', time.gmtime())}.txt"
    subprocess.Popen(["sudo", "spindump", app, "2", "10", "-noBinary", "-o", str(record)],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return f"アプリの中を調べる {record.name}"


def watch_freeze():
    """画面の処理が返事をしないと、アプリに差し込んだ部品（probe.m）が書いたら、すぐに中を調べる。

    この結果は print しない。試験は、頼んだ操作の結果を行の数で待っている。
    """
    probe, seen = folder / f"{name}-probe.log", 0
    while True:
        text = probe.read_text(errors="replace") if probe.exists() else ""
        if (count := text.count("画面の処理が、返事をしない")) > seen:
            look_inside()
        seen = count
        time.sleep(1)


def voice_returned(seconds=23, slow=False):
    """電話が切れた後、アプリが裏のままでも、iPhoneの音声が相手に届き始めるか。

    ふつうは数秒で戻るが、混んだMacでは20秒近くかかることがある。アプリは25秒待つので、その間に戻ればよい。
    """
    since, start, looked = time.strftime("%H:%M:%S", time.gmtime()), time.time(), ""
    while time.time() < start + seconds:
        if not looked and not slow and time.time() > start + 5:  # 10秒ほどで動き出すことがあるので、早めに調べる
            looked = " / " + look_inside()
        for line in (folder / f"{name}-peer.log").read_text().splitlines():
            if line[:8] > since and re.search(r"iPhoneから: .*音声 +[1-9]", line):
                late = time.time() - start
                return f"戻った {line[:8]}{f'（遅い {late:.0f}秒）' if late > 9 and not slow else ''}{looked}"
        time.sleep(0.5)
    (folder / f"{name}.bad").touch()
    return f"戻らない{looked}"


def do(order):
    match order:
        case "Macを忙しくする":  # CPUの数より多く、普通の優先度で空回りさせる
            for _ in range(6):
                subprocess.Popen(["yes"], stdout=subprocess.DEVNULL)
        case "Macを休ませる":
            return run("pkill", "-x", "yes")
        case "回り込みを入れる":
            (folder / "echo").touch()
        case "回り込みを切る":
            (folder / "echo").unlink(missing_ok=True)
        case "相手を保留にする":  # 相手役（peer.py）が見ている
            (folder / "hold").touch()
        case "相手の保留を終える":
            (folder / "hold").unlink(missing_ok=True)
        case "相手がAIに聞く":
            (folder / "ask").touch()
        case "出力先だけ替える":
            return switch("output", "BlackHole 64ch")
        case "イヤホンに替える":  # マイクも替わり、周波数も変わる
            result = f"周波数の変更 {set_rate('BlackHole 64ch', 16000)}"
            time.sleep(1)
            (folder / "other").write_text("16000")
            return f"{result} / {switch_both('BlackHole 64ch', 'BlackHole 64ch')}"
        case "元に戻す":
            return switch_both("BlackHole 2ch", "BlackHole 16ch")
        case "電話の後、音声が戻るかを見る":
            return voice_returned()
        case "電話の後、遅れて音声が戻るかを見る":
            return voice_returned(28, slow=True)
        case "アプリの中を調べる":
            return look_inside()
        case "サーバーを止める":  # 返事が来なくなる。シミュレーターの通信だけを切ることは、できない
            return run("pkill", "-STOP", "-f", SERVERS)
        case "サーバーを動かす":
            return run("pkill", "-CONT", "-f", SERVERS)
        case "アプリを止める":
            return run("pkill", "-STOP", "-x", "Runner")
        case "アプリを動かす":
            return run("pkill", "-CONT", "-x", "Runner")
        case _:
            return "知らない操作"


if __name__ == "__main__":
    threading.Thread(target=watch_freeze, daemon=True).start()
    done = 0
    while True:
        lines = steps.read_text().splitlines() if steps.exists() else []
        for line in lines[done:]:
            if " 頼む: " in line:
                order = line.split(" 頼む: ")[1]
                print(time.strftime("%H:%M:%S", time.gmtime()), order, do(order) or "", flush=True)
        done = len(lines)
        time.sleep(0.2)
