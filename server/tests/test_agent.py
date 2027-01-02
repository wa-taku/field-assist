import asyncio
import json
import os
import re
import subprocess
import sys
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import parse_qsl

import google.auth
import jwt
import numpy as np
import pytest
from aiohttp import test_utils, web
from google.auth.credentials import Credentials
from livekit import rtc

from agent import (check, glossary, google_federation, interpreter, languages, listening, models,
                   utterances)
from agent.archive import CaptionArchive, RoomWatch
from agent.captions import Caption, CaptionBuilder, already_in, encode, same_words, tidy
from agent.glossary import Glossary
from agent.hearing import HearingCheck, SpeechGate, overlaps
from agent.interpreter import Pair, Person, required_pairs
from agent.models import GlossaryTranslationModel, _GlossarySession

GLOSSARY = Glossary.load(glossary.GLOSSARY)


def test_glossary_finds_terms_and_prefers_the_longest():
    found = GLOSSARY.find("冷却水ポンプのオイルシールから漏れ。締め付けトルクは？", "ja", "en")
    assert [f["target"] for f in found] == ["tightening torque", "oil seal", "cooling water pump"]
    assert GLOSSARY.find("Two Check-Valves are open.", "en", "zh") == [
        {"source": "check valve", "target": "止回阀"}]
    pump = {"ja": "ポンプ", "en": "pump"}
    big = {"ja": "冷却水ポンプ", "en": "cooling water pump"}
    assert Glossary([pump, big]).find("冷却水ポンプ", "ja", "en") == [
        {"source": "冷却水ポンプ", "target": "cooling water pump"}]


def test_instruction_lists_both_directions():
    assert 'Always translate "配電盤" as "distribution board".' in GLOSSARY.instruction("ja", "en")
    assert 'Always translate "distribution board" as "配電盤".' in GLOSSARY.instruction("en", "ja")
    assert 'Keep "Modbus" untranslated.' in GLOSSARY.instruction("ja", "zh")


def test_terms_without_a_translation_are_explained_in_english():
    to_thai = GLOSSARY.instruction("ja", "th")
    assert '"配電盤" means "distribution board" in English. Translate that meaning.' in to_thai
    assert 'For the technical term "distribution board" (in English), always say "配電盤".' in (
        GLOSSARY.instruction("th", "ja"))
    assert "distribution board" not in GLOSSARY.instruction("th", "vi")
    assert GLOSSARY.find("配電盤を開けて", "ja", "th") == []


def test_languages_match_the_official_list_and_the_app():
    # 公式の一覧（2026-12-25更新）。noは「no / nb」と書かれている
    official = set("""af ak am ar az be bg bn ca cs da de el en es et eu fa fi fil fr gl gu ha he hi
        hr hu hy id is it ja jv ka kk km kn ko lo lt lv mk ml mn mr ms my ne nl no pa pl pt-BR pt-PT
        ro ru rw sd si sk sl sq sr su sv sw ta te th tr uk ur uz vi zh-Hans zh-Hant zu""".split())
    assert {languages.gemini_code(c) for c in languages.CODES} == official and len(official) == 78
    app = Path(__file__).parents[2] / "app/lib/core/languages.dart"
    in_app = re.findall(r"^  '([\w-]+)': Language\(.*?ja: '([^']+)'", app.read_text("utf-8"), re.M | re.S)
    assert dict(in_app) == languages.IN_JAPANESE and set(languages.IN_JAPANESE) == set(languages.CODES)


def test_every_language_name_is_written_in_its_own_script():
    for code, name in languages.NAMES.items():
        other = "en" if code != "en" and languages.SCRIPTS[code] != languages.LATIN else "ja"
        assert languages.written_in(name, other, code) is not False, code
        for engine_line in range(3):  # 本物につながずに試すときも、何語で話したかを見分けられる
            assert not languages.written_in(models._line(engine_line, code), code, "ja" if code != "ja"
                                            else "en"), code


def test_scene_adds_its_own_terms_and_background():
    path = glossary.GLOSSARY
    plain, site = Glossary.load(path), Glossary.load(path, "construction", " 3階の\n型枠 ")
    assert "ネコ" not in plain.instruction("ja", "en") and plain.find("ネコを取って", "ja", "en") == []
    text = site.instruction("ja", "en")
    assert 'Always translate "ネコ" as "wheelbarrow".' in text and '"配電盤"' in text
    assert "Setting: A construction site" in text and '"3階の 型枠"' in text
    assert "Setting" not in plain.instruction("ja", "en")
    assert Glossary.load(path, "gone").instruction("ja", "en") == plain.instruction("ja", "en")


def test_chinese_is_shown_in_the_chosen_characters():
    assert tidy("請 打開 閥門。", "zh") == "请打开阀门。"
    assert tidy("请 打开 阀门。", "zh-Hant") == "請打開閥門。"
    assert tidy("皇后在這裡。", "zh-Hant") == "皇后在這裡。"
    assert tidy("バルブを 开ける", "zh-Hant") == "バルブを开ける"


def test_every_scene_is_ready_to_use():
    data = json.loads(Path(glossary.GLOSSARY).read_text("utf-8"))
    ids = [s["id"] for s in data["scenes"]]
    assert len(set(ids)) == len(ids)
    for scene in data["scenes"]:
        assert {"ja", "en", "zh"} <= set(scene["names"]) and scene["setting"].isascii()
    assert {s for t in data["terms"] for s in t.get("scenes", [])} <= set(ids)
    assert set(check.JARGON) <= set(ids)


