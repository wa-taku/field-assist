"""現場の騒音と用語で、聞き取りと訳がどう変わるかを測る。使い方は docs/field-quality.md。

pickup     声の区切りが騒音に耐えるかを測る。Geminiにはつながず、認証もいらない
translate  本物のGeminiで訳し、騒音の種類と大きさ、用語集の有無ごとに比べる

騒音は作り物。--data のフォルダに、録音した声（voices/f01.wav）と騒音（noise/名前.wav）を置くと、それを使う。
"""

import argparse
import asyncio
import csv
import json
import logging
import os
import re
import statistics
import sys
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

import av
import numpy as np
from google import genai
from livekit import rtc

from . import VERSION, check, hearing, utterances
from .check import FRAME, NOISE, RATE, Line, Result
from .glossary import GLOSSARY, Glossary, contains, load_scenes
from .hearing import HearingCheck
from .models import engine_name
from .utterances import VoiceDetector

FIELD = Path(__file__).parent / "field.json"
SPEECH_LEVEL = 0.08  # 声の大きさをそろえる（最大を1とした実効値）。端末の自動調整の後を想定した仮の値
GAP = 4.0  # 発言の間（秒）
NAMES = {"machine": "機械の連続音", "impact": "打撃音", "grinder": "研削音", "voices": "周りの話し声"}
# 騒音の種類と、声が騒音より何dB大きいか。0なら同じ大きさ
QUIET = ("", 0)
PICKUP = [QUIET, *((kind, snr) for kind in NAMES for snr in (20, 10, 5, 0))]
TRANSLATE = [QUIET, ("machine", 10), ("machine", 0), ("impact", 0), ("voices", 5)]
WITH, WITHOUT = "あり", "なし"
GROUPS = 3  # pickupで、文を分ける数
STREAMS = 20  # pickupで、同時に流す数
OPENING = 0.2  # 出だしとみなす長さ（秒）


def load_field(path: Path = FIELD) -> dict:
    return json.loads(path.read_text("utf-8"))


def condition_name(condition: tuple[str, int]) -> str:
    kind, snr = condition
    return f"{NAMES.get(kind, kind)} {snr}dB" if kind else "静か"


# ---- 声と騒音 ----

def level(samples: np.ndarray) -> float:
    """音のある所だけの実効値（最大を1とする）。"""
    active = samples[samples != 0].astype(np.float64)
    return float(np.sqrt(np.mean(active ** 2))) / 32768 if active.size else 0.0


def read_audio(path: Path) -> np.ndarray:
    with av.open(str(path)) as f:
        resampler = av.AudioResampler(format="s16", layout="mono", rate=RATE)
        parts = [out.to_ndarray()[0] for frame in f.decode(audio=0)
                 for out in resampler.resample(frame)]
        parts += [out.to_ndarray()[0] for out in resampler.resample(None)]
    return np.concatenate(parts).astype(np.int16)


def _shaped(rng: np.random.Generator, n: int, gain: Callable[[np.ndarray], np.ndarray]) -> np.ndarray:
    """周波数ごとの強さを決めて、雑音を作る。"""
    spectrum = np.fft.rfft(rng.standard_normal(n))
    out = np.fft.irfft(spectrum * gain(np.fft.rfftfreq(n, 1 / RATE)), n)
    return out / np.sqrt(np.mean(out ** 2))


def make_noise(kind: str, n: int, voices: list[np.ndarray], seed: int = 0) -> np.ndarray:
    """nサンプルの騒音。大きさは後でそろえる。"""
    rng, t = np.random.default_rng(seed), np.arange(n) / RATE
    if kind == "machine":  # モーターのうなりと、低い音が中心の雑音
        hum = sum(np.sin(2 * np.pi * 50 * k * t + rng.uniform(0, 6)) / k for k in range(1, 9))
        return hum + _shaped(rng, n, lambda f: 1 / np.maximum(f, 60) ** 0.5)
    if kind == "impact":  # 0.3〜1.2秒おきの、響きが短い打撃
        out, at = np.zeros(n), 0
        while at < n:
            size = min(int(0.25 * RATE), n - at)
            ring = np.sin(2 * np.pi * rng.uniform(600, 2500) * t[:size]) + rng.standard_normal(size)
            out[at: at + size] += rng.uniform(0.5, 1) * ring * np.exp(-t[:size] / 0.04)
            at += int(rng.uniform(0.3, 1.2) * RATE)
        return out
    if kind == "grinder":  # 1〜4秒続いては休む、高い音
        tone = np.sin(2 * np.pi * 3100 * t + 3 * np.sin(2 * np.pi * 7 * t))
        sound = tone + _shaped(rng, n, lambda f: ((f > 1500) & (f < 8000)).astype(float))
        on, at = np.zeros(n), 0
        while at < n:
            size = int(rng.uniform(1, 4) * RATE)
            on[at: at + size] = 1
            at += size + int(rng.uniform(0.5, 3) * RATE)
        return sound * on
    if kind == "voices":  # 3人が、休みなく別の話をしている
        out = np.zeros(n)
        for speed in (0.88, 1.0, 1.12):
            said = np.concatenate([voices[i] for i in rng.permutation(len(voices))]).astype(float)
            said = np.interp(np.arange(0, len(said) - 1, speed), np.arange(len(said)), said)
            out += np.resize(np.roll(said, int(rng.integers(len(said)))), n)
        return out
    raise ValueError(f"騒音の種類が分かりません: {kind}")


