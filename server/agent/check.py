"""本物のGeminiの訳を測る。使い方は docs/measure-translation.md。

合成した声を、アプリと同じ翻訳処理に流す。実際の人の声は使わない。
"""

import asyncio
import io
import json
import logging
import math
import os
import re
import statistics
import sys
import unicodedata
import wave
from collections import defaultdict
from collections.abc import Awaitable, Callable, Iterable
from dataclasses import dataclass, field
from typing import TypeVar

import numpy as np
from google import genai
from google.genai import errors, types
from livekit import rtc
from livekit.agents.beta.translation import (
    OutputSpeechStopped,
    TranslationModel,
    TranslationModelError,
    TranslationModelSession,
)

from . import VERSION, hearing, languages
from .captions import Caption, CaptionBuilder, UtteranceCaptions, tidy
from .glossary import GLOSSARY, Glossary, load_scenes
from .hearing import HearingCheck
from .models import create_model, engine_name, model_name

T = TypeVar("T")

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
# 場面が分からないと訳しにくい発言と、訳に入っているはずの言葉（正規表現。すべてに合えば正しい）
JARGON = {
    "construction": [
        ("足場を組み終わりました。", ("scaffold", "assembl|complet|finish|done|built|up")),
        ("墨出しをしてから穴を開けてください。", ("mark|layout", "drill|hole")),
        ("ネコを持ってきてください。", ("barrow", r"\b(bring|get|fetch)\b")),
        ("養生シートを外してください。", ("protect|cover", r"remov|\btake\b|\boff\b")),
        ("型枠をばらしてください。", ("formwork|forms|shuttering", r"dismantl|disassembl|strip|remov|\btake\b"))],
    "manufacturing": [
        ("バリを取ってください。", ("burr", r"remov|\btake\b|deburr")),
        ("ワークを外してください。", ("work ?piece|part", r"remov|\btake\b|unload")),
        ("治具を交換してください。", ("jig|fixture", "replac|chang|swap")),
        ("段取り替えをお願いします。", ("change ?-?over|set ?-?up",)),
        ("チョコ停が続いています。", ("stoppage|stops", "continu|keep|occur|ongoing|still"))],
    "service": [
        ("お冷を二つお願いします。", ("water", r"\b(two|2)\b")),
        ("三番テーブルをバッシングしてください。", (r"clear|\bbus\b", "three|3")),
        ("お通しを出してください。", ("appetizer|starter", "bring|serve|put out")),
        ("レジを締めてください。", ("clos|cash up|balance|settle", "register|till|cash")),
        ("中抜けの時間です。", ("break|split",))],
}
# 訳から落ちやすい条件
CONDITIONS = [("Do not turn on the power yet.", ("まだ", "ない")),
              ("Don't open the valve until I tell you.", ("まで", "ない")),
              ("Only tighten the top two bolts.", ("だけ|のみ", "締"))]
# 似た文が続くと、前の発言の訳になることがある
SIMILAR = {
    ("en", "ja"): [
        ("Please call me Ken.", ("ケン|健|賢",)), ("Please call me Sato.", ("サトウ?|佐藤",)),
        ("Please call me Mori.", ("モリ|森",)), ("I'll be late for the meeting.", ("会議|ミーティング", "遅")),
        ("I'll be late for lunch.", ("昼|ランチ", "遅")), ("Open the left valve.", ("左", "開")),
        ("Open the right valve.", ("右", "開")), ("Close the right valve.", ("右", "閉")),
        ("Would next Tuesday work for you?", ("火曜",))],
    ("ja", "en"): [
        ("ケンと呼んでください。", ("Ken",)), ("佐藤と呼んでください。", ("Sato",)),
        ("森と呼んでください。", ("Mori",)), ("会議に遅れます。", ("late", "meeting")),
        ("昼食に遅れます。", ("late", "lunch")), ("左のバルブを開けてください。", ("left", "open")),
        ("右のバルブを開けてください。", ("right", "open")), ("右のバルブを閉めてください。", ("right", "clos|shut")),
        ("来週の火曜日はいかがですか。", ("Tuesday",))],
}
# ほかの言語へ訳し、その声をもう一度日本語へ訳す。数値、否定、「だけ」、順番を混ぜている
ROUND_TRIP = ["これから点検を始めます。", "圧力は0.35メガパスカルです。", "まだ電源を入れないでください。",
              "右側のバルブだけ閉めてください。", "ボルトを3番から順に締めてください。"]
