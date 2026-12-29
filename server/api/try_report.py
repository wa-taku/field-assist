"""作り物の会話を、設定したモデルにまとめさせて表示し、決めた点を調べる。データベースは使わない。

    SUMMARY_ENGINE=gemini GOOGLE_CLOUD_PROJECT=... python -m api.try_report samples/*.json
"""

import asyncio
import json
import os
import re
import sys
import time
from difflib import SequenceMatcher
from pathlib import Path

from agent.glossary import GLOSSARY, load_scenes

from .config import summary_config
from .summarizer import KINDS, Call, SummaryError, create_model, summarize

HEADINGS = dict(zip(KINDS, ("行った作業", "確認した状態", "支援者の指示", "残っている作業", "注意点")))
MAX_COPIED = 0.25  # 字幕とほぼ同じ文の割合。これを超えたら、書き直していないとみなす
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


def load(path: str) -> tuple[Call, dict]:
    sample = json.loads(Path(path).read_text("utf-8"))
    setting = next((s["setting"] for s in load_scenes(GLOSSARY) if s["id"] == sample["scene"]), "")
    return Call(sample["captions"], "worker", sample["languages"], setting), sample


def copied(content: dict, sample: dict) -> float:
    """もとの字幕とほとんど同じ文の割合。短い指示は同じになりやすいので、少しなら問題ない。"""
    said = {c["id"]: [_letters(c["source"]), _letters(c["translation"])] for c in sample["captions"]}
    pairs = [(_letters(text), [s for c in item["captions"] for s in said[c]])
             for item in content["items"] for text in item["texts"].values()]
    same = sum(any(SequenceMatcher(None, text, s).ratio() >= 0.9 for s in captions)
               for text, captions in pairs)
    return same / len(pairs) if pairs else 0.0


def _letters(text: str) -> str:
    return "".join(c for c in text.lower() if c.isalnum())


def grade(content: dict, sample: dict) -> list[tuple[bool, str]]:
    """見本に書いた「必ず入ること」と「入ってはいけないこと」を、文字の一致だけで調べる。

    言い回しが違うと外れることがあるので、最後は目で確かめる。
    """
    def found(rule: dict) -> bool:
        texts = ["\n".join(i["texts"].values()) for i in content["items"]
                 if i["kind"] in rule.get("kinds", KINDS)]
        if "kinds" not in rule:
            texts.append("\n".join(content["summary"].values()))
        return any(re.search(rule["text"], t, re.IGNORECASE) for t in texts)

    return ([(found(r), f"入っている: {r['about']}") for r in sample["must"]]
            + [(not found(r), f"入っていない: {r['about']}") for r in sample["never"]]
            + [(copied(content, sample) <= MAX_COPIED, "字幕の丸写しが少ない")])


async def main(paths: list[str]) -> None:
    config = summary_config(os.environ)
    if config is None:
        sys.exit("SUMMARY_ENGINE に gemini、local、fake のどれかを設定してください")
    model, results = create_model(config), []
    try:
        for path in paths:
            (call, sample), started = load(path), time.monotonic()
            print(f"# {Path(path).stem}\n")
            try:
                content = await summarize(model, call)
            except SummaryError as e:
                print(f"作れませんでした: {e}\n")
                results.append(False)
                continue
            print(markdown(content, call))
            for ok, about in (grades := grade(content, sample)):
                print(f"{'○' if ok else '×'} {about}")
            results += [ok for ok, _ in grades]
            print(f"（{model.name}、{time.monotonic() - started:.0f}秒）\n")
    finally:
        await model.aclose()
    print(f"{len(results)}項目のうち{sum(results)}項目が○")


if __name__ == "__main__":
    asyncio.run(main(sys.argv[1:]))