def mixer(condition: tuple[str, int], voices: list[np.ndarray], recorded: dict[str, np.ndarray],
          seed: int = 0) -> Callable[[np.ndarray], np.ndarray]:
    """並べた声に、決めた大きさの騒音を重ねる処理を返す。"""
    kind, snr = condition

    def mix(samples: np.ndarray) -> np.ndarray:
        if not kind:
            return samples
        noise = (np.resize(recorded[kind], len(samples)).astype(float) if kind in recorded
                 else make_noise(kind, len(samples), voices, seed))
        noise *= level(samples) * 32768 / 10 ** (snr / 20) / np.sqrt(np.mean(noise ** 2))
        return samples + noise

    return mix


def say_locally(text: str) -> np.ndarray:
    """このPCの中だけで声を作る。日本語だけで、Geminiの声より機械的。"""
    try:
        import pyopenjtalk
    except ImportError:
        sys.exit("--local には pip install pyopenjtalk-plus が必要です")
    sound, rate = pyopenjtalk.tts(text)
    wanted = np.interp(np.arange(0, len(sound), rate / RATE), np.arange(len(sound)), sound)
    return check.trim(np.clip(wanted, -32768, 32767).astype(np.int16))


async def prepare_voices(lines: list[dict], data: Path | None, local: bool) -> dict[str, np.ndarray]:
    """録音があれば使い、なければ合成する。大きさをそろえて返す。"""
    voices, missing = {}, []
    for line in lines:
        path = data / "voices" / f"{line['id']}.wav" if data else None
        if path and path.exists():
            voices[line["ja"]] = check.trim(read_audio(path))
        else:
            missing.append(line)
    print(f"声: 録音 {len(voices)}文、合成 {len(missing)}文", flush=True)
    if missing and local:
        voices |= {x["ja"]: say_locally(x.get("say", x["ja"])) for x in missing}
    elif missing:
        voice = check.Voice(genai.Client(vertexai=True, project=os.environ["GOOGLE_CLOUD_PROJECT"],
                                         location="global"))
        made = await voice.say_all(x.get("say", x["ja"]) for x in missing)
        voices |= {x["ja"]: made[x.get("say", x["ja"])] for x in missing}
    if silent := [text for text, v in voices.items() if not v.size]:
        sys.exit(f"音が入っていない声があります: {'、'.join(silent)}")
    return {text: np.clip(v * (SPEECH_LEVEL / level(v)), -32768, 32767).astype(np.int16)
            for text, v in voices.items()}


# ---- pickup: 声の区切り ----

@dataclass
class Pickup:
    lines: list[Line] = field(default_factory=list)
    sent: list[tuple[float, float]] = field(default_factory=list)  # Geminiに送ることになる音の時刻
    utterances: int = 0
    lag: float = 0.0  # 音を流すのが、実際の速さから遅れた最大の秒数
    unheard: int = 0  # Geminiが何も返さなかったとき、「もう一度」と知らせる回数

    def reached(self, start: float, end: float) -> float:
        """この間の音が、どれだけ送られるか。"""
        return sum(max(0.0, min(e, end) - max(s, start)) for s, e in self.sent) / (end - start)

    @property
    def lost(self) -> list[Line]:
        return [x for x in self.lines if self.reached(x.start, x.end) < 0.5]

    @property
    def cut(self) -> list[Line]:
        return [x for x in self.lines if x not in self.lost
                and self.reached(x.start, min(x.end, x.start + OPENING)) < 0.5]

    @property
    def outside(self) -> float:
        """発言の前後1秒より外で送る、騒音だけの秒数。"""
        near = sum(self.reached(x.start - 1, x.end + 1) * (x.end - x.start + 2) for x in self.lines)
        return max(0.0, sum(e - s for s, e in self.sent) - near)