async def test_glossary_reaches_the_gemini_connection():
    model = GlossaryTranslationModel(instruction="G", target_language="zh-Hans", api_key="x",
                                     model="gemini-4-live-translate", voice="Kore")
    session = object.__new__(_GlossarySession)
    session._model, session._opts = model, model._opts
    config = session._build_connect_config()
    assert config.system_instruction == "G"
    assert config.translation_config.target_language_code == "zh-Hans"
    assert config.speech_config.voice_config.prebuilt_voice_config.voice_name == "Kore"


def test_gemini_does_not_repeat_what_needs_no_translation(monkeypatch):
    monkeypatch.setenv("TRANSLATION_ENGINE", "gemini")
    monkeypatch.setenv("GOOGLE_CLOUD_PROJECT", "p")
    model = models.create_model("en", "ja", GLOSSARY)
    assert model.inner._opts.echo_target_language is False and model.inner.voice == ""


def test_the_way_to_split_speech_is_a_setting(monkeypatch):
    monkeypatch.setenv("TRANSLATION_ENGINE", "gemini")
    monkeypatch.setenv("GOOGLE_CLOUD_PROJECT", "p")
    make = lambda: models.create_model("en", "ja", GLOSSARY)
    assert make().detector is utterances.VoiceDetector and not make().whole
    monkeypatch.setenv("TRANSLATION_SPLIT", "whole")
    assert make().whole
    monkeypatch.setenv("TRANSLATION_SPLIT", "x")
    with pytest.raises(RuntimeError):
        make()


@pytest.mark.parametrize("name", ["TRANSLATION_ENGINE", "TRANSLATION_SPLIT"])
def test_wrong_settings_stop_the_agent_at_startup(name):
    """起動してしまうと、最初の通話が始まるまで誤りに気付けない。"""
    done = subprocess.run(
        [sys.executable, "-m", "agent.main", "start"], capture_output=True, text=True, timeout=60,
        env={**os.environ, "TRANSLATION_ENGINE": "fake", name: "x",
             "LIVEKIT_URL": "ws://127.0.0.1:1", "LIVEKIT_API_KEY": "k", "LIVEKIT_API_SECRET": "s"})
    assert done.returncode == 1
    assert f"RuntimeError: {name}" in done.stderr


def builder(nearby=()):
    sent, clock = [], [0.0]
    b = CaptionBuilder(key="k", speaker="u1", source_language="ja", language="en",
                       glossary=GLOSSARY, send=lambda c: sent.append(json.loads(encode(c))),
                       now=lambda: clock[0], heard_nearby=lambda: list(nearby))
    return b, sent, clock


def test_speech_already_in_the_listeners_language_is_recognized():
    assert already_in("Please open it", "ja", "en") and not already_in("OK、開けて", "ja", "en")
    assert already_in("開けて", "en", "ja") and already_in("点検", "en", "ja")
    assert already_in("点検を", "zh", "ja") and not already_in("打开阀门", "zh", "ja")
    assert already_in("打开阀门", "en", "zh") and not already_in("了解", "ja", "zh")
    assert already_in("了解", "ja", "zh", "cmn") and already_in("了解", "ja", "zh", "zh-Hans")
    assert already_in("เปิดวาล์ว", "ja", "th") and not already_in("เปิด valve", "th", "en")
    assert already_in("Mở van ra", "en", "vi", "vi-VN") and not already_in("Mở van ra", "en", "vi")
    assert not already_in("Modbus", "ja", "en", "ja-JP")


def test_speech_in_the_listeners_language_is_shown_as_it_is():
    b, sent, clock = builder()
    b.on_source("Please open the valve.", True)
    assert sent == []  # 訳が届くかもしれないので、少し待つ
    clock[0] = 3
    assert b.check_missed() == 0
    assert [(c["source"], c["translation"], c["translation_final"], c["missed"]) for c in sent] == [
        ("Please open the valve.", "Please open the valve.", True, False)]
    clock[0] = 10
    assert b.check_missed() == 0 and len(sent) == 1
    b.on_source("閉めて。", True)
    b.on_translation("Close it.", True)
    assert (sent[-1]["source"], sent[-1]["translation"]) == ("閉めて。", "Close it.")


def test_other_voices_picked_up_by_the_microphone_are_not_captioned():
    b, sent, clock = builder(nearby=["Now, please open the valve.", "Then close it."])
    b.on_source("Please open the bulb.", True)  # 聞き取り方は、少し違うことがある
    clock[0] = 1
    b.on_source("開けました。", True)
    b.on_translation("I opened it.", True)
    clock[0] = 4
    assert b.check_missed() == 0
    last = {c["id"]: c for c in sent}
    assert [(c["source"], c["translation"]) for c in last.values()] == [("開けました。", "I opened it.")]


def test_a_foreign_word_that_gets_translated_is_an_ordinary_caption():
    b, sent, clock = builder(nearby=["OK"])
    b.on_source("OK", True)
    clock[0] = 1.5
    b.on_translation("Okay.", True)
    clock[0] = 9
    assert b.check_missed() == 0
    assert (sent[-1]["source"], sent[-1]["translation"]) == ("OK", "Okay.")


