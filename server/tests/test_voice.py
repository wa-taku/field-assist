"""「1人で聞く」の、声での質問と答えの読み上げ。Azureにはつながず、通信だけを差し替える。"""

import asyncio
import base64
import io
import json
import logging
import wave

import pytest
from aiohttp import test_utils, web

from agent import languages
from api import assistant, voice
from api.config import AssistConfig, VoiceConfig, voice_config
from tests.test_api import world  # noqa: F401
from tests.test_assistant import FAKE, Model, ask_alone, lines, needs_database

SOUND = b"\x00\x20\x00\xe0" * 1600  # 0.2秒
SILENCE = bytes(6400)
on = pytest.mark.parametrize(
    "world", [{"assist": AssistConfig(questions_per_day=2), "voice": VoiceConfig()}], indirect=True)


class Engine:
    def __init__(self, heard="型番は？", error=None):
        self.heard, self.error, self.asked, self.said = heard, error, [], []

    async def hear(self, sound, language, words):
        self.asked.append((sound, language, words))
        if self.error:
            raise self.error
        return self.heard

    async def say(self, text, language):
        self.said.append((text, language))
        if self.error:
            raise self.error
        return text.encode()


def test_settings():
    assert voice_config({}) is None
    assert voice_config({"ASSIST_VOICE": "fake"}) is None  # AIに聞く自体を使わない
    fake = {"ASSIST_ENGINE": "fake"}
    assert voice_config(fake) is None
    assert voice_config(fake | {"ASSIST_VOICE": "fake"}).engine == "fake"
    azure = fake | {"ASSIST_VOICE": "azure", "SPEECH_RESOURCE_ID": "/r", "SPEECH_TOKEN": "t-1",
                    "SPEECH_URL": "https://x.cognitiveservices.azure.com/"}
    config = voice_config(azure)
    assert config.url == "https://x.cognitiveservices.azure.com" and "t-1" not in repr(config)
    for bad in (fake | {"ASSIST_VOICE": "x"}, azure | {"SPEECH_URL": "http://x"},
                azure | {"SPEECH_RESOURCE_ID": ""}, azure | {"SPEECH_TOKEN": ""}):
        with pytest.raises(RuntimeError):
            voice_config(bad)


def test_every_language_has_a_locale():
    assert set(languages.CODES) - set(voice.LOCALES) == {"ak", "rw"}  # Azureの一覧にない
    assert set(voice.LOCALES) <= set(languages.CODES)
    # Azureに標準の声がない言語。文字だけで答える
    assert set(languages.CODES) - set(voice.VOICES) == {"ak", "be", "ha", "rw", "sd"}
    for code, name in voice.VOICES.items():
        assert name.split("-")[0] == voice.LOCALES[code].split("-")[0], code
        assert name.endswith("Neural") and "HD" not in name and "Multilingual" not in name, code


@pytest.mark.parametrize("text, expected", [
    ("型番はABC-1です。電圧は200Vで", ["型番はABC-1です。", "電圧は200Vで"]),
    ("The pressure is 0.62 MPa. Close", ["The pressure is 0.62 MPa.", "Close"]),
    ("No. 3 is the main valve", ["No. 3 is the main valve"]),
    ("読めません。近くで写してください。", ["読めません。近くで写してください。", ""]),
    ("Öffnen Sie das Ventil 3. Danach", ["Öffnen Sie das Ventil 3. Danach"]),  # 「3番目の」とも読める
    ("वाल्व बंद करें। फिर", ["वाल्व बंद करें।", " फिर"]),
    ("أغلق الصمام الآن. هل", ["أغلق الصمام الآن.", "هل"]),
    ("کیا والو بند ہے؟ جی", ["کیا والو بند ہے؟", " جی"]),
    ("ဗားကို ပိတ်ပါ။ ပြီး", ["ဗားကို ပိတ်ပါ။", " ပြီး"]),
    ("សូមបិទវ៉ាល់។ បន្ទាប់", ["សូមបិទវ៉ាល់។", " បន្ទាប់"]),
    ("", [""])])