async def pick_up(samples: np.ndarray, lines: list[Line], began: float) -> Pickup:
    """アプリと同じ部品に、実際の速さで音を流す。beganは流し始める時刻。"""
    loop, result = asyncio.get_running_loop(), Pickup(lines)
    samples = samples + np.random.default_rng(0).integers(-NOISE, NOISE + 1, len(samples))
    samples = np.clip(samples, -32768, 32767).astype(np.int16)
    now = lambda: loop.time() - began
    speaking = waiting = False  # 声が続いている間と、声が止んで発言の終わりを待っている間

    def on_speech(frame: rtc.AudioFrame) -> None:
        nonlocal speaking
        at = now()
        if not speaking and not waiting:
            speaking = True
            hearing_check.on_voice(True, utterances.MIN_SPEECH)
        # 続けて届いた分は、前の分とつなげる。出だしには、声と分かる前の0.5秒も含む
        start = max(at - frame.duration, result.sent[-1][1] if result.sent else 0.0)
        if result.sent and start - result.sent[-1][1] < 0.1:
            result.sent[-1] = (result.sent[-1][0], at)
        else:
            result.sent.append((start, at))

    def on_end() -> None:
        nonlocal speaking, waiting
        result.utterances += 1
        speaking = waiting = False
        hearing_check.on_voice(False, utterances.PAUSE)

    def on_quiet() -> None:
        nonlocal speaking, waiting
        speaking, waiting = False, True
        hearing_check.on_voice(False, utterances.PAUSE)

    detector, hearing_check = VoiceDetector(on_speech, on_end, on_quiet), HearingCheck(now)
    hearing_check.on_voice(False, 0.0)
    try:
        for i in range(0, len(samples) - FRAME + 1, FRAME):
            await asyncio.sleep(i / RATE - now())
            result.lag = max(result.lag, now() - i / RATE)
            frame = rtc.AudioFrame(samples[i: i + FRAME].tobytes(), RATE, 1, FRAME)
            hearing_check.on_audio(frame.duration, hearing.loudness(frame))
            detector.push(frame)
            if i % RATE == 0:
                result.unheard += len(hearing_check.take_unheard())
    finally:
        await detector.aclose()
    return result


def pickup_table(results: dict[tuple[str, int], list[Pickup]]) -> str:
    out = ["| 音の条件 | 届かない発言 | 出だしの抜け | 発言の区切りの数 | 騒音だけを送る時間 "
           "| 「もう一度」の通知 |", "|---|---|---|---|---|---|"]
    for condition, runs in results.items():
        total = sum(len(r.lines) for r in runs)
        # 0.5秒より短い声は、物音とみなして知らせない
        expected = sum(x.end - x.start >= hearing.MIN_SPEECH for r in runs for x in r.lines)
        out.append(f"| {condition_name(condition)} | {sum(len(r.lost) for r in runs)}/{total} "
                   f"| {sum(len(r.cut) for r in runs)}/{total} "
                   f"| {sum(r.utterances for r in runs)}（正しくは{total}） "
                   f"| {sum(r.outside for r in runs):.0f}秒 "
                   f"| {sum(r.unheard for r in runs)}/{expected} |")
    out.append("")
    for condition, runs in results.items():
        for name, found in (("届かない", [x.text for r in runs for x in r.lost]),
                            ("出だしの抜け", [x.text for r in runs for x in r.cut])):
            if found:
                out.append(f"- {condition_name(condition)}、{name}: "
                           + "、".join(f"「{t}」{n}回" for t, n in Counter(found).items()))
    return "\n".join(out)


# ---- translate: 用語集の有無と騒音 ----

@dataclass
class Judged:
    line: dict
    heard: str
    said: str
    share: float  # 文字になった割合
    opening: bool
    terms: list[dict]  # この文の用語
    wrong: list[dict]  # 登録どおりに訳されなかった用語
    numbers: bool | None  # 数値が残ったか。数値のない文ではNone
    keep: bool | None  # 否定・条件・左右が残ったか

    @property
    def notes(self) -> str:
        return "、".join(text for text, bad in [
            ("聞き落とし", self.share < 0.5), ("出だしの抜け", self.share >= 0.5 and not self.opening),
            ("訳なし", not self.said),
            ("用語: " + " / ".join(t["ja"] for t in self.wrong), bool(self.wrong)),
            ("数値", self.numbers is False), ("否定・条件", self.keep is False)] if bad)