def test_same_words_ignores_small_differences():
    assert same_words("バルブ を開けて", ["これから始めます。", "バルブを開けてください。"])
    assert not same_words("右側です", ["バルブを開けてください。"]) and not same_words("", ["x"])
    assert not same_words("Please wait", [])


def test_translation_is_attached_to_its_source():
    b, sent, clock = builder()
    b.on_source("配電盤", False)
    b.on_source("配電盤を開けて。", True)
    b.on_translation("Open", False)
    b.on_translation("Open the distribution board.", True)
    clock[0] = 1
    b.on_source("次です。", True)
    b.on_translation("Next.", True)
    last = {c["id"]: c for c in sent}
    assert (last["k-1"]["source"], last["k-1"]["translation"]) == (
        "配電盤を開けて。", "Open the distribution board.")
    assert (last["k-2"]["source"], last["k-2"]["translation"]) == ("次です。", "Next.")
    assert last["k-1"]["terms"] == [{"source": "配電盤", "target": "distribution board"}]
    assert (last["k-1"]["speaker"], last["k-1"]["language"]) == ("u1", "en")


def test_speech_before_the_translation_catches_up_stays_in_one_caption():
    """原文は2文、訳は1文になっても、その後の訳が別の原文に付かない。"""
    b, sent, clock = builder()
    b.on_source("配電盤を開けて。", True)
    b.on_source("それから圧力計を見て。", True)
    clock[0] = 1
    b.on_translation("Open the distribution board and check the pressure gauge", True)
    clock[0] = 4
    b.on_source("次です", True)
    b.on_translation("Next", True)
    last = {c["id"]: c for c in sent}
    assert last["k-1"]["source"] == "配電盤を開けて。それから圧力計を見て。"
    assert last["k-1"]["translation"] == "Open the distribution board and check the pressure gauge"
    assert (last["k-2"]["source"], last["k-2"]["translation"]) == ("次です", "Next")


def test_extra_translation_is_added_to_the_same_caption():
    b, sent, _ = builder()
    b.on_source("開けてから見て。", True)
    b.on_translation("Open it.", True)
    b.on_translation("Then look.", True)
    assert {c["id"] for c in sent} == {"k-1"}
    assert sent[-1]["translation"] == "Open it. Then look."


def test_long_speech_is_split():
    b, sent, _ = builder()
    for _ in range(3):
        b.on_source("あ" * 30 + "。", True)
    b.on_translation("a. b.", True)
    b.on_translation("c.", True)
    last = {c["id"]: c for c in sent}
    assert [last[k]["translation"] for k in ("k-1", "k-2")] == ["a. b.", "c."]


def test_captions_are_split_at_the_end_of_sentences():
    """実際のGeminiの区切り。続けて話すと、文の途中で切れ、次の文の出だしが前の文に付く。"""
    b, sent, clock = builder()
    heard = [(4, "これ から 点検 を 始めます 。バルブ"), (6, "を 開け てください 。"),
             (15, "はい 。"), (20, "圧力は 0"), (20.2, "圧力は 0."), (20.4, "圧力は 0.35メガパスカルです 。"),
             (30, "ボルト を 3 番 から 締め て ください 。 終わっ たら"), (32, "教え て ください 。")]
    said = [(6.1, "From now on, we will begin the inspection."), (8, "Please open the valve."),
            (16, "Yes."), (22, "The pressure is 0.35 megapascals."),
            (33, "Tighten the bolts starting from number 3. When you're"), (35, "done, let me know.")]
    events = sorted([(at, b.on_source, t) for at, t in heard]
                    + [(at, b.on_translation, t) for at, t in said], key=lambda e: e[0])
    for at, push, text in events:
        clock[0] = at
        push(text, not text.startswith("圧力は 0") or text.endswith("。"))
    assert [(c["source"], c["translation"]) for c in {c["id"]: c for c in sent}.values()] == [
        ("これから点検を始めます。バルブを開けてください。",
         "From now on, we will begin the inspection. Please open the valve."),
        ("はい。", "Yes."), ("圧力は0.35メガパスカルです。", "The pressure is 0.35 megapascals."),
        ("ボルトを3番から締めてください。終わったら教えてください。",
         "Tighten the bolts starting from number 3. When you're done, let me know.")]


def test_unfinished_words_do_not_join_after_a_pause():
    b, sent, clock = builder()
    b.on_source("好的，", True)
    b.on_translation("はい、", True)
    clock[0] = 4
    b.on_source("明白了。", True)
    b.on_translation("分かりました。", True)
    assert [c["source"] for c in {c["id"]: c for c in sent}.values()] == ["好的，", "明白了。"]


def test_text_is_tidied_for_reading():
    assert tidy("圧力 は 0.35 メガパスカル です 。", "ja") == "圧力は0.35メガパスカルです。"
    assert tidy("Modbus TCP の 設定", "ja") == "Modbus TCPの設定"
    assert tidy("請打開閥 門。 擰緊螺栓", "zh") == "请打开阀门。拧紧螺栓"
    assert tidy("電源を 開く", "zh") == "電源を開く"  # 日本語で話したときは、そのまま
    assert tidy("Please open the valve.", "en") == "Please open the valve."
    assert tidy("Tell me when you are [catch-up>", "en") == "Tell me when you are"  # Geminiの内部の印
    assert tidy("Use port [A] <5V>.", "en") == "Use port [A] <5V>."