FIRST_LANGUAGES = ("vi", "th", "id", "fil", "my", "km")  # 言語を指定しないときに調べる
SPARE_NAMES = {True: "接続を待たせておく", False: "話し始めてからつなぐ"}
OPENINGS = 10  # つなぐ時間を測る回数
SPLIT_NAMES = {"live": "話しながら訳す", "whole": "話し終えてから訳す"}
DIRECTIONS = [("ja", "en"), ("en", "ja"), ("zh", "ja")]
ROUNDS = 2
AT_ONCE = 4  # 同時に流す数。接続の数には、プロジェクトごとの上限がある
# 合成に使うモデル。プロジェクトで使えないものは飛ばす
VOICE_MODELS = ("gemini-3.8-flash-tts", "gemini-3.1-flash-tts-preview", "gemini-2.5-flash-tts")
LISTEN_MODELS = ("gemini-3.8-flash", "gemini-3.7-flash", "gemini-3.6-flash")  # 訳の声を文字にする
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
    sound: list[tuple[float, np.ndarray]] = field(default_factory=list)  # 訳の声が聞こえた時刻と音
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
        self._listen_models = list(LISTEN_MODELS)
        self._limit = asyncio.Semaphore(4)

    async def _ask(self, models: list[str], request: Callable[[str], Awaitable[T]]) -> T | None:
        """使えないモデルは飛ばし、混んでいれば待って、やり直す。"""
        async with self._limit:
            for attempt in range(6):
                model = models[0]
                try:
                    if (answer := await request(model)) is not None:
                        return answer
                except errors.APIError as e:
                    if e.code == 404 and len(models) > 1:
                        if models[0] == model:  # ほかの文が先に切り替えていることがある
                            models.pop(0)
                        continue
                    if e.code not in (429, 500, 503):
                        raise
                    await asyncio.sleep(2 ** attempt)
        return None

    async def say(self, text: str) -> np.ndarray:
        async def request(model: str) -> np.ndarray | None:
            samples = trim(await self._request(model, text))
            # まれに、無音や長すぎる音声が返る
            return samples if 0.15 <= len(samples) / RATE <= 10 else None

        if (samples := await self._ask(self._models, request)) is None:
            raise RuntimeError(f"声を合成できませんでした: {text}")
        return samples

    async def listen(self, samples: np.ndarray, language: str) -> str:
        """訳の声を文字にする。Geminiが送る訳文と、実際の声が違うことがあるため。"""
        if not samples.size:
            return "（声なし）"
        data = io.BytesIO()
        with wave.open(data, "wb") as f:
            f.setnchannels(1)
            f.setsampwidth(2)
            f.setframerate(RATE)
            f.writeframes(samples.tobytes())

        async def request(model: str) -> str | None:
            response = await self._client.aio.models.generate_content(model=model, contents=[
                types.Part.from_bytes(data=data.getvalue(), mime_type="audio/wav"),
                f"Transcribe this {language} speech word for word. Output only the transcript."])
            return " ".join((response.text or "").split()) or None

        return await self._ask(self._listen_models, request) or "（文字にできませんでした）"

    async def same_meaning(self, pairs: list[tuple[str, str]]) -> list[bool | None]:
        """2つの文の意味が同じか。答えが得られなければNone。"""
        async def request(model: str) -> list[bool] | None:
            response = await self._client.aio.models.generate_content(
                model=model, contents=json.dumps(pairs, ensure_ascii=False),
                config=types.GenerateContentConfig(
                    response_mime_type="application/json", response_schema=list[bool],
                    system_instruction="Each item is a pair: an instruction or report said at a "
                    "work site, and its translation. For each pair, answer true only if a worker "
                    "would do exactly the same thing. Numbers, units, left/right, order, negation, "
                    'and words such as "yet" and "only" must be kept. Ignore politeness.'))
            answers = json.loads(response.text or "null")
            return answers if answers and len(answers) == len(pairs) else None

        return (await self._ask(self._listen_models, request) if pairs else None) or [None] * len(pairs)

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

