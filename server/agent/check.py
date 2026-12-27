"""本物のGeminiの訳を測る。使い方は docs/trial.md の「聞き落としを測る」と「場面の効果を測る」。

合成した声を、アプリと同じ翻訳処理に流す。実際の人の声は使わない。
"""

import asyncio
import logging
import os
import re
import statistics
import sys
import unicodedata
from collections.abc import Iterable
from dataclasses import dataclass, field

import numpy as np
from google import genai
from google.genai import errors, types
from livekit import rtc
from livekit.agents.beta.translation import OutputSpeechStopped

from . import hearing
from .captions import Caption, CaptionBuilder, tidy
from .glossary import GLOSSARY, Glossary, load_scenes
from .hearing import HearingCheck
from .models import create_model, engine_name

# 話す文と、その前に置く間（秒）。間の長さ、短い返事、似た出だし、数値、否定を混ぜている
LINES = {
    "ja": [(2, "これから点検を始めます。"), (1, "バルブを開けてください。"),
           (1.5, "バルブを閉めてください。"), (2, "バルブを見せてください。"), (4, "はい。"),
           (4, "了解です。"), (4, "右側です。"), (5, "圧力は0.35メガパスカルです。"),
           (5, "まだ電源を入れないでください。"), (10, "ボルトを3番から順に締めてください。"),
           (1, "終わったら教えてください。")],
    "en": [(2, "Let's start the inspection."), (1, "Please open the valve."),
           (1.5, "Please close the valve."), (2, "Please show me the valve."), (4, "Yes."),
           (4, "Got it."), (4, "On the right."), (5, "The pressure is 0.35 megapascals."),
           (5, "Do not turn on the power yet."), (10, "Tighten the bolts starting from number 3."),
           (1, "Tell me when you are done.")],
    "zh": [(2, "现在开始检查。"), (1, "请打开阀门。"), (1.5, "请关闭阀门。"), (2, "请给我看一下阀门。"),
           (4, "好的。"), (4, "明白了。"), (4, "在右边。"), (5, "压力是0.35兆帕。"),
           (5, "先不要接通电源。"), (10, "请从3号开始依次拧紧螺栓。"), (1, "完成后请告诉我。")],
}
# 場面が分からないと訳しにくい言葉と、訳に入っているはずの言葉
JARGON = {
    "construction": [("足場を組み終わりました。", "scaffold"), ("墨出しをしてから穴を開けてください。", "mark|layout"),
                     ("ネコを持ってきてください。", "barrow"), ("養生シートを外してください。", "protect|cover"),
                     ("型枠をばらしてください。", "formwork|forms|shuttering")],
    "manufacturing": [("バリを取ってください。", "burr"), ("ワークを外してください。", "work ?piece|part"),
                      ("治具を交換してください。", "jig|fixture"),
                      ("段取り替えをお願いします。", "change ?-?over|set ?-?up"),
                      ("チョコ停が続いています。", "stoppage|stops")],
    "service": [("お冷を二つお願いします。", "water"), ("三番テーブルをバッシングしてください。", "clear|bus "),
                ("お通しを出してください。", "appetizer|starter"), ("レジを締めてください。", "clos|cash up|balance"),
                ("中抜けの時間です。", "break|split")],
}
# 訳から落ちやすい条件
CONDITIONS = [("Do not turn on the power yet.", "まだ"),
              ("Don't open the valve until I tell you.", "まで"),
              ("Only tighten the top two bolts.", "だけ|のみ")]
DIRECTIONS = [("ja", "en"), ("en", "ja"), ("zh", "ja")]
ROUNDS = 2
# 合成に使うモデル。プロジェクトで使えないものは飛ばす
VOICE_MODELS = ("gemini-3.8-flash-tts", "gemini-3.1-flash-tts-preview", "gemini-2.5-flash-tts")
RATE = 24000
FRAME = RATE // 50  # 20ミリ秒
AUDIBLE = 500  # 16bit音声で「音がある」とみなす振幅
NOISE = 15  # 完全な無音はマイクでは起きないので、ごく小さな雑音を入れる
ROOM_NOISE = 300  # 騒がしい部屋の雑音
TAIL = 10  # 最後に話してから、訳を待つ秒数
LATE = 8  # 話し終えてからこの秒数までに届いた文字を、その発言のものとみなす