def test_missing_translation_is_reported_once():
    b, sent, clock = builder()
    b.on_source("止めて", False)
    clock[0] = 10
    assert b.check_missed() == 0  # まだ話している
    b.on_source("止めて", True)
    clock[0] = 15
    assert b.check_missed() == 0
    clock[0] = 16
    assert (b.check_missed(), b.check_missed()) == (1, 0)
    assert sent[-1]["missed"] is True
    b.on_translation("Stop", True)  # 遅れて届いたら、取り消す
    assert (sent[-1]["id"], sent[-1]["missed"], sent[-1]["translation"]) == ("k-1", False, "Stop")


def hearing(*sounds, transcript_at=None):
    """0.1秒ごとの音の大きさを順に渡す。"""
    clock = [0.0]
    check = HearingCheck(lambda: clock[0])
    for seconds, level in sounds:
        for _ in range(round(seconds * 10)):
            clock[0] += 0.1
            check.on_audio(0.1, level)
            if transcript_at and abs(clock[0] - transcript_at) < 0.01:
                check.on_transcript()
    return sum(end - start for start, end in check.take_unheard())


def test_speech_without_a_transcript_is_reported():
    voice, quiet = 0.1, 0.001
    assert hearing((1, quiet), (0.8, voice), (5, quiet)) == pytest.approx(0.8)
    assert hearing((1, quiet), (0.8, voice), (2, quiet)) == 0  # まだ待っている
    assert hearing((1, quiet), (0.8, voice), (5, quiet), transcript_at=1.5) == 0
    assert hearing((1, quiet), (0.8, voice), (5, quiet), transcript_at=4) == 0
    assert hearing((1, quiet), (0.2, voice), (5, quiet)) == 0  # 短い物音
    assert hearing((1, quiet), (8, 0.01)) == 0  # 小さな騒音


def test_speech_in_loud_noise_is_reported():
    """騒音が続くと、話し終えても静かにならない。声が終わったという知らせで区切る。"""
    clock = [0.0]
    check = HearingCheck(lambda: clock[0])

    def noise(seconds):
        for _ in range(round(seconds * 10)):
            clock[0] += 0.1
            check.on_audio(0.1, 0.08)

    check.on_voice(False, 0.0)
    noise(3)
    assert check.recent() == []  # 騒音だけでは、話しているとみなさない
    for spoken, reported in ((1.0, 1), (0.3, 0)):  # 短い声は、騒音の長さを足さずに決める
        started = clock[0]
        noise(0.1)
        check.on_voice(True, 0.1)
        noise(spoken - 0.1)
        assert len(check.recent()) > len(check.spoken)
        noise(0.7)
        check.on_voice(False, 0.7)
        assert check.spoken[-1] == pytest.approx((started, started + spoken))
        noise(5)
        assert len(check.take_unheard()) == reported


def test_sound_that_overlaps_others_is_not_the_speakers_own():
    assert overlaps((10, 11), [(3, 4), (9.8, 10.7)])
    assert not overlaps((10, 11), [(10.8, 14)]) and not overlaps((10, 11), [])


def test_noise_between_translations_does_not_keep_the_gate_open():
    """直前の声よりずっと小さい音が続いたら、訳が終わったとみなす。"""
    rng = np.random.default_rng(0)

    def play(gate, *sounds):
        states = []
        for seconds, level in sounds:
            for _ in range(round(seconds * 10)):
                samples = (rng.normal(0, 1, 2400) * level * 32768).clip(-32768, 32767)
                states.append(gate.update(rtc.AudioFrame(
                    samples.astype(np.int16).tobytes(), 24000, 1, 2400)))
        return states
    voice = 0.1
    for noise in (0, 0.0005, 0.0025, 0.0045):  # 一定の大きさで区切ると、後の2つは鳴り続ける
        states = play(SpeechGate(0.3), (1, voice), (3, noise), (1, voice), (2, noise))
        assert all(states[:10]) and not any(states[13:40]), noise
        assert all(states[40:50]) and not any(states[53:]), noise
    assert all(play(SpeechGate(0.3), (0.5, voice), (0.2, 0.002), (0.5, voice)))  # 息継ぎでは切らない


def test_untranslated_source_does_not_shift_later_captions():
    b, sent, clock = builder()
    b.on_source("えーと", True)
    clock[0] = 20
    b.on_source("止めて", True)
    b.on_translation("Stop", True)
    last = {c["id"]: c for c in sent}
    assert last["k-1"]["translation"] == ""
    assert (last["k-2"]["source"], last["k-2"]["translation"]) == ("止めて", "Stop")


def test_translation_without_source_is_still_shown():
    b, sent, _ = builder()
    b.on_translation("", True)
    assert sent == []
    b.on_translation("Hello", True)
    assert (sent[-1]["source"], sent[-1]["translation"]) == ("", "Hello")


