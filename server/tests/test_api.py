"""PostgreSQLを使うテスト。TEST_DATABASE_URL に、空にしてよいデータベースを指定する。"""

import asyncio
import base64
import dataclasses
import hashlib
import json
import os

import httpx
import psycopg
import pytest
from livekit import api as lkapi

from api.config import Config
from api.livekit_gateway import LiveKitGateway
from api.main import create_app, sweep

DATABASE_URL = os.environ.get("TEST_DATABASE_URL")
pytestmark = pytest.mark.skipif(not DATABASE_URL, reason="TEST_DATABASE_URL がありません")

CONFIG = Config(database_url=DATABASE_URL or "", livekit_url="ws://livekit.test",
                livekit_api_url="http://livekit.test", livekit_api_key="devkey",
                livekit_api_secret="s" * 32, session_secret="x" * 32, access_code="open-sesame")


class FakeLiveKit(LiveKitGateway):
    """通信だけを置き換える。トークンと通知の署名確認は本物を使う。"""

    def __init__(self, config):
        super().__init__(config)
        self.present: dict[str, set[str]] = {}
        self.translators: list[str] = []
        self.dispatch_error = False

    async def create_room(self, room):
        self.present[room] = set()

    async def delete_room(self, room):
        self.present.pop(room, None)

    async def ensure_translator(self, room):
        if self.dispatch_error:
            raise RuntimeError("no worker")
        self.translators.append(room)

    async def rooms(self):
        return set(self.present)

    async def participants(self, room):
        return self.present[room]


class World:
    def __init__(self, app, livekit, client):
        self.app, self.livekit, self.client = app, livekit, client

    async def user(self, name):
        r = await self.client.post("/v1/sessions", json={"access_code": "open-sesame", "name": name})
        assert r.status_code == 200
        body = r.json()
        return Person(self, body["user_id"], {"authorization": f"Bearer {body['token']}"})

    async def notify(self, event, room, identity="", sid=""):
        body = json.dumps({"event": event, "room": {"name": room},
                           "participant": {"identity": identity, "sid": sid}})
        digest = base64.b64encode(hashlib.sha256(body.encode()).digest()).decode()
        token = lkapi.AccessToken("devkey", "s" * 32).with_sha256(digest).to_jwt()
        r = await self.client.post("/v1/livekit/webhook", content=body,
                                   headers={"authorization": token})
        assert r.status_code == 200


class Person:
    def __init__(self, world, id, headers):
        self.world, self.id, self.headers = world, id, headers

    async def post(self, path, **body):
        return await self.world.client.post(path, json=body, headers=self.headers)

    async def broadcast(self, language="ja", connect=True):
        r = await self.post("/v1/broadcasts", language=language)
        assert r.status_code == 201, r.text
        id = r.json()["broadcast_id"]
        if connect:
            await self.connect(id)
        return id

    async def connect(self, broadcast_id, sid="PA_1"):
        await self.world.notify("participant_joined", broadcast_id, self.id, sid)

    async def join(self, broadcast_id, language="en"):
        return await self.post(f"/v1/broadcasts/{broadcast_id}/join", language=language)

    async def list(self):
        r = await self.world.client.get("/v1/broadcasts", headers=self.headers)
        assert r.status_code == 200, r.text
        return r.json()


def make_world_factory():
    @pytest.fixture
    async def fixture(request):
        config = dataclasses.replace(CONFIG, **getattr(request, "param", {}))
        async with await psycopg.AsyncConnection.connect(DATABASE_URL, autocommit=True) as c:
            await c.execute("DROP TABLE IF EXISTS participants, broadcasts")
        livekit = FakeLiveKit(config)
        app = create_app(config, livekit)
        async with app.router.lifespan_context(app):
            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                yield World(app, livekit, client)
    return fixture


world = make_world_factory()


def claims(connection):
    return lkapi.TokenVerifier("devkey", "s" * 32).verify(connection["token"])


async def test_sign_in_is_required(world):
    r = await world.client.post("/v1/sessions", json={"access_code": "wrong", "name": "A"})
    assert r.status_code == 401
    assert (await world.client.get("/v1/broadcasts")).status_code == 401
    r = await world.client.get("/v1/broadcasts", headers={"authorization": "Bearer nonsense"})
    assert r.status_code == 401
    r = await world.client.post("/v1/sessions", json={"access_code": "open-sesame", "name": "  "})
    assert r.status_code == 422


async def test_supporter_cannot_send_camera(world):
    worker, supporter = await world.user("作業者"), await world.user("Supporter")
    r = await worker.post("/v1/broadcasts", language="ja")
    token = claims(r.json())
    assert r.json()["role"] == "broadcaster"
    assert token.video.can_publish_sources == ["camera", "microphone"]
    assert token.attributes == {"role": "broadcaster", "language": "ja"}

    broadcast = r.json()["broadcast_id"]
    await worker.connect(broadcast)
    r = await supporter.join(broadcast)
    token = claims(r.json())
    assert r.json()["role"] == "supporter"
    assert token.video.can_publish_sources == ["microphone"]
    assert token.video.room == broadcast
    assert world.livekit.translators == [broadcast]