def test_sentences(text, expected):
    assert voice.sentences(text) == expected


async def spoken(model, engine):
    helper = assistant.Assistant(FAKE, model)
    say = voice.Voice(VoiceConfig(), engine).say
    question = assistant.Question(b"", "型番は？", "x")
    return lines("".join([line async for line in helper.answer(
        question, say=lambda text: say(text, "ja"))]))


async def test_each_sentence_is_read_aloud_before_the_end():
    result = await spoken(Model("型番はABC-1", "です。電圧は", "200Vです"), Engine())
    assert "".join(r.get("text", "") for r in result) == "型番はABC-1です。電圧は200Vです"
    assert [base64.b64decode(r["sound"]).decode() for r in result if "sound" in r] == [
        "型番はABC-1です。", "電圧は200Vです"]
    assert result[-1] == {"done": True}


async def test_text_does_not_wait_for_the_voice():
    class Slow(Engine):
        async def say(self, text, language):
            await asyncio.sleep(0.05)
            return await super().say(text, language)

    result = await spoken(Model("型番はABC-1です。", "電圧は200Vです。"), Slow())
    assert [next(iter(r)) for r in result] == ["text", "text", "sound", "sound", "done"]


async def test_the_answer_survives_a_broken_voice():
    engine = Engine(error=voice.VoiceError("Azure answered 429"))
    result = await spoken(Model("型番はABC-1です。", "電圧は200Vです。"), engine)
    assert [next(iter(r)) for r in result if "silent" not in r] == ["text", "text", "done"]
    assert sum("silent" in r for r in result) == 1 and len(engine.said) == 1


async def test_an_unfinished_answer_ends_at_once():
    class Stuck(Engine):
        async def say(self, text, language):
            await asyncio.sleep(10)

    async with asyncio.timeout(1):
        result = await spoken(Model("型番はABC-1です。", error=RuntimeError("x")), Stuck())
    assert result == [{"text": "型番はABC-1です。"}, {"error": "assist_failed"}]


async def test_contents_never_reach_the_log(caplog, monkeypatch):
    caplog.set_level(logging.INFO)
    await spoken(Model("型番はABC-1です。"), Engine())
    for error in (RuntimeError("型番は？"), voice.VoiceError("Azure answered 500")):
        with pytest.raises(voice.VoiceError):
            await voice.Voice(VoiceConfig(), Engine(error=error)).hear(SOUND, "ja", [])
    assert "型番" not in caplog.text
    assert "RuntimeError" in caplog.text and "said: ok" in caplog.text

    class Stuck(Engine):
        async def hear(self, *_):
            await asyncio.sleep(10)

    monkeypatch.setattr(voice, "WAIT_SECONDS", 0.05)
    with pytest.raises(voice.VoiceError, match="timeout"):
        await voice.Voice(VoiceConfig(), Stuck()).hear(SOUND, "ja", [])


async def test_noise_is_not_a_question():
    assert await voice.Voice(VoiceConfig(), Engine(" 。")).hear(SOUND, "ja", []) == ""
    fake = voice.Voice(VoiceConfig())
    assert await fake.hear(SILENCE, "ja", []) == "" and "テスト用" in await fake.hear(SOUND, "ja", [])
    with wave.open(io.BytesIO(await fake.say("こんにちは", "ja"))) as f:
        assert f.getnframes() / f.getframerate() == pytest.approx(0.6)