def test_required_pairs():
    worker = Person("w", "ja", "TR_w")
    a, b, c = Person("a", "en", "TR_a"), Person("b", "en", "TR_b"), Person("c", "zh", "TR_c")
    assert required_pairs([worker]) == set()
    assert required_pairs([worker, a]) == {Pair("w", "TR_w", "ja", "en"), Pair("a", "TR_a", "en", "ja")}
    assert len(required_pairs([worker, a, b])) == 3  # 同じ言語の支援者は訳を共有
    assert len(required_pairs([worker, a, c])) == 6
    assert required_pairs([worker, Person("d", "ja", "TR_d")]) == set()  # 同じ言語なら訳さない
    chinese = [Person("a", "zh", "TR_a"), Person("b", "zh-Hant", "TR_b")]
    assert required_pairs(chinese) == set()  # 文字が違うだけで、話し言葉は同じ
    assert required_pairs([worker, Person("a", "en", None)]) == {Pair("w", "TR_w", "ja", "en")}


async def test_livekit_recording_is_always_off(monkeypatch):
    """LiveKit Cloudの記録機能は国外に保存するため、接続する前に必ず止める。"""
    from unittest.mock import AsyncMock, MagicMock

    from agent import main

    monkeypatch.setattr(main, "Interpreter", MagicMock())
    monkeypatch.setenv("TRANSLATION_ENGINE", "fake")
    ctx = MagicMock(connect=AsyncMock())
    ctx.job.metadata = ""
    monkeypatch.delenv("API_URL", raising=False)
    await main.translator(ctx)
    calls = [c[0] for c in ctx.method_calls]
    assert calls.index("init_recording") < calls.index("connect")
    options = ctx.init_recording.call_args.args[0]
    assert options == {"audio": False, "transcript": False, "traces": False, "logs": False}


async def test_archive_sends_the_latest_captions_and_retries(monkeypatch):
    monkeypatch.setattr("agent.archive.FLUSH_SECONDS", 60)
    received, failures = [], [500, 503]

    async def handler(request):
        claims = jwt.decode(request.headers["authorization"].removeprefix("Bearer "), "s" * 32,
                            algorithms=["HS256"], audience="captions")
        assert claims["sub"] == request.match_info["room"] == "b_1"
        if failures:
            return web.Response(status=failures.pop())
        received.append(await request.json())
        return web.Response(status=204)

    app = web.Application()
    app.router.add_post("/v1/internal/broadcasts/{room}/captions", handler)
    runner = web.AppRunner(app)
    await runner.setup()
    site = web.TCPSite(runner, "127.0.0.1", 0)
    await site.start()
    port = site._server.sockets[0].getsockname()[1]
    try:
        archive = CaptionArchive(f"http://127.0.0.1:{port}", "s" * 32, "b_1")
        first = Caption("k-1", "u1", "ja", "en", source="配電盤")
        archive.add(first)
        assert not await archive._flush()
        first.translation = "Distribution board"
        archive.add(first)
        archive.add(Caption("k-2", "u2", "en", "ja", source="Yes"))
        await archive.aclose()  # 通話が終わるときに、残りを送り切る
    finally:
        await runner.cleanup()
    [batch] = received
    assert [(c["id"], c["source"], c["translation"]) for c in batch] == [
        ("k-1", "配電盤", "Distribution board"), ("k-2", "Yes", "")]
    assert all(c["spoken_at"] > 1_700_000_000 for c in batch)


async def test_agent_learns_whether_there_is_room_for_connections(monkeypatch):
    monkeypatch.setattr("agent.archive.ROOM_SECONDS", 0.01)
    answers, asked = {"status": 200, "data": {"roomy": True}}, []

    async def handler(request):
        claims = jwt.decode(request.headers["authorization"].removeprefix("Bearer "), "s" * 32,
                            algorithms=["HS256"], audience="connections")
        asked.append(claims["sub"])
        return web.json_response(**answers)

    async def becomes(expected):
        async with asyncio.timeout(5):
            while watch() is not expected:
                await asyncio.sleep(0.01)

    app = web.Application()
    app.router.add_get("/v1/internal/broadcasts/{room}/connections", handler)
    server = test_utils.TestServer(app)
    await server.start_server()
    watch = RoomWatch(str(server.make_url("/")), "s" * 32, "b_1")
    try:
        assert not watch()  # 分かるまでは、余裕がないとみなす
        monkeypatch.setattr("agent.archive.ROOM_SECONDS", 1)
        await becomes(True)
        monkeypatch.setattr("agent.archive.ROOM_SECONDS", 0.01)
        for trouble in ({"data": {"roomy": False}}, {"status": 503}, {"data": {}}, {"data": []}):
            answers = {"status": 200} | trouble
            await becomes(False)
            answers = {"data": {"roomy": True}}
            await becomes(True)  # 失敗しても、たずね続ける
        assert set(asked) == {"b_1"}
    finally:
        await watch.aclose()
        await server.close()