@dataclass
class Line:
    text: str
    start: float
    end: float
    heard: float = 0.0  # 文字になった割合
    opening: bool = False  # 出だしが文字になったか


@dataclass
class Result:
    lines: list[Line] = field(default_factory=list)
    heard: list[tuple[float, str]] = field(default_factory=list)  # 届いた時刻と文字
    audio: list[tuple[float, float]] = field(default_factory=list)  # 訳の音声が聞こえ始めた時刻と長さ
    captions: dict[str, Caption] = field(default_factory=dict)
    translated: list[tuple[float, str]] = field(default_factory=list)  # 訳文が届いた時刻と文字
    hiss: list[float] = field(default_factory=list)  # 訳の合間に届いた音の大きさ
    breaks: int = 0  # 音声の続きが間に合わず、途切れた回数
    unheard: int = 0
    error: str = ""

    @property
    def failed(self) -> bool:
        """一度もやり取りできなかったか。聞き落としとは区別する。"""
        return bool(self.error) and not self.heard and not self.audio


# ---- 採点 ----

def _letters(text: str) -> str:
    return "".join(c for c in unicodedata.normalize("NFKC", text).lower() if c.isalnum())


def score(lines: list[Line], heard: list[tuple[float, str]]) -> None:
    """話した文と届いた文字を並べて対応させ、どの文がどれだけ文字になったかを求める。"""
    said = [(i, c) for i, line in enumerate(lines) for c in _letters(line.text)]
    got = [(at, c) for at, text in heard for c in _letters(text)]

    def same(a: int, b: int) -> bool:
        line, (at, c) = lines[said[a][0]], got[b]
        return said[a][1] == c and line.start <= at <= line.end + LATE

    best = np.zeros((len(said) + 1, len(got) + 1), dtype=int)
    for a in range(len(said) - 1, -1, -1):
        for b in range(len(got) - 1, -1, -1):
            best[a, b] = max(best[a + 1, b], best[a, b + 1], best[a + 1, b + 1] + same(a, b))
    matched, a, b = set(), 0, 0
    while a < len(said) and b < len(got):
        if same(a, b) and best[a, b] == best[a + 1, b + 1] + 1:
            matched.add(a)
            a, b = a + 1, b + 1
        elif best[a, b] == best[a + 1, b]:
            a += 1
        else:
            b += 1
    for i, line in enumerate(lines):
        own = [a for a in range(len(said)) if said[a][0] == i]
        line.heard = sum(a in matched for a in own) / len(own)
        line.opening = any(a in matched for a in own[:3])


def delays(result: Result) -> list[float]:
    """話し終えてから、訳が聞こえ始めるまで。前の訳と重ならない、間を置いた発言だけで測る。"""
    found = []
    for before, line, after in zip(result.lines, result.lines[1:], result.lines[2:]):
        if line.start - before.end >= 4 and line.heard >= 0.5:
            # 次の発言が終わった後の音は、次の発言の訳とみなす
            found += [at - line.end for at, _ in result.audio if line.start < at < after.end][:1]
    return found


# ---- 音声の合成 ----

def trim(samples: np.ndarray) -> np.ndarray:
    loud = np.flatnonzero(np.abs(samples.astype(np.int32)) > AUDIBLE)
    return samples[loud[0]: loud[-1] + 1] if loud.size else samples[:0]


