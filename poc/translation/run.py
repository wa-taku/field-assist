"""翻訳PoC: 同じ音声を3つの条件で訳し、用語・数値・否定・遅延を比べる。使い方はREADME.md。"""

import argparse
import asyncio
import csv
import json
import os
import statistics
import sys
from dataclasses import asdict, fields
from pathlib import Path

import engines
import scoring

HERE = Path(__file__).parent
CONDITIONS = {"A": "用語集なし", "B": "用語集つき同時翻訳", "C": "用語優先モード"}
MAX_RUN_S = 180  # 1文にかける時間の上限


def load():
    testset = json.loads((HERE / "testset.json").read_text("utf-8"))
    terms = json.loads((HERE / "glossary.json").read_text("utf-8"))["terms"]
    return testset, terms


def make_client(location: str):
    from google import genai
    project = os.environ.get("GOOGLE_CLOUD_PROJECT")
    if not project:
        sys.exit("環境変数 GOOGLE_CLOUD_PROJECT に、Google CloudのプロジェクトIDを設定してください")
    return genai.Client(vertexai=True, project=project, location=location)


def key(r: dict) -> tuple:
    return r["condition"], r["src"], r["tgt"], r["id"], r["repeat"]


def read_results(path: Path) -> dict[tuple, dict]:
    """同じ条件を再実行した場合は、後の結果を採用する。"""
    if not path.exists():
        return {}
    rows = [json.loads(line) for line in path.read_text("utf-8").splitlines() if line.strip()]
    return {key(r): r for r in rows}


async def make_audio(client, models, items, langs, audio_dir: Path) -> None:
    for lang in langs:
        (audio_dir / lang).mkdir(parents=True, exist_ok=True)
        for item in items:
            path = audio_dir / lang / f"{item['id']}.wav"
            if path.exists():
                continue
            pcm = b"".join([d async for d in engines.synthesize(client, models, item[lang])])
            engines.write_wav(path, pcm, engines.OUT_RATE)
            print(f"作成 {path.relative_to(audio_dir.parent)}")


async def run_one(clients, models, timing, terms, item, cond, src, tgt, samples):
    if cond == "C":
        return await engines.cascade(clients["stt"], clients["main"], models, samples, src, tgt,
                                     terms, timing)
    prompt = engines.glossary_prompt(terms, src, tgt) if cond == "B" else None
    return await engines.live_translate(clients["main"], models, samples, tgt, prompt, timing)


async def run_all(clients, models, timing, terms, items, conditions, pairs, repeats,
                  audio_dir: Path, out_dir: Path) -> int:
    results = out_dir / "results.jsonl"
    finished = {k for k, r in read_results(results).items() if not r["error"]}
    jobs = [(rep, item, src, tgt, cond) for rep in range(1, repeats + 1) for item in items
            for src, tgt in pairs for cond in conditions]
    out_dir.mkdir(parents=True, exist_ok=True)
    failed = 0
    with results.open("a", encoding="utf-8") as f:
        for n, (rep, item, src, tgt, cond) in enumerate(jobs, 1):
            row = {"condition": cond, "src": src, "tgt": tgt, "id": item["id"], "repeat": rep,
                   "models": asdict(models)}
            label = f"[{n}/{len(jobs)}] {cond} {src}→{tgt} {item['id']}"
            if key(row) in finished:
                continue
            samples = engines.trim(engines.read_wav(audio_dir / src / f"{item['id']}.wav"))
            try:
                async with asyncio.timeout(MAX_RUN_S):
                    o = await run_one(clients, models, timing, terms, item, cond, src, tgt,
                                      samples)
            except Exception as e:  # 1件の失敗で全体を止めず、失敗として記録する
                failed += 1
                row |= {"error": f"{type(e).__name__}: {e}"}
                print(f"{label} 失敗: {row['error']}")
            else:
                wav = out_dir / "audio" / f"{cond}_{src}-{tgt}_{item['id']}_{rep}.wav"
                wav.parent.mkdir(exist_ok=True)
                engines.write_wav(wav, o.audio, engines.OUT_RATE)
                row |= {"error": None, "heard": o.heard, "translated": o.translated,
                        "first_audio_s": o.first_audio_s, "finish_s": o.finish_s}
                print(f"{label} {o.translated}")
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
            f.flush()
    return failed


