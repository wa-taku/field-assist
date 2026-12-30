"""映像の1枚についての質問。モデルにはつながず、通信だけを差し替える。"""

import asyncio
import base64
import dataclasses
import json
import logging

import pytest
from aiohttp import test_utils, web

from agent import languages
from api import assistant
from api.config import AssistConfig, assist_config
from tests import test_api
from tests.test_api import CONFIG, World, world  # noqa: F401

JPEG = b"\xff\xd8\xff" + b"photo"
FAKE = AssistConfig()


class Model:
    name = "test"

    def __init__(self, *parts, error=None):
        self.parts, self.error, self.asked = parts, error, []

    async def answer(self, question):
        self.asked.append(question)
        for part in self.parts:
            yield part
        if self.error:
            raise self.error

    async def aclose(self):
        pass


def lines(text):
    return [json.loads(line) for line in text.splitlines()]


async def collect(helper, image=JPEG, before=()):
    question = assistant.Question(image, "型番は？", "x", before)
    return lines("".join([line async for line in helper.answer(question, "b_1")]))


async def test_contents_never_reach_the_log(caplog):
    caplog.set_level(logging.INFO)
    helper = assistant.Assistant(FAKE, Model("ABC", "-1"))
    assert await collect(helper) == [{"text": "ABC"}, {"text": "-1"}, {"done": True}]
    for error in (RuntimeError("型番は？"), assistant.AssistError("stopped")):
        helper = assistant.Assistant(FAKE, Model("ABC", error=error))
        assert (await collect(helper))[-1] == {"error": "assist_failed"}
    assert (await collect(assistant.Assistant(FAKE, Model())))[-1] == {"error": "assist_failed"}
    assert "ABC" not in caplog.text and "型番" not in caplog.text
    assert "RuntimeError" in caplog.text and "answered" in caplog.text


async def test_a_model_that_never_answers_is_given_up(monkeypatch):
    monkeypatch.setattr(assistant, "FIRST_SECONDS", 0.05)

    class Stuck(Model):
        async def answer(self, question):
            await asyncio.sleep(10)
            yield "late"

    assert await collect(assistant.Assistant(FAKE, Stuck())) == [{"error": "assist_timeout"}]


def test_instruction():
    text = assistant.instruction("ja", "maintenance")
    assert "日本語で短く" in text and "electrical panels" in text
    assert "distribution board / 配电柜 = 配電盤" in text
    assert "日本語に訳して答える" in text and "英語に訳して答える" in assistant.instruction("en", None)
    for photo in (True, False):  # 話す言語で答える。2通りの文字で書く言語があるので、文字も示す
        assert "タイ語（ไทย）で短く" in assistant.instruction("th", None, photo)
        assert "セルビア語（Српски）で短く" in assistant.instruction("sr", None, photo)
        assert all(assistant.instruction(code, "maintenance", photo) for code in languages.CODES)
    # 決まった言い方を日本語で示すと、そこだけ日本語で答えることがある
    assert "「読めません」と最初に書き" in text and "日本語では書かない" not in text
    for photo in (True, False):
        other = assistant.instruction("vi", None, photo)
        assert "ません」" not in other and "判断できないと最初に書き" in other
        assert other.endswith("ベトナム語（Tiếng Việt）だけで書く。日本語では書かない。")


def test_settings():
    assert assist_config({}) is None and assist_config({"ASSIST_ENGINE": "off"}) is None
    assert assist_config({"ASSIST_ENGINE": "fake"}).engine == "fake"
    azure = {"ASSIST_ENGINE": "azure", "ASSIST_URL": "https://x.openai.azure.com/openai/v1/"}
    config = assist_config(azure | {"ASSIST_TOKEN": "t-1"})
    assert (config.model, config.url) == ("gpt-6-luna", "https://x.openai.azure.com/openai/v1")
    assert "t-1" not in repr(config)
    for bad in ({"ASSIST_ENGINE": "x"}, {"ASSIST_ENGINE": "gemini"}, {"ASSIST_ENGINE": "local"},
                azure, azure | {"ASSIST_URL": "http://x", "ASSIST_TOKEN": "t-1"}):
        with pytest.raises(RuntimeError):
            assist_config(bad)