def judge(line: dict, terms: dict[str, dict], target: str, heard: str, said: str,
          share: float = 1.0, opening: bool = True) -> Judged:
    has = lambda key: (bool(re.search(line[key][target], said, re.I)) if key in line else None)
    own = [terms[t] for t in line["terms"]]
    return Judged(line, heard, said, share, opening, own,
                  [t for t in own if not contains(said, t[target])], has("numbers"), has("keep"))


def judge_all(lines: list[dict], terms: dict[str, dict], target: str, r: Result) -> list[Judged]:
    return [judge(line, terms, target, check._heard_for(r, i), check._said_for(r, i),
                  r.lines[i].heard, r.lines[i].opening) for i, line in enumerate(lines)]


Runs = dict[tuple[tuple[str, int], str], list[Result]]  # 音の条件と用語集の有無ごと


def translate_table(lines: list[dict], terms: dict[str, dict], target: str, runs: Runs) -> str:
    out = ["| 音の条件 | 用語集 | 聞き落とし | 出だしの抜け | 用語が登録どおり | 数値 "
           "| 否定・条件 | 訳が聞こえるまで | つながらなかった回 |", "|---|---|---|---|---|---|---|---|---|"]
    rate = lambda good: f"{sum(good)}/{len(good)}" if good else "−"
    for (condition, glossary), results in runs.items():
        done = [r for r in results if not r.failed]
        found = [j for r in done for j in judge_all(lines, terms, target, r)]
        times = [t for r in done for t in check.delays(r)]
        out.append(
            f"| {condition_name(condition)} | {glossary} | {rate([j.share < 0.5 for j in found])} "
            f"| {rate([j.share >= 0.5 and not j.opening for j in found])} "
            f"| {rate([t not in j.wrong for j in found for t in j.terms])} "
            f"| {rate([j.numbers for j in found if j.numbers is not None])} "
            f"| {rate([j.keep for j in found if j.keep is not None])} "
            f"| {f'{statistics.median(times):.1f}秒' if times else '−'} "
            f"| {len(results) - len(done)}/{len(results)} |")
    return "\n".join(out)


SHEET = ["音の条件", "用語集", "回", "文", "原文", "聞き取った文", "訳", "文字になった割合", "自動判定の指摘",
         "人の判定（○/△/×）", "事故につながるか（はい/いいえ）", "メモ"]


def write_sheet(path: Path, lines: list[dict], terms: dict[str, dict], target: str,
                runs: Runs) -> None:
    """人が判定を書き込む評価表。Excelで開ける形にする。"""
    with path.open("w", encoding="utf-8-sig", newline="") as f:
        sheet = csv.writer(f)
        sheet.writerow(SHEET)
        for (condition, glossary), results in runs.items():
            for n, r in enumerate(results, 1):
                if not r.failed:
                    sheet.writerows(
                        [condition_name(condition), glossary, n, j.line["id"], j.line["ja"], j.heard,
                         j.said, f"{j.share:.0%}", j.notes, "", "", ""]
                        for j in judge_all(lines, terms, target, r))


# ---- 実行 ----

async def run_pickup(lines, voices, recorded, conditions, rounds: int) -> str:
    """文を3組に分け、同時に流して早く終える。"""
    sounds = list(voices.values())
    groups = [[(GAP, x["ja"]) for x in lines[i::GROUPS]] for i in range(GROUPS)]
    jobs = [(c, g, n * GROUPS + i) for n in range(rounds) for c in conditions
            for i, g in enumerate(groups)]
    print(f"音を流しています（約{-(-len(jobs) // STREAMS)}分）…", flush=True)
    results = {c: [] for c in conditions}
    for at in range(0, len(jobs), STREAMS):
        ready = []  # 音作りは重いので、流し始める前に済ませる
        for condition, group, seed in jobs[at: at + STREAMS]:
            samples, placed = check.lay_out(group, voices)
            ready.append((condition, mixer(condition, sounds, recorded, seed)(samples), placed))
        began = asyncio.get_running_loop().time() + 3
        done = await asyncio.gather(*(pick_up(x, placed, began) for _, x, placed in ready))
        for (condition, *_), r in zip(ready, done):
            results[condition].append(r)
    lag = max(r.lag for runs in results.values() for r in runs)
    late = f"\n※ PCの処理が最大{lag:.1f}秒遅れたので、結果は正しくない可能性があります" if lag > 0.2 else ""
    return pickup_table(results) + late


