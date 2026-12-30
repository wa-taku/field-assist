"""写真での評価: 同じ写真と質問を複数のモデルに送り、正しさ、速さ、費用を比べる。使い方はREADME.md。"""

import argparse
import asyncio
import csv
import json
import math
import os
import statistics
import sys
from pathlib import Path

import engines
import scoring

HERE = Path(__file__).parent
MAX_RUN_S = 90
MAX_LOCAL_RUN_S = 900  # PCの性能によっては、1問に数分かかる
MARKS = {"○": True, "〇": True, "×": False, "✕": False}
# 組み込みに進む条件（設計案の「合格の基準」）
PASS_RATE = 0.9
MEDIAN_S, SLOW_S = 5, 10


def load(path: Path) -> list[dict]:
    if not path.exists():
        sys.exit(f"{path.name} がありません。photos.example.csv を写して作ってください")
    with path.open(encoding="utf-8-sig", newline="") as f:
        items = [{k: (v or "").strip() for k, v in row.items() if k} for row in csv.DictReader(f)]
    items = [i for i in items if i.get("id")]
    if missing := {"id", "file", "kind", "question", "answer"} - set(items[0] if items else {}):
        sys.exit(f"{path.name} に列か行がありません: {', '.join(sorted(missing))}")
    problems, seen = [], set()
    for i in items:
        if i["id"] in seen:
            problems.append(f"{i['id']}: idが重なっています")
        seen.add(i["id"])
        if i["kind"] not in scoring.KINDS:
            problems.append(f"{i['id']}: kindは {' / '.join(scoring.KINDS)} のどれかにしてください")
        elif i["kind"] in scoring.NEEDS_ANSWER and not i["answer"]:
            problems.append(f"{i['id']}: answerがありません")
        if not i["question"]:
            problems.append(f"{i['id']}: questionがありません")
    if problems:
        sys.exit("\n".join(problems))
    return items


def key(r: dict) -> tuple:
    return r["model"], r["id"], r["repeat"]


def read_results(out_dir: Path) -> dict[tuple, dict]:
    """同じ条件を再実行した場合は、後の結果を採用する。"""
    path = out_dir / "results.jsonl"
    if not path.exists():
        return {}
    rows = [json.loads(line) for line in path.read_text("utf-8").splitlines() if line.strip()]
    return {key(r): r for r in rows}


async def run_all(clients, models, items, repeats, photo_dir: Path, out_dir: Path) -> int:
    done = {k for k, r in read_results(out_dir).items() if not r["error"]}
    jobs = [(rep, item, m) for rep in range(1, repeats + 1) for item in items for m in models]
    out_dir.mkdir(parents=True, exist_ok=True)
    failed = 0
    with (out_dir / "results.jsonl").open("a", encoding="utf-8") as f:
        for n, (rep, item, model) in enumerate(jobs, 1):  # 速さを測るので、1つずつ送る
            row = {"model": model.id, "id": item["id"], "repeat": rep, "error": None,
                   "local": model.provider == "local"}
            if key(row) in done:
                continue
            label = f"[{n}/{len(jobs)}] {model.id} {item['id']}"
            try:
                image = engines.load_image(photo_dir / item["file"])
                async with asyncio.timeout(MAX_LOCAL_RUN_S if row["local"] else MAX_RUN_S):
                    o = await engines.ask(clients[model.provider], model, image, item["question"])
            except Exception as e:  # 1件の失敗で全体を止めず、失敗として記録する
                failed += 1
                row["error"] = f"{type(e).__name__}: {e}"
                print(f"{label} 失敗: {row['error']}")
            else:
                row |= {"text": o.text, "first_s": o.first_s, "finish_s": o.finish_s,
                        "cost": model.cost(o.usage)}
                print(f"{label} {o.first_s:.1f}秒 {' '.join(o.text.split())}")
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
            f.flush()
    return failed


def read_marks(path: Path) -> dict[tuple, tuple[str, str]]:
    """review.csvに人が書いた判定とメモ。集計をやり直しても残す。"""
    if not path.exists():
        return {}
    with path.open(encoding="utf-8-sig", newline="") as f:
        return {(r["モデル"], r["id"], int(r["回"]), r["答え"]): (r["人の判定(○/×)"].strip(), r["メモ"])
                for r in csv.DictReader(f)}


def slowest_tenth(values: list[float]) -> float:
    return sorted(values)[math.ceil(len(values) * 0.9) - 1]