@pytest.mark.parametrize("reason", ["stop", "length"])
async def test_local_model(reason):
    sent = {}

    async def reply(request):
        sent.update(await request.json())
        response = web.StreamResponse()
        await response.prepare(request)
        for body in ({"choices": [{"delta": {"content": "20"}}]},
                     {"choices": [{"delta": {"content": "0V"}, "finish_reason": reason}]},
                     {"choices": [], "usage": {}}):
            await response.write(f"data: {json.dumps(body)}\n\n".encode())
        await response.write(b"data: [DONE]\n\n")
        return response

    app = web.Application()
    app.router.add_post("/v1/chat/completions", reply)
    async with test_utils.TestServer(app) as server:
        config = AssistConfig(engine="local", model="gemma4:e4b", url=str(server.make_url("/v1")))
        result = await collect(assistant.Assistant(config))
    assert result[:2] == [{"text": "20"}, {"text": "0V"}]
    assert result[-1] == ({"done": True} if reason == "stop" else {"error": "assist_failed"})
    assert sent["messages"][1]["content"][0]["image_url"]["url"].startswith("data:image/jpeg")


def test_earlier_turns_are_sent_as_a_conversation():
    question = assistant.Question(None, "もう一度", "指示", (("これは？", "弁です。"),))
    assert assistant._messages(question) == [
        {"role": "system", "content": "指示"}, {"role": "user", "content": "これは？"},
        {"role": "assistant", "content": "弁です。"}, {"role": "user", "content": "もう一度"}]


async def azure(monkeypatch, reply):
    """Azureの代わりに reply が答える。トークンは、サーバーのIDでもらう。"""
    seen = []

    async def token(request):
        seen.append(dict(request.query))
        return web.json_response({"access_token": "t-1"})

    async def answer(request):
        seen.append((request.headers["authorization"], await request.json()))
        return reply()

    app = web.Application()
    app.router.add_get("/token", token)
    app.router.add_post("/openai/v1/chat/completions", answer)
    async with test_utils.TestServer(app) as server:
        monkeypatch.setenv("IDENTITY_ENDPOINT", str(server.make_url("/token")))
        monkeypatch.setenv("IDENTITY_HEADER", "h-1")
        config = AssistConfig(engine="azure", model="gpt-6-luna", client_id="client-1",
                              url=str(server.make_url("/openai/v1")))
        return await collect(assistant.Assistant(config)), seen


@pytest.mark.parametrize("reason", ["stop", "length", "content_filter"])
async def test_azure(monkeypatch, reason):
    events = ({"choices": [], "prompt_filter_results": []},
              {"choices": [{"delta": {"content": "200V"}, "finish_reason": None}]},
              {"choices": [{"delta": {}, "finish_reason": reason}]})
    result, (identity, (authorization, body)) = await azure(monkeypatch, lambda: web.Response(
        text="".join(f"data: {json.dumps(e)}\n\n" for e in events) + "data: [DONE]\n\n"))
    assert result == [{"text": "200V"},
                      {"done": True} if reason == "stop" else {"error": "assist_failed"}]
    assert (identity["resource"], identity["client_id"]) == ("https://ai.azure.com", "client-1")
    assert (authorization, body["model"]) == ("Bearer t-1", "gpt-6-luna")
    image = body["messages"][1]["content"][0]["image_url"]
    assert image["detail"] == "high" and image["url"].startswith("data:image/jpeg")


async def test_azure_is_asked_to_keep_nothing(monkeypatch):
    _, (_, (_, body)) = await azure(monkeypatch, lambda: web.Response(text=""))
    assert body["store"] is False
    assert body["prompt_cache_options"] == {"mode": "explicit"}
    assert "prompt_cache_breakpoint" not in json.dumps(body["messages"])


async def test_azure_refusal_is_logged_without_the_question(monkeypatch, caplog):
    for code, logged in (("content_filter", "Azure answered 400 content_filter"),
                         ("型番は？", "Azure answered 400 (")):
        result, _ = await azure(monkeypatch, lambda: web.json_response(
            {"error": {"code": code, "message": "型番は？"}}, status=400))
        assert result == [{"error": "assist_failed"}]
        assert logged in caplog.text and "型番" not in caplog.text


@pytest.mark.parametrize("reason", ["STOP", "MAX_TOKENS"])
async def test_gemini(reason):
    from google.genai import types
    model = assistant.GeminiModel(AssistConfig(engine="gemini", project="p"))
    call = {}

    async def stream(**kw):
        call.update(kw)

        async def chunks():
            for part in (types.Part(text="考え中", thought=True), types.Part(text="200V")):
                yield types.GenerateContentResponse(candidates=[types.Candidate(
                    content=types.Content(role="model", parts=[part]), finish_reason=reason)])
        return chunks()

    class Client:
        class aio:
            class models:
                generate_content_stream = staticmethod(stream)

    model.__dict__["_client"] = Client
    result = await collect(assistant.Assistant(FAKE, model))
    assert result == [{"text": "200V"},
                      {"done": True} if reason == "STOP" else {"error": "assist_failed"}]
    assert call["model"] == "gemini-4-hydrogen"
    assert call["contents"][0].parts[0].inline_data.data == JPEG

    await collect(assistant.Assistant(FAKE, model), None, (("これは？", "弁です。"),))
    assert [(c.role, [p.text for p in c.parts]) for c in call["contents"]] == [
        ("user", ["これは？"]), ("model", ["弁です。"]), ("user", ["型番は？"])]