def report(testset, terms, out_dir: Path) -> str:
    items = {i["id"]: i for i in testset["items"]}
    glossary = {t["id"]: t for t in terms}
    rows = sorted(read_results(out_dir / "results.jsonl").values(), key=key)
    if not rows:
        sys.exit("結果がありません。先に run を実行してください")

    groups: dict[tuple, list] = {}
    review = []
    for r in rows:
        group = groups.setdefault((r["src"], r["tgt"], r["condition"]), [])
        if r["error"]:
            group.append((r, None))
            continue
        item = items[r["id"]]
        s = scoring.score(item, r["src"], r["tgt"], r["heard"], r["translated"], glossary,
                          testset["units"])
        group.append((r, s))
        flags = []
        if s["terms_missed"]:
            flags.append("用語: " + " / ".join(s["terms_missed"]))
        if s["numbers_ok"] < s["numbers_total"]:
            flags.append("数値・単位")
        if s["negation_suspect"]:
            flags.append("肯定・否定")
        review.append([r["condition"], f"{r['src']}→{r['tgt']}", r["id"], r["repeat"],
                       "、".join(flags), item[r["src"]], item[r["tgt"]], r["heard"],
                       r["translated"], "", ""])

    def rate(ok, total):
        return f"{ok}/{total} ({ok / total:.0%})" if total else "−"

    def median(values):
        values = [v for v in values if v is not None]
        return f"{statistics.median(values):.1f}秒" if values else "−"

    lines = ["# 翻訳PoCの結果", "",
             "| 方向 | 条件 | 用語が登録どおり | 数値・単位 | 肯定・否定の要確認 | 原文から用語を検出 "
             "| 訳が聞こえ始めるまで | 話し終わりから聞き終わるまで | 失敗 |",
             "|---|---|---|---|---|---|---|---|---|"]
    for (src, tgt, cond), group in sorted(groups.items()):
        good = [(r, s) for r, s in group if s]
        total = lambda k: sum(s[k] for _, s in good)
        lines.append(
            f"| {src}→{tgt} | {cond}. {CONDITIONS[cond]} "
            f"| {rate(total('terms_ok'), total('terms_total'))} "
            f"| {rate(total('numbers_ok'), total('numbers_total'))} "
            f"| {total('negation_suspect')}/{len(good)}文 "
            f"| {rate(total('terms_heard'), total('terms_total'))} "
            f"| {median([r['first_audio_s'] for r, _ in good])} "
            f"| {median([r['finish_s'] for r, _ in good])} "
            f"| {len(group) - len(good)}/{len(group)} |")
    lines += ["", "- 遅延は中央値。失敗した分は、ほかの列の集計に含まない。",
              "- 「原文から用語を検出」は、用語カード（層2）を表示できる割合の目安。",
              "- 肯定・否定は、否定の言葉の有無だけを見た目印。正しいかどうかは review.csv で人が確認する。", ""]
    text = "\n".join(lines)
    (out_dir / "report.md").write_text(text, "utf-8")
    with (out_dir / "review.csv").open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["条件", "方向", "文", "回", "自動判定の指摘", "原文", "お手本", "認識した原文",
                    "訳", "人の判定(○/×)", "メモ"])
        w.writerows(review)
    return text


def main() -> None:
    testset, terms = load()
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("command", choices=["audio", "run", "report"])
    p.add_argument("--pairs", default="ja-en,en-ja,ja-zh,zh-ja", help="翻訳の方向 (例: ja-en,en-zh)")
    p.add_argument("--conditions", default="A,B,C")
    p.add_argument("--ids", help="文を絞る (例: t01,n01,p01)")
    p.add_argument("--repeat", type=int, default=1)
    p.add_argument("--audio-dir", type=Path, default=HERE / "audio")
    p.add_argument("--out-dir", type=Path, default=HERE / "out")
    p.add_argument("--stt-location", default="us", choices=["us", "eu"])
    for f in fields(engines.Models):
        p.add_argument(f"--{f.name}", default=f.default)
    a = p.parse_args()

    if a.command == "report":
        print(report(testset, terms, a.out_dir))
        return

    pairs = [tuple(x.split("-")) for x in a.pairs.split(",")]
    if any(len(x) != 2 or x[0] == x[1] or not set(x) <= set(scoring.LANGS) for x in pairs):
        p.error("--pairs は ja / en / zh の組み合わせで指定してください (例: ja-en,ja-zh)")
    conditions = a.conditions.split(",")
    if not set(conditions) <= set(CONDITIONS):
        p.error("--conditions は A,B,C から指定してください")
    ids = set(a.ids.split(",")) if a.ids else None
    if ids and (unknown := ids - {i["id"] for i in testset["items"]}):
        p.error(f"存在しない文です: {', '.join(sorted(unknown))}")
    items = [i for i in testset["items"] if ids is None or i["id"] in ids]
    models = engines.Models(**{f.name: getattr(a, f.name) for f in fields(engines.Models)})
    langs = sorted({src for src, _ in pairs})
    clients = {"main": make_client("global")}

    if a.command == "audio":
        asyncio.run(make_audio(clients["main"], models, items, langs, a.audio_dir))
        return
    missing = [f"{lang}/{i['id']}.wav" for lang in langs for i in items
               if not (a.audio_dir / lang / f"{i['id']}.wav").exists()]
    if missing:
        sys.exit(f"音声が{len(missing)}件ありません (例: {missing[0]})。先に audio を実行してください")
    if "C" in conditions:
        clients["stt"] = make_client(a.stt_location)
    failed = asyncio.run(run_all(clients, models, engines.Timing(), terms, items, conditions, pairs,
                                 a.repeat, a.audio_dir, a.out_dir))
    print(report(testset, terms, a.out_dir))
    if failed:
        sys.exit(f"{failed}件が失敗しました。同じコマンドで、失敗した分だけ再実行できます")


if __name__ == "__main__":
    main()
