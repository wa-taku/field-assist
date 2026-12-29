"""シミュレーターが無視する「裏のアプリを止める」というOSの判断を、代わりに実行する。

シミュレーターは、裏で音声を使えるアプリを止めない。その代わり優先度を下げるので、混んだMacでは
アプリがほとんど動かず、実機のどちらの動き（止まる、動き続ける）とも違ってしまう。
OSの記録を読み、止めると決めたら止め、動かすと決めたら動かして、優先度を元に戻す。
使い方: sudo python lifecycle.py アプリとOSの記録 [lift]
lift を付けると、OSの判断をする処理（runningboardd）の優先度を上げる。実機ではいつも優先されるが、
シミュレーターではいちばん低く、混んだMacでは判断そのものが遅れる。
"""

import os
import pathlib
import re
import signal
import subprocess
import sys
import time

PRIO_DARWIN_ROLE, ROLE_UI = 6, 2
decided = re.compile(r"app<com\.example\.remoteAssist[^>]*>(?::\d+\])?:? (?:(running-\w+)|Set darwin role to: (\w+))")


def act(state, role):
    found = subprocess.run(["pgrep", "-x", "Runner"], capture_output=True, text=True).stdout.split()
    for pid in map(int, found):
        try:
            if state:
                os.kill(pid, signal.SIGSTOP if state == "running-suspended" else signal.SIGCONT)
            elif role in ("Background", "None"):
                os.setpriority(PRIO_DARWIN_ROLE, pid, ROLE_UI)
                return f"優先度を戻した（{os.getpriority(PRIO_DARWIN_ROLE, pid)}）"
        except OSError as problem:
            return f"できない: {problem}"
    return {"running-suspended": "アプリを止めた", "running-active": "アプリを動かした"}.get(state, "")


def lift():
    """シミュレーターの runningboardd の優先度を上げる。Mac自身の runningboardd には触れない。"""
    found = subprocess.run(["pgrep", "-f", "RuntimeRoot/usr/libexec/runningboardd"], capture_output=True, text=True)
    for pid in map(int, found.stdout.split()):
        def level():
            return subprocess.run(["ps", "-o", "pri=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        before = level()
        done = subprocess.run(["taskpolicy", "-B", "-p", str(pid)], capture_output=True, text=True)
        try:
            os.setpriority(PRIO_DARWIN_ROLE, pid, ROLE_UI)
            note = ""
        except OSError as problem:
            note = f" {problem}"
        time.sleep(1)
        print(time.strftime("%H:%M:%S", time.gmtime()), f"runningboardd {pid} の優先度 {before} → {level()}",
              done.stderr.strip() + note, flush=True)


if "lift" in sys.argv[2:]:
    lift()
log = pathlib.Path(sys.argv[1])
while not log.exists():
    time.sleep(0.1)
with log.open(errors="replace") as lines:
    rest = ""
    while True:
        rest += lines.readline()
        if not rest.endswith("\n"):
            time.sleep(0.02)
            continue
        line, rest = rest, ""
        if "runningboardd[" in line and (found := decided.search(line)):
            result = act(*found.groups())
            print(time.strftime("%H:%M:%S", time.gmtime()), "OSの判断:", found[1] or f"優先度 {found[2]}",
                  f"（{line[11:23]}）", result, flush=True)