async def test_every_connection_shares_one_google_sign_in(monkeypatch):
    """発言ごとに権限を取り直すと、その分だけ訳が遅れる。"""
    monkeypatch.setenv("TRANSLATION_ENGINE", "gemini")
    monkeypatch.setenv("GOOGLE_CLOUD_PROJECT", "demo")
    monkeypatch.setattr(models, "_CREDENTIALS", models._SharedCredentials())
    found, refreshed = [], []

    class Account(Credentials):
        def refresh(self, request):
            time.sleep(0.05)
            refreshed.append(1)
            self.token = f"token-{len(refreshed)}"
            self.expiry = datetime.now(UTC).replace(tzinfo=None) + timedelta(hours=1)

    def default(scopes):
        found.append(scopes)
        account = Account()
        account._quota_project_id = "billed"
        return account, "demo"

    monkeypatch.setattr(google.auth, "default", default)
    shared = [models.create_model(*pair, GLOSSARY).inner._opts.credentials
              for pair in (("en", "ja"), ("ja", "en"))]
    assert shared[0] is shared[1] is not None and not found  # 始めるだけでは、取りに行かない
    await asyncio.gather(*(asyncio.to_thread(c.refresh, None) for c in shared * 3))
    assert (shared[0].token, len(found), len(refreshed)) == ("token-1", 1, 1)
    assert shared[0].quota_project_id == "billed"  # 手元のPCの認証では、費用を付ける先に使う
    shared[0].expiry = datetime.now(UTC).replace(tzinfo=None)  # 1時間たった
    shared[1].refresh(None)
    assert (shared[0].token, len(found)) == ("token-2", 1)


async def test_a_refused_caption_does_not_hold_back_the_others(monkeypatch):
    """1件だけ受け付けられない字幕があっても、残りは保存する。"""
    monkeypatch.setattr("agent.archive.FLUSH_SECONDS", 60)
    saved, posts = [], []

    async def handler(request):
        batch = await request.json()
        posts.append(len(batch))
        if any(c["language"] == "xx" for c in batch):
            return web.json_response({"detail": "invalid_request"}, status=422)
        saved.extend(c["id"] for c in batch)
        return web.Response(status=204)

    app = web.Application()
    app.router.add_post("/v1/internal/broadcasts/{room}/captions", handler)
    server = test_utils.TestServer(app)
    await server.start_server()
    try:
        archive = CaptionArchive(str(server.make_url("/")), "s" * 32, "b_1")
        for n, language in enumerate(["en", "xx", "en", "en"]):
            archive.add(Caption(f"k-{n}", "u1", "ja", language, source="はい"))
        assert await archive._flush()
        assert saved == ["k-0", "k-2", "k-3"]
        assert posts == [4, 1, 1, 1, 1]
        await archive.aclose()
        assert len(posts) == 5  # 断られたものを、送り直さない
    finally:
        await server.close()


async def test_lost_subscription_is_requested_again(monkeypatch):
    """つなぎ直しの最中に、音声を受け取る要求が捨てられても、訳が出ないままにならない。"""
    monkeypatch.setattr(listening, "CHECK_SECONDS", 0.01)
    requests = []

    def track(sid, source, subscribed):
        return SimpleNamespace(
            sid=sid, source=source, subscribed=subscribed,
            set_subscribed=lambda on: requests.append((sid, on)))

    microphone, camera = rtc.TrackSource.SOURCE_MICROPHONE, rtc.TrackSource.SOURCE_CAMERA
    lost = track("lost", microphone, False)
    tracks = [lost, track("heard", microphone, True), track("video", camera, False)]
    person = SimpleNamespace(
        kind=rtc.ParticipantKind.PARTICIPANT_KIND_STANDARD,
        track_publications={t.sid: t for t in tracks})
    room = rtc.EventEmitter()
    room.remote_participants = {"u": person}
    watching = asyncio.create_task(listening.keep_subscribed(room, interpreter._is_microphone))
    while not requests:
        await asyncio.sleep(0.01)
    lost.subscribed = True
    await asyncio.sleep(0.03)
    done = len(requests)
    await asyncio.sleep(0.05)
    watching.cancel()
    assert requests[:2] == [("lost", False), ("lost", True)]
    assert {sid for sid, _ in requests} == {"lost"}
    assert len(requests) == done  # 受け取れたら、それ以上は要求しない

    # つなぎ直した直後は、見回りを待たずに要求する
    monkeypatch.setattr(listening, "CHECK_SECONDS", 60)
    requests.clear()
    lost.subscribed = False
    watching = asyncio.create_task(listening.keep_subscribed(room, interpreter._is_microphone))
    await asyncio.sleep(0.03)
    assert requests == []
    room.emit("reconnected")
    await asyncio.sleep(0.03)
    watching.cancel()
    assert requests == [("lost", False), ("lost", True)]


class Studio:
    """人が出入りする部屋と、始めた翻訳・終えた翻訳の記録。"""

    def __init__(self, monkeypatch):
        self.room = room = rtc.EventEmitter()
        room.local_participant = SimpleNamespace(
            identity="agent", track_publications={}, register_rpc_method=lambda *_: None)
        room.remote_participants = {}
        room.connection_state = rtc.ConnectionState.CONN_CONNECTED
        self.started, self.closed = [], []
        self.talk = interpreter.Interpreter(room, Glossary([]), "fake", None, None)
        room.local_participant.set_attributes = self._set_attributes
        self.state = None
        monkeypatch.setattr(self.talk, "_start", self._start)

    async def _start(self, pair):
        async def aclose():
            self.closed.append(pair.track_sid)
        self.started.append(pair.track_sid)
        self.talk._sessions[pair] = SimpleNamespace(aclose=aclose)

    async def _set_attributes(self, attributes):
        self.state = attributes["translation"]

    def enter(self, name, language, sid, subscribed=True):
        self.room.remote_participants[name] = SimpleNamespace(
            identity=name, attributes={"language": language},
            kind=rtc.ParticipantKind.PARTICIPANT_KIND_STANDARD,
            track_publications={sid: SimpleNamespace(
                sid=sid, source=rtc.TrackSource.SOURCE_MICROPHONE, subscribed=subscribed)})

    async def after(self, event):
        self.room.emit(event)
        await asyncio.sleep(0.02)

    async def switch(self, to):
        await self.talk._set_translation(SimpleNamespace(payload=to))
        await asyncio.sleep(0.02)