@pytest.mark.parametrize("parts, expected", [
    (["PHOTO"], [{"photo": True}]),
    (["PH", "OTO", "\n"], [{"photo": True}]),
    (["**PHOTO**\n写真を撮ります"], [{"photo": True}]),
    (["「IGNORE」"], [{"ignored": True}]),
    (["ignore", "."], [{"ignored": True}]),
    (["ボルトを", "回します。"], [{"text": "ボルトを"}, {"text": "回します。"}]),
    (["I", "t turns bolts."], [{"text": "It turns bolts."}]),
    (["Photo", "graphs help."], [{"text": "Photographs help."}]),
    (["ANS", "WER", " ボルトを", "回します。"], [{"text": "ボルトを"}, {"text": "回します。"}]),
    (["ANSWER：「止」は、", "止める意味です。"], [{"text": "「止」は、"}, {"text": "止める意味です。"}]),
    (["Answer", "s vary."], [{"text": "Answers vary."}]),
    (["Ph"], [{"text": "Ph"}])])
async def test_deciding_whether_a_photo_is_needed(parts, expected):
    helper = assistant.Assistant(FAKE, Model(*parts))
    assert await collect(helper, None) == [*expected, {"done": True}]
    # 写真を渡した後は、同じ言葉でも答えとして扱う
    assert await collect(helper) == [*({"text": p} for p in parts), {"done": True}]


async def test_nothing_decided_is_a_failure():
    assert await collect(assistant.Assistant(FAKE, Model("\n")), None) == [
        {"error": "assist_failed"}]


# ---- 窓口（PostgreSQLを使う） ----

on = pytest.mark.parametrize(
    "world", [{"assist": dataclasses.replace(FAKE, questions_per_call=2, questions_per_day=2)}],
    indirect=True)
needs_database = test_api.pytestmark


async def ask(person, broadcast, image=JPEG, question="型番は？"):
    return await person.post(f"/v1/broadcasts/{broadcast}/questions",
                             image=base64.b64encode(image).decode(), question=question)


async def call(world: World):  # noqa: F811
    world.livekit.told = []

    async def tell(room, user_id, topic):
        world.livekit.told.append((room, user_id, topic))

    world.livekit.tell = tell
    worker, supporter = await world.user("作業者"), await world.user("Supporter")
    broadcast = await worker.broadcast()
    joined = await supporter.join(broadcast, "ja")
    await supporter.connect(broadcast, "PA_2")
    return worker, supporter, broadcast, joined.json()


@needs_database
async def test_it_is_off_unless_the_server_turns_it_on(world):  # noqa: F811
    _, supporter, broadcast, joined = await call(world)
    assert joined["assist"] is False
    r = await ask(supporter, broadcast)
    assert (r.status_code, r.json()["detail"]) == (403, "assist_unavailable")
    assert world.livekit.told == []


@needs_database
@on
async def test_supporter_asks_and_the_worker_is_told(world):  # noqa: F811
    worker, supporter, broadcast, joined = await call(world)
    assert joined["assist"] is True
    model = world.app.state.assistant._model = Model("ABC-1")
    r = await ask(supporter, broadcast)
    assert lines(r.text) == [{"text": "ABC-1"}, {"done": True}]
    assert (model.asked[0].image, model.asked[0].text) == (JPEG, "型番は？")
    assert "日本語で短く" in model.asked[0].instruction
    assert world.livekit.told == [(broadcast, worker.id, "assist")]

    # 写真でないもの、作業者、通話の外の人は、回数に数えずに断る
    assert (await ask(supporter, broadcast, b"<html>")).status_code == 422
    assert (await ask(supporter, broadcast, b"\xff\xd8\xff" + b"x" * 1_500_001)).status_code == 422
    assert (await ask(worker, broadcast)).status_code == 404
    assert (await ask(await world.user("Other"), broadcast)).status_code == 404

    assert (await ask(supporter, broadcast)).status_code == 200
    r = await ask(supporter, broadcast)
    assert (r.status_code, r.json()["detail"]) == (429, "assist_limit")
    await supporter.post(f"/v1/broadcasts/{broadcast}/leave")
    assert (await ask(supporter, broadcast)).status_code == 404
    assert len(model.asked) == 2