class Connections:
    """Geminiに同時に開いた接続の数と、断られた回数を数える。"""

    def __init__(self) -> None:
        self._open: set[int] = set()
        self.peak = self.refused = 0

    def watch(self, model: TranslationModel) -> None:
        make = model.session

        def session() -> TranslationModelSession:
            opened = make()
            self._open.add(id(opened))
            self.peak = max(self.peak, len(self._open))
            opened.on("error", self._on_error)
            close = opened.aclose

            async def aclose() -> None:
                await close()
                self._open.discard(id(opened))

            opened.aclose = aclose
            return opened

        model.session = session

    def _on_error(self, event: TranslationModelError) -> None:
        self.refused += "RESOURCE_EXHAUSTED" in str(event.error)

    def __str__(self) -> str:
        refused = (f"、混雑で断られた回数 {self.refused}（訳なしには、そのせいで測れなかったものがある）"
                   if self.refused else "、断られた回数 0")
        return f"\nGeminiに同時に開いた接続 最大{self.peak}{refused}"


CONNECTIONS = Connections()


async def in_turn(jobs: Iterable[Awaitable[T]]) -> list[T]:
    """AT_ONCE個ずつ進める。"""
    limit = asyncio.Semaphore(AT_ONCE)

    async def run(job: Awaitable[T]) -> T:
        async with limit:
            return await job

    return await asyncio.gather(*map(run, jobs))


def lay_out(lines: list[tuple[float, str]],
            voices: dict[str, np.ndarray]) -> tuple[np.ndarray, list[Line]]:
    """間を空けて声を並べ、それぞれの発言の時刻も返す。声のない所は、完全な無音にする。"""
    parts, placed, at = [], [], 0.0
    for gap, text in lines:
        parts += [np.zeros(int(gap * RATE), np.int16), voices[text]]
        start = at + gap
        at = start + len(voices[text]) / RATE
        placed.append(Line(text, start, at))
    return np.concatenate([*parts, np.zeros(TAIL * RATE, np.int16)]), placed


async def measure(source: str, target: str, lines: list[tuple[float, str]],
                  voices: dict[str, np.ndarray], glossary: Glossary, noise: int = NOISE,
                  split: str | None = None, spare: bool = True,
                  mix: Callable[[np.ndarray], np.ndarray] | None = None) -> Result:
    """spareは、次の発言のための接続を待たせておくか。mixは、並べた声に現場の騒音を重ねる処理（field.py）。"""
    loop, result = asyncio.get_running_loop(), Result()
    samples, result.lines = lay_out(lines, voices)
    if mix:
        samples = mix(samples)
    samples = np.clip(samples + np.random.default_rng(0).integers(-noise, noise + 1, len(samples)),
                      -32768, 32767).astype(np.int16)

    model = create_model(source, target, glossary, split)
    model.roomy = lambda: spare
    CONNECTIONS.watch(model.inner)
    began = loop.time()
    now = lambda: loop.time() - began
    check = HearingCheck(now)
    model.on_audio = lambda frame: check.on_audio(frame.duration, hearing.loudness(frame))
    model.on_speaking = check.on_voice
    texts = UtteranceCaptions(lambda number: CaptionBuilder(
        key=f"check-{number}", speaker="", source_language=source, language=target,
        glossary=glossary, now=now, send=lambda c: result.captions.__setitem__(c.id, c)))
    heard, translated = defaultdict(str), defaultdict(str)  # 発言ごとの、いまの区切りの文字

    def on_heard(number: int, text: str, final: bool, language: str | None) -> None:
        check.on_transcript()
        texts[number].on_source(text, final, language)
        if text.startswith(heard[number]):
            result.heard.append((now(), tidy(text[len(heard[number]):], source)))
        heard[number] = "" if final else text

    def on_translated(number: int, text: str, final: bool) -> None:
        texts[number].on_translation(text, final)
        added = text[len(translated[number]):]
        result.translated.append((now(), added if translated[number] else f" {added}"))
        translated[number] = "" if final else text

    def on_error(event) -> None:
        result.error = f"{type(event.error).__name__}: {event.error}"

    model.on_source, model.on_translation = on_heard, on_translated
    session = model.session()
    session.on("error", on_error)

    async def listen() -> None:
        """届いた訳を順に再生したとみなし、聞こえ始めた時刻を記録する。"""
        ends, speaking, was_loud = 0.0, False, False
        async for event in session.audio_stream:
            if isinstance(event, OutputSpeechStopped):
                continue
            start = max(now(), ends)
            seconds = event.frame.duration
            samples = np.frombuffer(event.frame.data, np.int16)
            loud = np.abs(samples.astype(np.int32)).max() > AUDIBLE
            result.sound.append((start, samples.copy()))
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
                texts.check_missed()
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