async def run_translate(data: dict, lines, voices, recorded, conditions, rounds: int, target: str,
                        out: Path | None) -> str:
    setting = next(s["setting"] for s in load_scenes(GLOSSARY) if s["id"] == data["scene"])
    terms = {t["id"]: t for t in data["terms"]}
    # 場面の説明はどちらにも渡し、用語の有無だけを変える
    glossaries = {WITHOUT: Glossary([], setting), WITH: Glossary(data["terms"], setting)}
    spaced, sounds = [(GAP, x["ja"]) for x in lines], list(voices.values())
    jobs = [(c, g, n) for n in range(rounds) for c in conditions for g in glossaries]
    print(f"翻訳しています（{len(jobs)}回、約{-(-len(jobs) // check.AT_ONCE) * 3}分）…", flush=True)
    # 音作りは重いので先に済ませる。用語集の有無で、同じ騒音を使う
    plain, _ = check.lay_out(spaced, voices)
    mixed = {(c, n): mixer(c, sounds, recorded, n)(plain) for c, _, n in jobs}
    results = await check.in_turn([
        check.measure("ja", target, spaced, voices, glossaries[g],
                      mix=lambda _, ready=mixed[c, n]: ready) for c, g, n in jobs])
    runs: Runs = {(c, g): [] for c in conditions for g in glossaries}
    for (c, g, _), r in zip(jobs, results):
        runs[c, g].append(r)
    if out:
        out.mkdir(parents=True, exist_ok=True)
        write_sheet(out / f"review-{target}.csv", lines, terms, target, runs)
    errors = {r.error[:200] for r in results if r.error}
    return "\n".join([translate_table(lines, terms, target, runs),
                      *(f"エラー: {e}" for e in errors), str(check.CONNECTIONS)])


def parse_condition(text: str) -> tuple[str, int]:
    kind, _, snr = text.partition(":")
    if kind == "quiet":
        return QUIET
    try:
        return kind, int(snr)
    except ValueError:
        raise argparse.ArgumentTypeError(f"「{text}」は、machine:10 のように書いてください") from None


async def main() -> None:
    p = argparse.ArgumentParser(prog="python -m agent.field", description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("what", choices=["pickup", "translate"])
    p.add_argument("--data", type=Path, help="録音した声と騒音のフォルダ")
    p.add_argument("--out", type=Path, help="結果の表と評価表を書き出すフォルダ")
    p.add_argument("--to", default="en", choices=["en", "zh"], help="訳す先の言語")
    p.add_argument("--rounds", type=int, default=2)
    p.add_argument("--local", action="store_true", help="声をこのPCの中で合成する")
    p.add_argument("--conditions", type=parse_condition, nargs="+",
                   help="音の条件（例: quiet machine:10 録音した騒音の名前:5）")
    a = p.parse_args()
    print(f"翻訳エージェントの版: {VERSION}")
    data = load_field()
    lines = data["lines"]
    recorded = ({f.stem: read_audio(f) for f in sorted((a.data / "noise").glob("*.wav"))}
                if a.data else {})
    conditions = a.conditions or [*(PICKUP if a.what == "pickup" else TRANSLATE),
                                  *((name, snr) for name in recorded for snr in (10, 0))]
    if unknown := {kind for kind, _ in conditions} - {"", *NAMES, *recorded}:
        sys.exit(f"騒音が見つかりません: {'、'.join(sorted(unknown))}")
    if a.what == "translate" and engine_name() == "fake":
        print("※ テスト用の翻訳です。決まった文を返すだけなので、数字に意味はありません")
    voices = await prepare_voices(lines, a.data, a.local)
    if a.what == "pickup":
        text = await run_pickup(lines, voices, recorded, conditions, a.rounds)
    else:
        text = await run_translate(data, lines, voices, recorded, conditions, a.rounds, a.to, a.out)
    text = check._hide(text)
    print(f"\n{text}")
    if a.out:
        a.out.mkdir(parents=True, exist_ok=True)
        (a.out / f"{a.what}.md").write_text(text + "\n", "utf-8")


if __name__ == "__main__":
    logging.disable()  # 失敗の理由は、結果に出す
    try:
        asyncio.run(main())
    except Exception as e:
        sys.exit(check._hide(f"測れませんでした: {type(e).__name__}: {e}"[:600]))