async def test_azure(monkeypatch):
    seen = {}

    async def token(request):
        seen["resource"] = request.query["resource"]
        return web.json_response({"access_token": "t-1"})

    async def hear(request):
        form = await request.post()
        seen["hear"] = (request.headers["authorization"], request.query["api-version"],
                        json.loads(form["definition"]))
        with wave.open(io.BytesIO(form["audio"].file.read())) as f:
            seen["audio"] = (f.getframerate(), f.getnchannels(), f.readframes(f.getnframes()))
        return web.json_response({"combinedPhrases": [{"text": "型番は？"}], "phrases": []})

    async def say(request):
        seen["say"] = (request.headers["authorization"], request.headers["content-type"],
                       await request.text())
        return web.Response(body=b"ID3", status=seen.get("status", 200))

    app = web.Application()
    app.router.add_get("/token", token)
    app.router.add_post("/speechtotext/transcriptions:transcribe", hear)
    app.router.add_post("/tts/cognitiveservices/v1", say)
    async with test_utils.TestServer(app) as server:
        monkeypatch.setenv("IDENTITY_ENDPOINT", str(server.make_url("/token")))
        monkeypatch.setenv("IDENTITY_HEADER", "h-1")
        voices = voice.Voice(VoiceConfig(engine="azure", url=str(server.make_url("")).rstrip("/"),
                                         resource_id="/subscriptions/s/x", client_id="client-1"))
        assert await voices.hear(SOUND, "zh-Hant", ["端子臺"]) == "型番は？"
        assert await voices.say("A & B <1>\x00", "ja") == b"ID3"
        seen["status"] = 429
        with pytest.raises(voice.VoiceError, match="429"):
            await voices.say("A", "ja")
    assert seen["resource"] == "https://cognitiveservices.azure.com"
    assert seen["audio"] == (16000, 1, SOUND)
    authorization, version, definition = seen["hear"]
    assert (authorization, version) == ("Bearer t-1", "2025-10-15")
    assert definition == {"locales": ["zh-TW"], "profanityFilterMode": "None",
                          "phraseList": {"phrases": ["端子臺"]}}
    authorization, kind, _ = seen["say"]
    assert (authorization, kind) == ("Bearer aad#/subscriptions/s/x#t-1", "application/ssml+xml")


async def test_azure_is_sent_safe_text(monkeypatch):
    """答えに記号があっても、読み上げの指示の形が壊れない。"""
    sent = []

    async def say(request):
        sent.append(await request.text())
        return web.Response(body=b"ID3")

    app = web.Application()
    app.router.add_post("/tts/cognitiveservices/v1", say)
    async with test_utils.TestServer(app) as server:
        voices = voice.Voice(VoiceConfig(engine="azure", url=str(server.make_url("")).rstrip("/"),
                                         resource_id="/r", token="t-1"))
        await voices.say("A & B <break/>\x00", "en")
        await voices.say("Isara ang balbula.", "fil")
    assert 'xml:lang="en-US"><voice name="en-US-AvaNeural">A &amp; B &lt;break/&gt;</voice>' in sent[0]
    assert 'xml:lang="fil-PH"><voice name="fil-PH-BlessicaNeural">Isara' in sent[1]


async def test_a_language_without_a_voice_is_answered_in_text(caplog):
    engine = Engine()
    say = voice.Voice(VoiceConfig(), engine).say
    parts = [line async for line in assistant.Assistant(FAKE, Model("Rufe bawul ɗin.", " Jira.")).answer(
        assistant.Question(b"", "?", "x"), say=lambda text: say(text, "ha"))]
    result = lines("".join(parts))
    assert [r for r in result if "silent" not in r] == [
        {"text": "Rufe bawul ɗin."}, {"text": " Jira."}, {"done": True}]
    assert sum("silent" in r for r in result) == 1 and not engine.said
    assert not [r for r in caplog.records if r.levelno >= logging.ERROR]  # 故障ではない


# ---- API ----

async def speak(person, sound=SOUND, path="voice", **body):
    return await person.post(f"/v1/questions/{path}", sound=base64.b64encode(sound).decode(),
                             **{"language": "ja"} | body)


@needs_database
@pytest.mark.parametrize("world", [{"assist": FAKE}], indirect=True)
async def test_voice_is_off_unless_the_server_turns_it_on(world):  # noqa: F811
    person = await world.user("作業者")
    me = (await world.client.get("/v1/me", headers=person.headers)).json()
    assert (me["assist"], me["voice"]) == (True, False)
    r = await speak(person)
    assert (r.status_code, r.json()["detail"]) == (403, "assist_unavailable")
    assert not any("sound" in line for line in lines((await ask_alone(person, aloud=True)).text))