async def test_translation_is_rebuilt_after_moving_to_another_livekit_server(monkeypatch):
    """LiveKitの1台が落ちると、マイクは同じ人のまま、別のトラックとして現れる。"""
    s = Studio(monkeypatch)
    s.enter("worker", "ja", "old-1")
    s.enter("supporter", "en", "old-2")
    s.talk.start()
    await asyncio.sleep(0.02)
    assert sorted(s.started) == ["old-1", "old-2"]
    s.enter("worker", "ja", "new-1")
    s.enter("supporter", "en", "new-2")
    await s.after("reconnected")
    await s.talk.aclose()
    assert sorted(s.started) == ["new-1", "new-2", "old-1", "old-2"]
    assert sorted(s.closed)[-2:] == ["old-1", "old-2"]


async def test_nothing_is_sent_while_disconnected(monkeypatch):
    """切れている間に送ると、返事を待ち続けて、つながった後の翻訳の開始が遅れる。"""
    s = Studio(monkeypatch)
    s.enter("worker", "ja", "w")
    s.enter("supporter", "en", "s")
    s.room.connection_state = rtc.ConnectionState.CONN_RECONNECTING
    s.talk.start()
    await asyncio.sleep(0.02)
    assert s.state is None
    s.room.connection_state = rtc.ConnectionState.CONN_CONNECTED
    await s.after("reconnected")
    await s.talk.aclose()
    assert s.state == "on"


async def test_captions_missed_while_offline_are_sent_again(monkeypatch):
    """通信が切れていた人には、その間の相手の発言を文字で渡す。ほかの人が入る前の会話は渡さない。"""
    def caption(name, speaker, language, translation, missed=False):
        return Caption(name, speaker, "en", language, source="…", translation=translation,
                       missed=missed)
    s = Studio(monkeypatch)
    sent = []

    async def publish_data(payload, *, reliable, topic, destination_identities=None):
        assert reliable and topic == ("missed_caption" if destination_identities else "caption")
        if destination_identities:
            sent.append((json.loads(payload)["id"], destination_identities))

    async def ask(who):
        sent.clear()
        return await s.talk._send_missed(SimpleNamespace(caller_identity=who, payload=""))
    s.room.local_participant.publish_data = publish_data
    monkeypatch.setattr(interpreter, "RECENT_CAPTION_SECONDS", 0.2)
    s.enter("ken", "en", "k")
    s.talk.start()
    await s.after("participant_connected")
    s.talk._send_caption(caption("a", "ken", "ja", "入る前"))
    s.enter("worker", "ja", "w")
    await s.after("participant_connected")
    unfinished = caption("b", "ken", "ja", "")
    s.talk._send_caption(unfinished)
    s.talk._send_caption(caption("c", "ken", "ja", "", missed=True))
    s.talk._send_caption(caption("d", "worker", "en", "mine"))
    s.talk._send_caption(caption("e", "ken", "zh", "其他语言"))
    assert await ask("worker") == "1"
    assert sent == [("c", ["worker"])]
    unfinished.translation = "右の弁を閉めてください。"
    s.talk._send_caption(unfinished)
    assert await ask("worker") == "2"
    assert [i for i, _ in sent] == ["b", "c"]  # 話した順
    assert await ask("ken") == "1"
    # 入り直した直後で、本人がまだ見えていなければ、見えるまで待つ
    back = s.room.remote_participants.pop("worker")
    asking = asyncio.create_task(ask("worker"))
    await asyncio.sleep(0.05)
    assert not asking.done()
    s.room.remote_participants["worker"] = back
    assert await asking == "2"
    await asyncio.sleep(0.25)
    assert await ask("worker") == "0"  # 古いものは送らない
    assert await ask("stranger") == "0"
    await s.talk.aclose()


async def test_translation_waits_until_the_voice_arrives(monkeypatch):
    """声が届く前に始めると、アプリが原音を止めるので、その間の発言がどちらでも伝わらない。"""
    s = Studio(monkeypatch)
    s.enter("worker", "ja", "w", subscribed=False)
    s.enter("supporter", "en", "s")
    s.talk.start()
    await asyncio.sleep(0.02)
    assert (s.started, s.state) == (["s"], "idle")
    s.enter("worker", "ja", "w")
    await s.after("track_subscribed")
    await s.talk.aclose()
    assert (s.started, s.state) == (["s", "w"], "on")


async def test_switched_off_translation_comes_back_for_another_person(monkeypatch):
    s = Studio(monkeypatch)
    s.enter("worker", "ja", "w")
    s.enter("ken", "en", "k1")
    s.talk.start()
    await asyncio.sleep(0.02)
    await s.switch("off")
    assert sorted(s.closed) == ["k1", "w"]

    del s.room.remote_participants["ken"]
    await s.after("participant_disconnected")
    s.enter("ken", "en", "k2")  # つなぎ直しただけの人には、切ったままにする
    await s.after("participant_connected")
    assert sorted(s.started) == ["k1", "w"]

    del s.room.remote_participants["ken"]
    await s.after("participant_disconnected")
    s.enter("li", "zh", "l")
    await s.after("participant_connected")
    await s.talk.aclose()
    assert sorted(s.started) == ["k1", "l", "w", "w"]