async def test_list_shows_connected_broadcasts_and_busy_state(world):
    worker, a, b = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast(connect=False)
    assert await a.list() == []  # 配信者がまだ接続していない
    await worker.connect(broadcast)
    assert [(x["id"], x["language"], x["available"]) for x in await a.list()] == [
        (broadcast, "ja", True)]
    assert await worker.list() == []  # 自分の配信は出さない

    assert (await a.join(broadcast)).status_code == 200
    assert (await b.list())[0]["available"] is False
    assert (await a.list())[0]["available"] is True  # 本人は入り直せる
    r = await b.join(broadcast)
    assert (r.status_code, r.json()["detail"]) == (409, "broadcast_busy")

    await a.post(f"/v1/broadcasts/{broadcast}/leave")
    assert (await b.join(broadcast)).status_code == 200


async def test_only_one_of_many_simultaneous_supporters_gets_in(world):
    worker = await world.user("作業者")
    broadcast = await worker.broadcast()
    supporters = [await world.user(f"S{i}") for i in range(12)]
    codes = [r.status_code for r in await asyncio.gather(*(s.join(broadcast) for s in supporters))]
    assert sorted(codes) == [200] + [409] * 11


@pytest.mark.parametrize("world", [{"max_supporters": 2}], indirect=True)
async def test_limit_is_a_setting(world):
    worker = await world.user("作業者")
    broadcast = await worker.broadcast()
    supporters = [await world.user(f"S{i}") for i in range(4)]
    codes = [r.status_code for r in await asyncio.gather(*(s.join(broadcast) for s in supporters))]
    assert sorted(codes) == [200, 200, 409, 409]


async def test_late_leave_notice_of_an_old_connection_is_ignored(world):
    worker, a, b = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast()
    await a.join(broadcast)
    await a.connect(broadcast, "PA_old")
    assert (await a.join(broadcast)).status_code == 200  # 通信が切れて入り直す
    await a.connect(broadcast, "PA_new")
    await world.notify("participant_left", broadcast, a.id, "PA_old")
    assert (await b.join(broadcast)).status_code == 409
    await world.notify("participant_left", broadcast, a.id, "PA_new")
    assert (await b.join(broadcast)).status_code == 200


@pytest.mark.parametrize("world", [{"reserve_seconds": 1}], indirect=True)
async def test_unused_seat_is_released(world):
    worker, a, b = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast()
    await a.join(broadcast)
    assert (await b.join(broadcast)).status_code == 409
    await asyncio.sleep(1.1)
    assert (await b.join(broadcast)).status_code == 200


async def test_broadcaster_can_return_and_only_they_can_end(world):
    worker, a = await world.user("作業者"), await world.user("A")
    broadcast = await worker.broadcast()
    r = await worker.join(broadcast, "ja")
    assert r.json()["role"] == "broadcaster"
    await worker.connect(broadcast)

    await a.post(f"/v1/broadcasts/{broadcast}/end")
    assert len(await a.list()) == 1
    await worker.post(f"/v1/broadcasts/{broadcast}/end")
    assert await a.list() == []
    assert broadcast not in world.livekit.present
    assert (await a.join(broadcast)).status_code == 404


async def test_new_broadcast_replaces_the_old_one(world):
    worker, a = await world.user("作業者"), await world.user("A")
    old = await worker.broadcast()
    new = await worker.broadcast()
    assert [x["id"] for x in await a.list()] == [new]
    assert set(world.livekit.present) == {new}
    assert (await a.join(old)).status_code == 404


async def test_translator_failure_does_not_block_the_call(world):
    worker, a = await world.user("作業者"), await world.user("A")
    broadcast = await worker.broadcast()
    world.livekit.dispatch_error = True
    assert (await a.join(broadcast)).status_code == 200


async def test_webhook_needs_a_valid_signature(world):
    r = await world.client.post("/v1/livekit/webhook", content="{}",
                                headers={"authorization": "bad"})
    assert r.status_code == 401


async def test_sweep_calls_the_translator_again(world, monkeypatch):
    monkeypatch.setattr("api.main.SWEEP_SECONDS", 0)
    worker, a = await world.user("作業者"), await world.user("A")
    broadcast = await worker.broadcast()
    world.livekit.present[broadcast] = {worker.id}
    await sweep(world.app.state.store, world.livekit)
    assert world.livekit.translators == []  # 支援者がいない間は翻訳を動かさない
    await a.join(broadcast)
    await a.connect(broadcast, "PA_2")
    world.livekit.present[broadcast].add(a.id)
    world.livekit.translators.clear()
    await sweep(world.app.state.store, world.livekit)
    assert world.livekit.translators == [broadcast]


@pytest.mark.parametrize("world", [{"reconnect_seconds": 1}], indirect=True)
async def test_sweep_ends_broadcasts_when_notices_are_lost(world, monkeypatch):
    monkeypatch.setattr("api.main.SWEEP_SECONDS", 0)
    worker, other, a = [await world.user(n) for n in ("作業者", "作業者2", "A")]
    lost, alive = await worker.broadcast(), await other.broadcast()
    world.livekit.present[alive] = {other.id}
    store = world.app.state.store
    await sweep(store, world.livekit)
    assert [x["id"] for x in await a.list()] == [alive]  # 接続していない配信はすぐ一覧から消える
    await asyncio.sleep(1.1)
    await sweep(store, world.livekit)
    assert set(world.livekit.present) == {alive}
    assert (await a.join(lost)).status_code == 404