def _until(r: Result, i: int) -> float:
    """i番目の発言の訳とみなす、時刻の終わり。発言の間を長く空けてあるので、時刻で分けられる。"""
    return r.lines[i + 1].start if i + 1 < len(r.lines) else float("inf")


def _said_for(r: Result, i: int) -> str:
    return " ".join("".join(
        t for at, t in r.translated if r.lines[i].start < at <= _until(r, i)).split())


def _heard_for(r: Result, i: int) -> str:
    return " ".join("".join(
        t for at, t in r.heard if r.lines[i].start < at <= _until(r, i)).split())


def _sound_for(r: Result, i: int) -> np.ndarray:
    parts = [x for at, x in r.sound if r.lines[i].start < at <= _until(r, i)]
    return trim(np.concatenate(parts)) if parts else np.zeros(0, np.int16)


def is_right(text: str, patterns: Iterable[str], said: str) -> bool:
    """必要な言葉がそろい、依頼が報告に変わっていないか。"""
    if re.search("ください|お願いします", text) and re.match(r"\W*(I|we|you|he|she|they)\b", said, re.I):
        return False
    return all(re.search(p, said, re.IGNORECASE) for p in patterns)


def compare(expected: list[tuple[str, tuple[str, ...]]], results: dict[str, Result],
            voices: dict[str, list[str]] | None = None) -> str:
    """同じ発言の訳を、条件ごとに並べる。voicesは、訳の声を文字にしたもの。"""
    out, right, spoken = [], dict.fromkeys(results, 0), dict.fromkeys(results, 0)
    for i, (text, patterns) in enumerate(expected):
        out.append(f"  {text}")
        for name, r in results.items():
            said = "" if r.failed else _said_for(r, i)
            ok = is_right(text, patterns, said)
            right[name] += ok
            line = f"    {'○' if ok else '×'} {name}: {said or '（訳なし）'}"
            if voices:
                ok = is_right(text, patterns, voices[name][i])
                spoken[name] += ok
                line += f"  声{'○' if ok else '×'} {voices[name][i]}"
            out.append(line)
            if r.lines[i].heard < 1:  # 聞き違いか、訳の誤りかが分かるように
                out.append(f"        聞き取り: {_heard_for(r, i) or '（なし）'}")
    out.append("  正しい訳の数:")
    for name, r in results.items():
        times = delays(r)
        out.append(f"    {name}: {right[name]}/{len(expected)}"
                   + (f"、声 {spoken[name]}/{len(expected)}" if voices else "")
                   + (f"、訳が聞こえるまで {statistics.median(times):.1f}秒（最長{max(times):.1f}秒）"
                      if times else ""))
    return "\n".join([*out, *(f"  エラー（{name}）: {r.error[:300]}"
                              for name, r in results.items() if r.error)])


def _echoed(r: Result) -> str:
    if r.failed and r.error:
        return f"  つながりませんでした: {r.error[:300]}"
    out = [f"  返ってきた声 {sum(s for _, s in r.audio):.1f}秒（0秒が正しい）、"
           f"文字になった発言 {sum(x.heard >= 0.5 for x in r.lines)}/{len(r.lines)}、{_sound(r)}"]
    if r.audio:  # どの言葉で声が返ったかが分かるように、字幕を並べる
        out += [f"  {c.source or '（原文なし）'} → {c.translation or '（訳なし）'}"
                for c in r.captions.values()]
    return "\n".join(out)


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
    print("翻訳しています（約4分）…", flush=True)
    *jargon, conditions, echo = await in_turn([
        *(measure("ja", "en", _spaced(lines, 6), voices, choose(scene))
          for scene, lines in JARGON.items() for choose in settings.values()),
        measure("en", "ja", _spaced(CONDITIONS, 6), voices, plain),
        # 日本語へ訳す側に日本語を流す。相手のマイクが、こちらの声を拾ったときと同じ
        measure("en", "ja", LINES["ja"], voices, plain, noise=ROOM_NOISE)])
    found = iter(jargon)
    out = []
    for scene, lines in JARGON.items():
        out += [f"\n===== {scenes[scene]['names']['ja']}（ja → en） =====",
                compare(lines, {name: next(found) for name in settings})]
    out += ["\n===== 条件の言葉（en → ja） =====", compare(CONDITIONS, {"訳": conditions}),
            "\n===== 復唱しないか =====", _echoed(echo), str(CONNECTIONS)]
    print(_hide("\n".join(out)))


