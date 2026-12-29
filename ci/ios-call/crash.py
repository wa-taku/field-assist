"""アプリが異常終了したときの記録（.ips）から、終わった理由と、終わったときに動いていた処理を抜き出す。

使い方: crash.py 記録
"""

import json
import pathlib
import sys

report = json.loads(pathlib.Path(sys.argv[1]).read_text().split("\n", 1)[1])
for key in ("captureTime", "exception", "termination", "asi", "lastExceptionBacktrace"):
    if report.get(key):
        print(f"{key}: {json.dumps(report[key], ensure_ascii=False)[:1200]}")
images = report.get("usedImages", [])
for number, thread in enumerate(report.get("threads", [])):
    if number and not thread.get("triggered"):
        continue
    print(f"-- 処理 {number}: {thread.get('queue') or thread.get('name') or ''} {'（ここで終わった）' if thread.get('triggered') else ''}")
    for frame in thread.get("frames", [])[:25]:
        image = images[frame["imageIndex"]].get("name", "") if frame.get("imageIndex", -1) < len(images) else ""
        print(f"   {image} {frame.get('symbol', hex(frame.get('imageOffset', 0)))}")