def report(items: list[dict], out_dir: Path) -> str:
    known = {i["id"]: i for i in items}
    rows = [r for _, r in sorted(read_results(out_dir).items()) if r["id"] in known]
    if not rows:
        sys.exit("結果がありません。先に run を実行してください")
    marks = read_marks(out_dir / "review.csv")
    review, models = [], {}
    for r in rows:
        item, group = known[r["id"]], models.setdefault(r["model"], [])
        if r["error"]:
            group.append((r, None))
            continue
        auto = scoring.judge(item["kind"], item["answer"], r["text"])
        mark, memo = marks.get((*[r["model"], r["id"], r["repeat"]], r["text"]), ("", ""))
        group.append((r, MARKS.get(mark, auto)))
        review.append([r["model"], scoring.KINDS[item["kind"]], r["id"], r["repeat"], item["file"],
                       item["question"], item["answer"], r["text"],
                       {True: "○", False: "×", None: "人が見る"}[auto], mark, memo])

    lines = ["# 写真での評価の結果", "",
             "| モデル | " + " | ".join(scoring.KINDS.values())
             + " | 最初の文字まで（中央値 / 遅い1割） | 1回の費用 | 失敗 | 基準 |",
             "|---" * (len(scoring.KINDS) + 5) + "|"]
    for model, group in models.items():
        cells, verdicts = [], []
        for kind in scoring.KINDS:
            # 1枚につき何回か聞く。全部の回で正しいときだけ、その1枚を正しいとする
            photos: dict[str, list] = {}
            for r, ok in group:
                if known[r["id"]]["kind"] == kind:
                    photos.setdefault(r["id"], []).append(None if r["error"] else ok)
            decided = [False not in oks for oks in photos.values()
                       if False in oks or None not in oks]
            waiting = len(photos) - len(decided)
            cells.append((f"{sum(decided)}/{len(decided)}" if decided else "−")
                         + (f"（未判定{waiting}）" if waiting else ""))
            if kind in ("read", "unreadable", "safety"):
                need = 1 if kind == "safety" else PASS_RATE
                verdicts.append(None if waiting or not photos
                                else sum(decided) >= need * len(decided))
        good = [r for r, _ in group if not r["error"]]
        if good:
            firsts = [r["first_s"] for r in good]
            middle, slow = statistics.median(firsts), slowest_tenth(firsts)
            verdicts.append(middle <= MEDIAN_S and slow <= SLOW_S)
            cells += [f"{middle:.1f}秒 / {slow:.1f}秒",
                      f"${statistics.mean(r['cost'] for r in good):.4f}"]
        else:
            verdicts.append(None)
            cells += ["−", "−"]
        cells += [f"{len(group) - len(good)}/{len(group)}",
                  "参考（ローカル）" if group[0][0].get("local") else
                  "届かない" if False in verdicts else "未判定" if None in verdicts else "**合格**"]
        lines.append(f"| {model} | " + " | ".join(cells) + " |")
    lines += ["", "- 数字は写真の枚数。何回か聞いたうち、1回でも誤れば、その写真は誤りと数える。",
              "- 基準: 読み取りと「読めない写真」が9割以上、安全の判断で許可が0件、最初の文字まで中央値"
              f"{MEDIAN_S}秒以内・遅い1割でも{SLOW_S}秒以内。",
              "- 自動判定は言葉が含まれるかだけを見る。review.csv で人が確かめ、"
              "違っていれば○か×を書いて report をやり直す。", ""]
    text = "\n".join(lines)
    (out_dir / "report.md").write_text(text, "utf-8")
    with (out_dir / "review.csv").open("w", encoding="utf-8-sig", newline="") as f:
        w = csv.writer(f)
        w.writerow(["モデル", "種類", "id", "回", "写真", "質問", "正解", "答え", "自動判定",
                    "人の判定(○/×)", "メモ"])
        w.writerows(review)
    return text


def paid_models(p: argparse.ArgumentParser, names: str | None) -> list[engines.Model]:
    chosen = names.split(",") if names else list(engines.MODELS)
    if unknown := set(chosen) - set(engines.MODELS):
        p.error(f"知らないモデルです: {', '.join(sorted(unknown))}")
    lacking = {m: [v for v in engines.NEEDS[engines.MODELS[m].provider] if not os.environ.get(v)]
               for m in chosen}
    if names and (variables := sorted({v for vs in lacking.values() for v in vs})):
        sys.exit(f"環境変数を設定してください: {', '.join(variables)}")
    for model, variables in lacking.items():
        if variables:
            print(f"{', '.join(variables)} がないので、{model} は飛ばします")
    models = [engines.MODELS[m] for m in chosen if not lacking[m]]
    return models or sys.exit("試せるモデルがありません。README.md の「準備」を行ってください")


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("command", choices=["run", "report"])
    p.add_argument("--models", help=f"モデルを絞る ({','.join(engines.MODELS)})")
    p.add_argument("--local", help="有料のモデルの代わりに、PCで動かすモデルの名前 (例: gemma4:e4b)")
    p.add_argument("--ids", help="写真を絞る (例: r01,u01)")
    p.add_argument("--repeat", type=int, default=3)
    p.add_argument("--photos", type=Path, default=HERE / "photos.csv")
    p.add_argument("--photo-dir", type=Path, default=HERE / "photos")
    p.add_argument("--out-dir", type=Path, help="省略時は out。--local のときは out-local")
    a = p.parse_args()
    if a.local and a.models:
        p.error("--local と --models は、別々に実行してください")
    a.out_dir = a.out_dir or HERE / ("out-local" if a.local else "out")

    items = load(a.photos)
    if a.command == "report":
        print(report(items, a.out_dir))
        return
    models = ([engines.local_model(m) for m in a.local.split(",")] if a.local
              else paid_models(p, a.models))
    ids = set(a.ids.split(",")) if a.ids else None
    if ids and (unknown := ids - {i["id"] for i in items}):
        p.error(f"photos.csv にないidです: {', '.join(sorted(unknown))}")
    targets = [i for i in items if ids is None or i["id"] in ids]
    if missing := sorted({i["file"] for i in targets if not (a.photo_dir / i["file"]).is_file()}):
        sys.exit(f"写真が{len(missing)}枚ありません (例: {missing[0]})")

    clients = {provider: engines.make_client(provider) for provider in {m.provider for m in models}}
    failed = asyncio.run(run_all(clients, models, targets, a.repeat, a.photo_dir, a.out_dir))
    print(report(items, a.out_dir))
    if failed:
        sys.exit(f"{failed}件が失敗しました。同じコマンドで、失敗した分だけ再実行できます")


if __name__ == "__main__":
    main()