async def check_splits(voice: Voice) -> None:
    """訳し始める時期で、訳の正しさと速さがどう変わるかを比べる。"""
    voices = await voice.say_all([*(t for lines in SIMILAR.values() for t, _ in lines),
                                  *(t for lines in JARGON.values() for t, _ in lines),
                                  *(t for _, t in LINES["ja"])])
    plain = Glossary.load(GLOSSARY)
    print("翻訳しています（約4分）…", flush=True)
    similar = [(pair, split) for pair in SIMILAR for split in SPLIT_NAMES]
    jargon = [(scene, split) for scene in JARGON for split in SPLIT_NAMES]
    *results, echo = await in_turn([
        *(measure(*pair, _spaced(SIMILAR[pair], 5), voices, plain, split=split)
          for pair, split in similar),
        *(measure("ja", "en", _spaced(JARGON[scene], 6), voices, Glossary.load(GLOSSARY, scene),
                  split=split) for scene, split in jargon),
        measure("en", "ja", LINES["ja"], voices, plain, noise=ROOM_NOISE)])
    found = dict(zip([*similar, *jargon], results))
    print("訳の声を確かめています…", flush=True)
    names = {"ja": "Japanese", "en": "English"}
    out = []
    for (source, target), lines in SIMILAR.items():
        runs = {name: found[(source, target), split] for split, name in SPLIT_NAMES.items()}
        spoken = {name: await asyncio.gather(*(
            voice.listen(_sound_for(r, i), names[target]) for i in range(len(lines))))
            for name, r in runs.items()}
        out += [f"\n===== 似た文が続くとき（{source} → {target}） =====", compare(lines, runs, spoken)]
    for scene, lines in JARGON.items():
        out += [f"\n===== 現場の言葉（{scene}、ja → en） =====", compare(lines, {
            name: found[scene, split] for split, name in SPLIT_NAMES.items()})]
    print(_hide("\n".join([*out, "\n===== 復唱しないか =====", _echoed(echo), str(CONNECTIONS)])))


async def check_connections(voice: Voice, client: genai.Client) -> None:
    """接続を待たせず、話し始めてからつなぐと、訳がどれだけ遅れ、抜けるかを調べる。"""
    voices = await voice.say_all([t for lines in SIMILAR.values() for t, _ in lines])
    config = types.LiveConnectConfig(
        response_modalities=[types.Modality.AUDIO],
        translation_config=types.TranslationConfig(target_language_code=languages.gemini_code("ja")))
    times = []
    for _ in range(OPENINGS):
        began = asyncio.get_running_loop().time()
        async with client.aio.live.connect(model=model_name(), config=config):
            times.append(asyncio.get_running_loop().time() - began)
    print(f"\nGeminiにつなぐ時間: 普段 {statistics.median(times):.2f}秒、最長 {max(times):.2f}秒"
          f"（{OPENINGS}回）\n翻訳しています（約1分半）…", flush=True)
    plain = Glossary.load(GLOSSARY)
    runs = [(pair, spare) for pair in SIMILAR for spare in SPARE_NAMES]
    found = dict(zip(runs, await in_turn(
        measure(*pair, _spaced(SIMILAR[pair], 5), voices, plain, spare=spare) for pair, spare in runs)))
    out = []
    for (source, target), lines in SIMILAR.items():
        out += [f"\n===== {source} → {target} =====", compare(lines, {
            name: found[(source, target), spare] for spare, name in SPARE_NAMES.items()})]
    print(_hide("\n".join([*out, str(CONNECTIONS)])))