class Voice:
    def __init__(self, client: genai.Client) -> None:
        self._client, self._models = client, list(VOICE_MODELS)
        self._limit = asyncio.Semaphore(4)

    async def say(self, text: str) -> np.ndarray:
        async with self._limit:
            for attempt in range(6):
                model = self._models[0]
                try:
                    samples = trim(await self._request(model, text))
                except errors.APIError as e:
                    if e.code == 404 and len(self._models) > 1:
                        if self._models[0] == model:  # ほかの文が先に切り替えていることがある
                            self._models.pop(0)
                        continue
                    if e.code not in (429, 500, 503):
                        raise
                    await asyncio.sleep(2 ** attempt)
                    continue
                if 0.15 <= len(samples) / RATE <= 10:  # まれに、無音や長すぎる音声が返る
                    return samples
        raise RuntimeError(f"声を合成できませんでした: {text}")

    async def say_all(self, texts: Iterable[str]) -> dict[str, np.ndarray]:
        texts = list(dict.fromkeys(texts))
        return dict(zip(texts, await asyncio.gather(*map(self.say, texts))))

    async def _request(self, model: str, text: str) -> np.ndarray:
        response = await self._client.aio.models.generate_content(
            model=model, contents=text, config=types.GenerateContentConfig(
                response_modalities=["AUDIO"],
                speech_config=types.SpeechConfig(voice_config=types.VoiceConfig(
                    prebuilt_voice_config=types.PrebuiltVoiceConfig(voice_name="Kore")))))
        content = response.candidates[0].content if response.candidates else None
        data = b"".join(p.inline_data.data for p in (content.parts or [] if content else [])
                        if p.inline_data and p.inline_data.data)
        if data[:4] == b"RIFF":
            data = data[data.index(b"data") + 8:]
        return np.frombuffer(data[: len(data) // 2 * 2], dtype="<i2")


# ---- 測定 ----

async def measure(source: str, target: str, lines: list[tuple[float, str]],
                  voices: dict[str, np.ndarray], glossary: Glossary, noise: int = NOISE) -> Result:
    loop, result = asyncio.get_running_loop(), Result()
    parts, at = [], 0.0
    for gap, text in lines:
        parts += [np.zeros(int(gap * RATE), np.int16), voices[text]]
        start = at + gap
        at = start + len(voices[text]) / RATE
        result.lines.append(Line(text, start, at))
    samples = np.concatenate([*parts, np.zeros(TAIL * RATE, np.int16)])
    samples = np.clip(samples + np.random.default_rng(0).integers(-noise, noise + 1, len(samples)),
                      -32768, 32767).astype(np.int16)

    model = create_model(source, target, glossary)
    session = model.session()
    began = loop.time()
    now = lambda: loop.time() - began
    check = HearingCheck(now)
    model.on_audio = lambda frame: check.on_audio(frame.duration, hearing.loudness(frame))
    builder = CaptionBuilder(key="check", speaker="", source_language=source, language=target,
                             glossary=glossary, now=now,
                             send=lambda c: result.captions.__setitem__(c.id, c))
    previous = ""

    def on_heard(event) -> None:
        nonlocal previous
        check.on_transcript()
        builder.on_source(event.text, event.is_final, event.language)
        if event.text.startswith(previous):
            result.heard.append((now(), tidy(event.text[len(previous):], source)))
        previous = "" if event.is_final else event.text

    translation = ""

    def on_translated(event) -> None:
        nonlocal translation
        translation += event.text
        result.translated.append((now(), event.text))
        builder.on_translation(translation, event.is_final)
        if event.is_final:
            translation = ""

    def on_error(event) -> None:
        result.error = f"{type(event.error).__name__}: {event.error}"

    session.on("input_transcript", on_heard)
    session.on("output_transcript", on_translated)
    session.on("error", on_error)

    async def listen() -> None:
        """届いた訳を順に再生したとみなし、聞こえ始めた時刻を記録する。"""
        ends, speaking, was_loud = 0.0, False, False
        async for event in session.audio_stream:
            if isinstance(event, OutputSpeechStopped):
                continue
            start = max(now(), ends)
            seconds = event.frame.duration
            loud = np.abs(np.frombuffer(event.frame.data, np.int16).astype(np.int32)).max() > AUDIBLE
            result.breaks += loud and was_loud and 0.02 < start - ends < 0.5
            was_loud = loud
            if not loud:
                result.hiss.append(hearing.loudness(event.frame))
            if loud and (not speaking or start - sum(result.audio[-1]) > 0.5):
                result.audio.append((start, 0.0))
                speaking = True
            ends = start + seconds
            if loud:
                result.audio[-1] = (result.audio[-1][0], ends - result.audio[-1][0])

    listener = asyncio.create_task(listen())
    try:
        for i in range(0, len(samples) - FRAME + 1, FRAME):
            await asyncio.sleep(i / RATE - now())
            if listener.done():  # 接続が切れた
                break
            frame = rtc.AudioFrame(samples[i: i + FRAME].tobytes(), RATE, 1, FRAME)
            session.push_audio(frame)
            if i % RATE == 0:
                builder.check_missed()
                result.unheard += bool(check.take_unheard())
    finally:
        await session.aclose()
        await asyncio.gather(listener, return_exceptions=True)
    score(result.lines, result.heard)
    return result


# ---- 表示 ----

def report(source: str, target: str, results: list[Result]) -> str:
    out = [f"\n===== {source} → {target} ====="]
    for n, r in enumerate(results, 1):
        if r.failed:
            out.append(f"\n[{n}回目] つながりませんでした: {r.error[:300]}")
            continue
        lost = [x for x in r.lines if x.heard < 0.5]
        cut = [x for x in r.lines if x.heard >= 0.5 and not x.opening]
        missed = sum(c.missed for c in r.captions.values())
        times = delays(r)
        out.append(f"\n[{n}回目] 聞き落とし {len(lost)}/{len(r.lines)}、出だしの抜け {len(cut)}、"
                   f"訳なし {missed}、アプリの「もう一度」の通知 {r.unheard}、"
                   + (f"訳が聞こえるまで {statistics.median(times):.1f}秒（最長{max(times):.1f}秒）"
                      if times else "訳の音声なし"))
        out.append(f"  {_sound(r)}")
        if r.error:
            out.append(f"  エラー: {r.error[:300]}")
        gap_from = 0.0
        for x in r.lines:
            mark = "×" if x in lost else "△" if x in cut else "○"
            out.append(f"  {mark} {x.heard:4.0%} 間{x.start - gap_from:4.1f}秒  {x.text}")
            gap_from = x.end
        out.append("  -- 字幕 --")
        out += [f"  {c.source or '（原文なし）'} → {c.translation or '（訳なし）'}"
                for c in r.captions.values()]
    return "\n".join(out)


def _sound(r: Result) -> str:
    noisy = [h for h in r.hiss if h > hearing.SILENCE]
    level = f"{20 * np.log10(statistics.median(noisy)):.0f}dB" if noisy else "なし"
    return f"音の途切れ {r.breaks}回、訳の合間の雑音 {level}"


def _said_for(r: Result, i: int) -> str:
    """i番目の発言の訳。発言の間を長く空けてあるので、届いた時刻で分けられる。"""
    until = r.lines[i + 1].start if i + 1 < len(r.lines) else float("inf")
    text = "".join(t for at, t in r.translated if r.lines[i].start < at <= until)
    return " ".join(text.split())


def compare(expected: list[tuple[str, str]], results: dict[str, Result]) -> str:
    """同じ発言の訳を、条件ごとに並べる。"""
    out, right = [], dict.fromkeys(results, 0)
    for i, (text, pattern) in enumerate(expected):
        out.append(f"  {text}")
        for name, r in results.items():
            said = "" if r.failed else _said_for(r, i)
            found = bool(re.search(pattern, said, re.IGNORECASE))
            right[name] += found
            out.append(f"    {'○' if found else '×'} {name}: {said or '（訳なし）'}")
    errors = [f"  エラー（{name}）: {r.error[:300]}" for name, r in results.items() if r.error]
    return "\n".join([*out, "  正しい言葉が入った数: " + "、".join(
        f"{name} {n}/{len(expected)}" for name, n in right.items()), *errors])


def _hide(text: str) -> str:
    project = os.environ.get("GOOGLE_CLOUD_PROJECT")
    return text.replace(project, "（プロジェクト）") if project else text


async def check_scenes(voice: Voice) -> None:
    """場面と用語で訳がどう変わるか、条件の言葉が残るか、復唱が止まっているかを調べる。"""
    voices = await voice.say_all([*(t for lines in JARGON.values() for t, _ in lines),
                                  *(t for t, _ in CONDITIONS), *(t for _, t in LINES["ja"])])
    scenes = {s["id"]: s for s in load_scenes(GLOSSARY)}
    plain = Glossary.load(GLOSSARY)
    settings = {"指定なし": lambda scene: plain,
                "場面だけ": lambda scene: plain.with_setting(scenes[scene]["setting"]),
                "場面と用語": lambda scene: Glossary.load(GLOSSARY, scene)}
    spaced = lambda expected: [(2 if i == 0 else 6, t) for i, (t, _) in enumerate(expected)]
    print("翻訳しています（約1分）…", flush=True)
    *jargon, conditions, echo = await asyncio.gather(
        *(measure("ja", "en", spaced(lines), voices, choose(scene))
          for scene, lines in JARGON.items() for choose in settings.values()),
        measure("en", "ja", spaced(CONDITIONS), voices, plain),
        # 日本語へ訳す側に日本語を流す。相手のマイクが、こちらの声を拾ったときと同じ
        measure("en", "ja", LINES["ja"], voices, plain, noise=ROOM_NOISE))
    found = iter(jargon)
    out = []
    for scene, lines in JARGON.items():
        out += [f"\n===== {scenes[scene]['names']['ja']}（ja → en） =====",
                compare(lines, {name: next(found) for name in settings})]
    out += ["\n===== 条件の言葉（en → ja） =====", compare(CONDITIONS, {"訳": conditions}),
            "\n===== 復唱しないか =====",
            f"  つながりませんでした: {echo.error[:300]}" if echo.failed and echo.error else
            f"  返ってきた声 {sum(s for _, s in echo.audio):.1f}秒（0秒が正しい）、"
            f"文字になった発言 {sum(x.heard >= 0.5 for x in echo.lines)}/{len(echo.lines)}、{_sound(echo)}"]
    print(_hide("\n".join(out)))


async def main() -> None:
    if engine_name() != "gemini":
        sys.exit(".env の TRANSLATION_ENGINE を gemini にしてください")
    glossary = Glossary.load(GLOSSARY)
    voice = Voice(genai.Client(vertexai=True, project=os.environ["GOOGLE_CLOUD_PROJECT"],
                               location="global"))
    print("声を合成しています…", flush=True)
    if sys.argv[1:] == ["scene"]:
        return await check_scenes(voice)
    voices = await voice.say_all(text for source, _ in DIRECTIONS for _, text in LINES[source])
    results: list[list[Result]] = [[] for _ in DIRECTIONS]
    for n in range(ROUNDS):
        print(f"翻訳しています（{n + 1}/{ROUNDS}回目、約1分半）…", flush=True)
        for done, r in zip(results, await asyncio.gather(
                *(measure(s, t, LINES[s], voices, glossary) for s, t in DIRECTIONS))):
            done.append(r)
        if all(r.failed for done in results for r in done):
            break
    for (source, target), done in zip(DIRECTIONS, results):
        print(_hide(report(source, target, done)))
    print("\n○ 聞き取れた  △ 出だしが抜けた  × 半分以上が抜けた")


if __name__ == "__main__":
    logging.disable()  # 失敗の理由は、結果に出す
    try:
        asyncio.run(main())
    except Exception as e:  # 認証の不足など。長い経過は出さず、理由だけを見せる
        sys.exit(_hide(f"測れませんでした: {type(e).__name__}: {e}"[:600]))