@needs_database
@on
async def test_nothing_is_sent_when_the_worker_cannot_be_told(world):  # noqa: F811
    _, supporter, broadcast, _ = await call(world)
    model = world.app.state.assistant._model = Model("ABC-1")

    async def tell(*_):
        raise RuntimeError("livekit is down")

    world.livekit.tell = tell
    assert (await ask(supporter, broadcast)).status_code == 503
    assert model.asked == []


@needs_database
@pytest.mark.parametrize("world", [{"assist": FAKE, "entra": test_api.ENTRA, "access_code": None,
                                    "session_secret": ""}], indirect=True)
async def test_only_companies_that_agreed_can_use_it(world):  # noqa: F811
    orgs = world.app.state.organizations
    company, invite = await orgs.create("A社")

    async def member(oid):
        headers = {"authorization": f"Bearer {test_api.entra_token(oid)}"}
        id = (await world.client.get("/v1/me", headers=headers)).json()["user_id"]
        person = test_api.Person(world, id, headers)
        assert (await person.post("/v1/organization", invite=invite, name=oid)).status_code == 204
        return person

    async def may_ask_alone(person):
        me = (await world.client.get("/v1/me", headers=person.headers)).json()
        return me["assist"], (await ask_alone(person)).status_code

    worker, supporter = await member("p1"), await member("p2")
    assert await may_ask_alone(worker) == (False, 403)
    broadcast = await worker.broadcast()
    assert (await supporter.join(broadcast)).json()["assist"] is False
    assert (await ask(supporter, broadcast)).status_code == 403
    await orgs.set_assist(company, True)
    assert (await supporter.join(broadcast)).json()["assist"] is True
    assert (await worker.join(broadcast)).json()["assist"] is False
    assert await may_ask_alone(worker) == (True, 200)


@needs_database
@on
async def test_the_largest_photo_is_accepted(world):  # noqa: F811
    _, supporter, broadcast, _ = await call(world)
    world.app.state.assistant._model = Model("ABC-1")
    photo = JPEG + b"x" * (assistant.MAX_IMAGE_BYTES - len(JPEG))
    assert (await ask(supporter, broadcast, photo)).status_code == 200


# ---- 通話をせずに、1人で聞く ----

async def ask_alone(person, image=JPEG, **body):
    return await person.post("/v1/questions", image=base64.b64encode(image).decode(),
                             **{"question": "型番は？", "language": "ja"} | body)


@needs_database
async def test_asking_alone_is_off_unless_the_server_turns_it_on(world):  # noqa: F811
    person = await world.user("作業者")
    assert (await world.client.get("/v1/me", headers=person.headers)).json()["assist"] is False
    r = await ask_alone(person)
    assert (r.status_code, r.json()["detail"]) == (403, "assist_unavailable")


@needs_database
@on
async def test_asking_alone(world):  # noqa: F811
    world.livekit.told = []
    person = await world.user("作業者")
    assert (await world.client.get("/v1/me", headers=person.headers)).json()["assist"] is True
    model = world.app.state.assistant._model = Model("ABC-1")
    r = await ask_alone(person, scene="maintenance")
    assert lines(r.text) == [{"text": "ABC-1"}, {"done": True}]
    assert (model.asked[0].image, model.asked[0].text) == (JPEG, "型番は？")
    assert "日本語で短く" in model.asked[0].instruction
    assert "electrical panels" in model.asked[0].instruction

    # 送れないものは、回数に数えずに断る
    assert (await ask_alone(person, b"<html>")).status_code == 422
    assert (await ask_alone(person, question=" ")).status_code == 422
    assert (await ask_alone(person, language="xx")).status_code == 422
    assert (await world.client.post("/v1/questions", json={})).status_code == 401

    # サーバーから消えた場面は、選んでいないことにする
    assert (await ask_alone(person, scene="gone", language="en")).status_code == 200
    assert "英語で短く" in model.asked[1].instruction
    r = await ask_alone(person)
    assert (r.status_code, r.json()["detail"]) == (429, "assist_limit")

    # ほかの人の回数とは別に数え、日が変わると、また聞ける
    assert (await ask_alone(await world.user("Other"))).status_code == 200
    await world.sql("UPDATE solo_questions SET day = day - 1 WHERE user_id = %s", person.id)
    assert [(await ask_alone(person)).status_code for _ in range(3)] == [200, 200, 429]


@needs_database
@on
async def test_the_daily_limit_holds_when_asked_at_the_same_time(world):  # noqa: F811
    person = await world.user("作業者")
    world.app.state.assistant._model = Model("ABC-1")
    replies = await asyncio.gather(*[ask_alone(person) for _ in range(8)])
    assert sorted(r.status_code for r in replies) == [200] * 2 + [429] * 6