async def round_trip(voice: Voice, language: str, voices: dict[str, np.ndarray],
                     glossary: Glossary) -> str:
    """日本語をほかの言語へ訳し、その声を日本語へ訳し戻す。その言語の文を用意しなくても調べられる。"""
    there = await measure("ja", language, [(4 if i == 0 else 6, t) for i, t in enumerate(ROUND_TRIP)],
                          voices, glossary)
    said = [_said_for(there, i) for i in range(len(ROUND_TRIP))]
    sounds = {text: sound for i, text in enumerate(said)
              if _letters(text) and (sound := _sound_for(there, i)).size}
    spoken = list(sounds)
    back = (await measure(language, "ja", [(4 if i == 0 else 6, t) for i, t in enumerate(spoken)],
                          sounds, glossary) if spoken else Result())
    returned = [_said_for(back, spoken.index(t)) if t in sounds else "" for t in said]
    pairs = list(zip(ROUND_TRIP, said, returned))
    going, coming = await asyncio.gather(voice.same_meaning([(a, b) for a, b, _ in pairs]),
                                         voice.same_meaning([(b, c) for _, b, c in pairs]))
    mark = lambda text, right: "×" if not text or right is False else "○" if right else "？"
    out = [f"\n===== {languages.NAMES[language]}（{language}） ====="]
    for (text, there_text, back_text), a, b in zip(pairs, going, coming):
        out += [f"  {text}", f"    {mark(there_text, a)} {there_text or '（訳なし）'}",
                f"    {mark(back_text, b)} {back_text or '（訳なし）'}"]
    for name, r, right in ((f"日本語 → {language}", there, going), (f"{language} → 日本語", back, coming)):
        times = delays(r)
        out.append(f"  {name}: 意味が合った数 {sum(map(bool, right))}/{len(ROUND_TRIP)}"
                   + (f"、訳が聞こえるまで {statistics.median(times):.1f}秒" if times else "")
                   + (f"、エラー: {r.error[:200]}" if r.error else ""))
    return "\n".join(out)


async def check_languages(voice: Voice, codes: list[str]) -> None:
    voices, glossary = await voice.say_all(ROUND_TRIP), Glossary.load(GLOSSARY)
    print(f"{len(codes)}言語を調べています（約{math.ceil(len(codes) / AT_ONCE) * 2}分）…", flush=True)

    async def run(code: str) -> None:
        print(_hide(await round_trip(voice, code, voices, glossary)), flush=True)

    await in_turn([run(code) for code in codes])
    print("\n○×は、別のGeminiのモデルが付けた目安です。提供する前に、その言語が分かる人に確かめてもらってください"
          f"{CONNECTIONS}")


def _chosen_languages(asked: list[str]) -> list[str]:
    if unknown := [c for c in asked if c not in (*languages.CODES, "all") or c == "ja"]:
        sys.exit(f"{'、'.join(unknown)} は調べられません。日本語以外の言語を、次から選んでください: "
                 + " ".join(c for c in languages.CODES if c != "ja"))
    if "all" in asked:
        return [c for c in languages.CODES if c != "ja"]
    return list(dict.fromkeys(asked)) or list(FIRST_LANGUAGES)


def _spaced(expected: list[tuple[str, tuple[str, ...]]], gap: float) -> list[tuple[float, str]]:
    # 最初の接続には時間がかかるので、長めに待つ
    return [(4 if i == 0 else gap, text) for i, (text, _) in enumerate(expected)]


async def main() -> None:
    what = " ".join(sys.argv[1:])
    codes = _chosen_languages(sys.argv[2:]) if sys.argv[1:2] == ["lang"] else []
    if not codes and what not in ("", "scene", "split", "connect"):
        sys.exit(f"「{what}」という測定はありません。何も付けないか、scene、split、connect、lang の"
                 "どれかを付けてください")
    print(f"翻訳エージェントの版: {VERSION}")
    if engine_name() != "gemini":
        sys.exit(".env の TRANSLATION_ENGINE を gemini にしてください")
    glossary = Glossary.load(GLOSSARY)
    client = genai.Client(vertexai=True, project=os.environ["GOOGLE_CLOUD_PROJECT"],
                          location="global")
    voice = Voice(client)
    print("声を合成しています…", flush=True)
    if codes:
        return await check_languages(voice, codes)
    if sys.argv[1:] == ["scene"]:
        return await check_scenes(voice)
    if sys.argv[1:] == ["split"]:
        return await check_splits(voice)
    if sys.argv[1:] == ["connect"]:
        return await check_connections(voice, client)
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
    print(f"\n○ 聞き取れた  △ 出だしが抜けた  × 半分以上が抜けた{CONNECTIONS}")


if __name__ == "__main__":
    logging.disable()  # 失敗の理由は、結果に出す
    try:
        asyncio.run(main())
    except Exception as e:  # 認証の不足など。長い経過は出さず、理由だけを見せる
        sys.exit(_hide(f"測れませんでした: {type(e).__name__}: {e}"[:600]))