@needs_database
@on
async def test_asking_by_voice(world):  # noqa: F811
    person = await world.user("作業者")
    assert (await world.client.get("/v1/me", headers=person.headers)).json()["voice"] is True
    engine = world.app.state.voice._engine = Engine()
    r = await speak(person, scene="maintenance")
    assert (r.status_code, r.json()) == (200, {"text": "型番は？"})
    sound, language, words = engine.asked[0]
    assert (sound, language) == (SOUND, "ja") and "配電盤" in words

    # 送れないものは、回数に数えずに断る
    assert (await speak(person, b"")).status_code == 422
    assert (await speak(person, SOUND + b"x")).status_code == 422
    r = await speak(person, language="ak")
    assert (r.status_code, r.json()["detail"]) == (409, "voice_language")
    assert (await world.client.post("/v1/questions/voice", json={})).status_code == 401

    # 聞き取りは、質問の回数とは別に、5倍まで
    engine.error = voice.VoiceError("Azure answered 500")
    r = await speak(person)
    assert (r.status_code, r.json()["detail"]) == (503, "voice_failed")
    engine.error = None
    assert [(await speak(person)).status_code for _ in range(9)] == [200] * 8 + [429]
    assert (await speak(person, path="spoken")).status_code == 429
    assert (await ask_alone(person)).status_code == 200


@needs_database
@on
async def test_asking_hands_free(world):  # noqa: F811
    person = await world.user("作業者")
    engine = world.app.state.voice._engine = Engine("この看板を訳して")
    model = world.app.state.assistant._model = Model("PHOTO")
    before = [{"question": "これは？", "answer": "弁です。"}]

    async def say(**body):
        r = await speak(person, path="spoken", aloud=True, before=before, **body)
        assert r.status_code == 200
        return lines(r.text)

    assert await say() == [{"heard": "この看板を訳して"}, {"photo": True}, {"done": True}]
    asked = model.asked[0]
    assert (asked.image, asked.text, asked.before) == (
        None, "この看板を訳して", (("これは？", "弁です。"),))
    assert "PHOTO" in asked.instruction and not engine.said

    model.parts = ["IGNORE"]
    assert await say() == [{"heard": "この看板を訳して"}, {"ignored": True}, {"done": True}]

    model.parts = ["弁の一種です。"]
    result = await say()
    assert [next(iter(r)) for r in result] == ["heard", "text", "sound", "done"]

    engine.heard = "。"  # 雑音だけなら、AIに聞かない
    assert await say() == [{"heard": ""}, {"ignored": True}, {"done": True}]
    assert len(model.asked) == 3

    # 写真を添えた質問にも、それまでのやり取りを付けられる
    assert (await ask_alone(person, before=before)).status_code == 200
    assert (await ask_alone(person, before=before * 4)).status_code == 422
    assert model.asked[-1].before and model.asked[-1].image
    # 聞き取っただけでは、質問の回数に数えない
    assert [(await ask_alone(person)).status_code for _ in range(2)] == [200, 429]

    engine.error = voice.VoiceError("x")
    r = await speak(person, path="spoken")
    assert (r.status_code, r.json()["detail"]) == (503, "voice_failed")


@needs_database
@on
async def test_the_answer_is_read_aloud_only_when_asked(world):  # noqa: F811
    person = await world.user("作業者")
    engine = world.app.state.voice._engine = Engine()
    world.app.state.assistant._model = Model("The model number is ABC-1.")
    result = lines((await ask_alone(person, language="th", aloud=True)).text)
    assert [next(iter(r)) for r in result] == ["text", "sound", "done"]
    assert engine.said == [("The model number is ABC-1.", "th")]
    assert [next(iter(r)) for r in lines((await ask_alone(person)).text)] == ["text", "done"]


@needs_database
@on
async def test_only_thirty_seconds_are_accepted(world):  # noqa: F811
    person = await world.user("作業者")
    longest = b"\x00\x20" * (voice.MAX_SOUND_BYTES // 2)
    for path in ("voice", "spoken"):
        assert (await speak(person, longest, path)).status_code == 200
        assert (await speak(person, longest + b"\x00\x20" * 10, path)).status_code == 422
