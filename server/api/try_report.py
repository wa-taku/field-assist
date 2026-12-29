"""作り物の会話を、設定したモデルにまとめさせて表示する。データベースは使わない。

    SUMMARY_ENGINE=gemini GOOGLE_CLOUD_PROJECT=... python -m api.try_report samples/call.json
"""

import asyncio
import json
import os
import sys
import time
from pathlib import Path

from agent.glossary import GLOSSARY, load_scenes

from .config import summary_config
from .summarizer import KINDS, Call, create_model, summarize

HEADINGS = dict(zip(KINDS, ("行った作業", "確認した状態", "支援者の指示", "残っている作業", "注意点")))
WARNING = "　**← 字幕にない数値。確かめる**"


def markdown(content: dict, call: Call) -> str:
    """言語ごとのまとめ。（）の中は、もとになった字幕の番号。"""
    number = {c["id"]: i for i, c in enumerate(call.captions, 1)}
    lines = []
    for code in call.languages:
        lines += [f"## {code}", "", content["summary"][code]
                  + (WARNING if content["summary_unproven"] else ""), ""]
        for kind, heading in HEADINGS.items():
            if items := [i for i in content["items"] if i["kind"] == kind]:
                lines += [f"### {heading}", ""]
                lines += [f"- {i['texts'][code]}（{', '.join(str(number[c]) for c in i['captions'])}）"
                          + (WARNING if i["unproven"] else "") for i in items] + [""]
    return "\n".join(lines)


def load_call(path: str) -> Call:
    sample = json.loads(Path(path).read_text("utf-8"))
    setting = next((s["setting"] for s in load_scenes(GLOSSARY) if s["id"] == sample["scene"]), "")
    return Call(sample["captions"], "worker", sample["languages"], setting)


async def main(path: str) -> None:
    config = summary_config(os.environ)
    if config is None:
        sys.exit("SUMMARY_ENGINE に gemini か fake を設定してください")
    model, call, started = create_model(config), load_call(path), time.monotonic()
    try:
        content = await summarize(model, call)
    finally:
        await model.aclose()
    print(markdown(content, call))
    print(f"（{model.name}、{time.monotonic() - started:.1f}秒）")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1]))