FEDERATION = {
    "GOOGLE_FEDERATION_PROVIDER":
        "projects/123/locations/global/workloadIdentityPools/azure/providers/azure",
    "GOOGLE_FEDERATION_AUDIENCE": "api://google", "AZURE_CLIENT_ID": "client-1",
    "GOOGLE_SERVICE_ACCOUNT": "translator@demo.iam.gserviceaccount.com",
    "IDENTITY_HEADER": "header-1"}


def test_azure_identity_is_exchanged_for_a_google_token(monkeypatch):
    """通信だけを置き換え、Googleのライブラリに一連のやり取りをさせる。"""
    env = FEDERATION | {"IDENTITY_ENDPOINT": "http://localhost:42356/msi/token"}
    google_federation.configure(env)
    path = env["GOOGLE_APPLICATION_CREDENTIALS"]
    monkeypatch.setenv("GOOGLE_APPLICATION_CREDENTIALS", path)
    monkeypatch.setenv("GOOGLE_CLOUD_PROJECT", "demo")
    calls = []

    def request(url, method="GET", body=None, headers=None, **_):
        url, _, query = url.partition("?")
        body = body.decode() if isinstance(body, bytes) else body
        calls.append((url, dict(parse_qsl(query)), dict(parse_qsl(body or "")), headers))
        answer = {
            "http://localhost:42356/msi/token": {"access_token": "azure-token"},
            "https://sts.googleapis.com/v1/token": {
                "access_token": "federated", "token_type": "Bearer", "expires_in": 3600,
                "issued_token_type": "urn:ietf:params:oauth:token-type:access_token"},
            "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/"
            "translator@demo.iam.gserviceaccount.com:generateAccessToken": {
                "accessToken": "google-token", "expireTime": "2099-01-01T00:00:00Z"}}[url]
        return SimpleNamespace(status=200, headers={}, data=json.dumps(answer).encode())

    try:
        assert os.stat(path).st_mode & 0o077 == 0  # ほかの利用者には読めない
        credentials, project = google.auth.default(
            scopes=["https://www.googleapis.com/auth/cloud-platform"], request=request)
        calls.clear()
        credentials.refresh(request)
    finally:
        os.unlink(path)
    assert (credentials.token, project) == ("google-token", "demo")
    (_, query, _, azure), (_, _, exchange, _), (_, _, _, google_headers) = calls
    assert (query["resource"], query["client_id"]) == ("api://google", "client-1")
    assert azure["X-IDENTITY-HEADER"] == "header-1"
    assert exchange["subject_token"] == "azure-token"
    assert exchange["audience"] == f"//iam.googleapis.com/{FEDERATION['GOOGLE_FEDERATION_PROVIDER']}"
    assert {k.lower(): v for k, v in google_headers.items()}["authorization"] == "Bearer federated"


def test_federation_is_optional_but_never_half_configured():
    env = {}
    google_federation.configure(env)
    assert env == {}
    with pytest.raises(RuntimeError, match="IDENTITY_ENDPOINT"):
        google_federation.configure(dict(FEDERATION))


def test_check_finds_lost_speech_and_lost_openings():
    lines = [check.Line("バルブを開けてください。", 2, 4), check.Line("はい。", 8, 8.4),
             check.Line("圧力は0.35です。", 13, 15), check.Line("終わったら教えてください。", 20, 22)]
    check.score(lines, [(3, "バルブを開けて"), (4.5, "ください。"), (15, "0.35です。"),
                        (21, "終わったら、"), (22.5, "教えて下さい")])
    assert [round(x.heard, 1) for x in lines] == [1.0, 0.0, 0.6, 0.8]
    assert [x.opening for x in lines] == [True, False, False, True]
    # 訳が聞こえるまでの時間は、聞き取れた発言だけで測る。落ちた「はい。」の後の音は数えない
    assert check.delays(check.Result(lines, audio=[(5, 1), (16.5, 1)])) == [1.5]
    # 話す前に届いた文字は、その発言のものではない
    late = [check.Line("はい。", 1, 1.4), check.Line("はい。", 5, 5.4)]
    check.score(late, [(2, "はい。")])
    assert [x.heard for x in late] == [1.0, 0.0]


async def test_check_uses_another_voice_model_when_one_is_missing():
    used = []

    async def generate(*, model, contents, config):
        used.append(model)
        if model == check.VOICE_MODELS[0]:
            raise check.errors.ClientError(404, {"error": {"message": "not found"}})
        data = (b"\x00\x00" * 2400) + (b"\x00\x10" * 12000)
        part = SimpleNamespace(inline_data=SimpleNamespace(data=data))
        return SimpleNamespace(candidates=[SimpleNamespace(content=SimpleNamespace(parts=[part]))])

    client = SimpleNamespace(aio=SimpleNamespace(models=SimpleNamespace(generate_content=generate)))
    voice = check.Voice(client)
    said = await asyncio.gather(*(voice.say(str(n)) for n in range(3)))
    assert [len(s) for s in said] == [12000] * 3  # 前後の無音は除く
    assert set(used) == set(check.VOICE_MODELS[:2])
