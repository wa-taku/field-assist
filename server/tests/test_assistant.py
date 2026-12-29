"""映像の1枚についての質問。モデルにはつながず、通信だけを差し替える。"""

import base64
import dataclasses
import json
import logging

import pytest
from aiohttp import test_utils, web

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


async def collect(helper):
    question = assistant.Question(JPEG, "型番は？", "x")
    return lines("".join([line async for line in helper.answer("b_1", question)]))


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
            import asyncio
            await asyncio.sleep(10)
            yield "late"

    assert await collect(assistant.Assistant(FAKE, Stuck())) == [{"error": "assist_timeout"}]


def test_instruction():
    text = assistant.instruction("ja", "maintenance")
    assert "日本語で短く" in text and "electrical panels" in text
    assert "distribution board / 配电柜 = 配電盤" in text
    assert "英語で短く" in assistant.instruction("th", None)
    assert "訳して書く" in assistant.instruction("zh", None)


def test_settings():
    assert assist_config({}) is None and assist_config({"ASSIST_ENGINE": "off"}) is None
    assert assist_config({"ASSIST_ENGINE": "fake"}).engine == "fake"
    for bad in ({"ASSIST_ENGINE": "x"}, {"ASSIST_ENGINE": "gemini"}, {"ASSIST_ENGINE": "local"}):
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
    assert call["contents"][0].inline_data.data == JPEG


# ---- 窓口（PostgreSQLを使う） ----

on = pytest.mark.parametrize(
    "world", [{"assist": dataclasses.replace(FAKE, questions_per_call=2)}], indirect=True)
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

    worker, supporter = await member("p1"), await member("p2")
    broadcast = await worker.broadcast()
    assert (await supporter.join(broadcast)).json()["assist"] is False
    assert (await ask(supporter, broadcast)).status_code == 403
    await orgs.set_assist(company, True)
    assert (await supporter.join(broadcast)).json()["assist"] is True
    assert (await worker.join(broadcast)).json()["assist"] is False


@needs_database
@on
async def test_the_largest_photo_is_accepted(world):  # noqa: F811
    _, supporter, broadcast, _ = await call(world)
    world.app.state.assistant._model = Model("ABC-1")
    photo = JPEG + b"x" * (assistant.MAX_IMAGE_BYTES - len(JPEG))
    assert (await ask(supporter, broadcast, photo)).status_code == 200
