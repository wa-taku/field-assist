"""PostgreSQLを使うテスト。TEST_DATABASE_URL に、空にしてよいデータベースを指定する。"""

import asyncio
import base64
import contextlib
import dataclasses
import hashlib
import json
import os
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import aiohttp
import httpx
import jwt
import psycopg
import pytest
from aiohttp import test_utils, web
from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi import HTTPException
from livekit import api as lkapi

from agent.archive import authorization
from api import auth, jobs, recorder, summarizer
from api.auth import EntraVerifier
from api.config import Config, EntraConfig, StorageConfig
from api.limits import FailureLimit
from api.livekit_gateway import LiveKitGateway
from api.main import create_app, sweep
from api.storage import Storage
from api.store import Store, open_pool

DATABASE_URL = os.environ.get("TEST_DATABASE_URL")
pytestmark = pytest.mark.skipif(not DATABASE_URL, reason="TEST_DATABASE_URL がありません")

CONFIG = Config(database_url=DATABASE_URL or "", livekit_url="ws://livekit.test",
                livekit_api_url="http://livekit.test", livekit_api_key="devkey",
                livekit_api_secret="s" * 32, session_secret="x" * 32, access_code="open-sesame",
                storage=StorageConfig(account="assist", key="a2V5"), settle_seconds=0,
                report_wait_seconds=0)


class FakeLiveKit(LiveKitGateway):
    """通信だけを置き換える。トークンと通知の署名確認は本物を使う。"""

    def __init__(self, config):
        super().__init__(config)
        self.present: dict[str, dict[str, str]] = {}  # ルームにいる人と、接続のID
        self.translators: list[str] = []
        self.keep_captions = None
        self.dispatch_error = False
        self.broken: set[str] = set()  # 様子を聞いても、答えが返らない通話

    async def create_room(self, room):
        self.present[room] = {}

    async def delete_room(self, room):
        self.present.pop(room, None)

    async def remove(self, room, user_id):
        self.present[room].pop(user_id, None)

    async def ensure_translator(self, room, keep_captions):
        if self.dispatch_error:
            raise RuntimeError("no worker")
        self.translators.append(room)
        self.keep_captions = keep_captions

    async def rooms(self):
        return set(self.present)

    async def participants(self, room):
        if room in self.broken:
            raise TimeoutError
        return self.present[room]


class FakeStorage(Storage):
    """通信だけを置き換える。再生用のURLの署名は本物を使う。"""

    def __init__(self, config):
        super().__init__(config)
        self.deleted, self.error, self.unreachable = [], False, False

    async def prepare(self):
        if self.unreachable:
            await asyncio.Event().wait()

    async def delete_all(self, prefix):
        if self.error:
            raise RuntimeError("storage is down")
        self.deleted.append(prefix)


class FakeJob:
    def __init__(self):
        self.started = 0

    async def start(self):
        self.started += 1


class ScriptedModel(summarizer.FakeModel):
    """通信だけを置き換える。受け取った通話を残し、途中で何かを起こせる。"""

    def __init__(self):
        self.calls, self.error, self.meanwhile = [], None, None

    async def answer(self, call):
        self.calls.append(call)
        if self.meanwhile:
            await self.meanwhile()
        if self.error:
            raise self.error
        return await super().answer(call)


class World:
    def __init__(self, app, livekit, client, storage):
        self.app, self.livekit, self.client, self.storage = app, livekit, client, storage

    async def worker(self, path, secret="s" * 32, aud="recorder", **body):
        """録画係からの要求。"""
        return await self.client.post(f"/v1/internal/recordings/{path}", json=body, headers=(
            authorization(secret, "recorder", aud)))

    async def claim(self):
        r = await self.worker("claim")
        assert r.status_code in (200, 204), r.text
        return r.json() if r.status_code == 200 else None

    async def report(self, work, state="recording", seconds=65.0, size=1000):
        r = await self.worker(work["id"], state=state, seconds=seconds, bytes=size)
        assert r.status_code == 200, r.text
        await self.app.state.recorder.idle()
        return r.json()["go_on"]

    async def recordings(self, broadcast):
        rows = await (await self.sql("SELECT state FROM recordings WHERE broadcast_id = %s "
                                     "ORDER BY started_at", broadcast)).fetchall()
        return [state for state, in rows]

    async def sweep(self):
        state = self.app.state
        await sweep(state.store, self.livekit, state.recorder)

    async def sql(self, query, *args):
        async with await psycopg.AsyncConnection.connect(DATABASE_URL, autocommit=True) as c:
            return await c.execute(query, args)

    async def user(self, name):
        r = await self.client.post("/v1/sessions", json={"access_code": "open-sesame", "name": name})
        assert r.status_code == 200
        body = r.json()
        return Person(self, body["user_id"], {"authorization": f"Bearer {body['token']}"})

    async def notify(self, event, room, identity="", sid=""):
        people = self.livekit.present.get(room, {})
        if event == "participant_joined":
            people[identity] = sid
        elif people.get(identity) == sid:
            del people[identity]
        body = json.dumps({"event": event, "room": {"name": room},
                           "participant": {"identity": identity, "sid": sid}})
        digest = base64.b64encode(hashlib.sha256(body.encode()).digest()).decode()
        token = lkapi.AccessToken("devkey", "s" * 32).with_sha256(digest).to_jwt()
        r = await self.client.post("/v1/livekit/webhook", content=body,
                                   headers={"authorization": token})
        assert r.status_code == 200
        await self.app.state.recorder.idle()


class Person:
    def __init__(self, world, id, headers):
        self.world, self.id, self.headers = world, id, headers

    async def post(self, path, **body):
        return await self.world.client.post(path, json=body, headers=self.headers)

    async def request(self, method, path, **body):
        return await self.world.client.request(method, path, json=body or None,
                                               headers=self.headers)

    async def history(self):
        r = await self.request("GET", "/v1/history")
        assert r.status_code == 200, r.text
        return r.json()

    async def broadcast(self, language="ja", connect=True, **options):
        r = await self.post("/v1/broadcasts", language=language, **options)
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


@pytest.fixture
async def world(request):
    config = dataclasses.replace(CONFIG, **getattr(request, "param", {}))
    async with await psycopg.AsyncConnection.connect(DATABASE_URL, autocommit=True) as c:
        await c.execute("DROP TABLE IF EXISTS reports, captions, recordings, participants, broadcasts, "
                        "members, organizations")
    livekit = FakeLiveKit(config)
    storage = FakeStorage(config.storage) if config.storage else None
    app = create_app(config, livekit, storage,
                     EntraVerifier(config.entra, fetch_entra) if config.entra else None,
                     summarizer=ScriptedModel())
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            yield World(app, livekit, client, storage)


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


BROKEN = ("\x00", "a\x00b", "\ud800", "\u200b", "é", [], {}, 10**30, float("nan"), float("inf"), -1)


async def test_broken_input_is_refused_without_a_server_error(world):
    """どの項目に何が入っていても、断るか、受け付けるかのどちらかにする（500にしない）。"""
    worker = await world.user("作業者")
    broadcast = await worker.broadcast(keep_captions=True)
    photo = base64.b64encode(b"\xff\xd8\xff").decode()
    caption = {"id": "c1", "speaker": "u", "source_language": "ja", "language": "en", "source": "s",
               "translation": "t", "terms": [{"source": "s", "target": "t"}], "spoken_at": 1.0}
    agent = authorization("s" * 32, broadcast, "captions")
    recorder = authorization("s" * 32, "recorder", "recorder")

    async def send(method, path, body, headers=worker.headers):
        r = await world.client.request(method, path, content=json.dumps(body).encode(),
                                       headers=headers | {"content-type": "application/json"})
        assert r.status_code < 500, (path, body)
        return r

    for method, path, body in (
            ("POST", "/v1/sessions", {"access_code": "open-sesame", "name": "名"}),
            ("POST", "/v1/broadcasts", {"language": "ja", "portrait": True, "recording_days": 1,
                                        "scene": "construction", "topic": "点検"}),
            ("POST", f"/v1/broadcasts/{broadcast}/join", {"language": "en"}),
            ("PATCH", f"/v1/history/{broadcast}", {"captions_days": 1}),
            ("POST", f"/v1/broadcasts/{broadcast}/questions", {"image": photo, "question": "何？"})):
        for name in body:
            for value in BROKEN:
                if (name, value) != ("access_code", "é"):
                    await send(method, path, body | {name: value})
    for name in caption:
        for value in BROKEN:
            await send("POST", f"/v1/internal/broadcasts/{broadcast}/captions",
                       [caption | {name: value}], agent)
    for name in ("seconds", "bytes"):
        for value in BROKEN:
            await send("POST", "/v1/internal/recordings/rec_x",
                       {"state": "recording", "seconds": 1, "bytes": 1} | {name: value}, recorder)
    for id in ("%00", "a%00b", "%ED%A0%80", "x" * 3000, "..%2F.."):
        for method, path in (("POST", "/v1/broadcasts/{}/end"), ("POST", "/v1/broadcasts/{}/leave"),
                             ("GET", "/v1/history/{}"), ("DELETE", "/v1/history/{}")):
            r = await world.client.request(method, path.format(id), headers=worker.headers)
            assert r.status_code in (404, 422), (path, id)

    r = await send("POST", "/v1/broadcasts", {"language": "秘密の言葉"})
    assert r.json() == {"detail": "invalid_request", "errors": [
        {"where": ["body", "language"], "type": "literal_error"}]}  # 送られた値は返さない


async def test_characters_that_cannot_be_shown_or_stored_are_removed(world):
    async def signed_in(name):
        r = await world.client.post("/v1/sessions", json={"access_code": "open-sesame", "name": name})
        return r.json()["name"] if r.status_code == 200 else r.status_code

    assert await signed_in(" 田中\x00\n太郎 ") == "田中太郎"
    assert await signed_in("\u202e者業作") == "者業作"  # 周りの文字まで逆さに出さない
    assert await signed_in("👩\u200d🏭 Ana") == "👩\u200d🏭 Ana"
    assert await signed_in("می\u200cخواهم") == "می\u200cخواهم"  # ペルシャ語のつづりに要る
    for blank in ("", " ", "\x00", "\u200b\u200d", "\u202e"):
        assert await signed_in(blank) == 422

    worker = await world.user("作業者")
    broadcast = await worker.broadcast(keep_captions=True, topic="配電盤\x00の点検\n2階")
    r = await world.client.get(f"/v1/internal/broadcasts/{broadcast}/context",
                               headers=authorization("s" * 32, broadcast, "context"))
    assert r.json()["topic"] == "配電盤の点検\n2階"
    caption = {"id": "c1", "speaker": worker.id, "source_language": "ja", "language": "en",
               "source": "開け\x00て", "translation": "Open\x00",
               "terms": [{"source": "弁\x00", "target": "valve"}], "spoken_at": 1.0}
    r = await world.client.post(f"/v1/internal/broadcasts/{broadcast}/captions", json=[caption],
                                headers=authorization("s" * 32, broadcast, "captions"))
    assert r.status_code == 204
    await worker.request("POST", f"/v1/broadcasts/{broadcast}/end")
    [saved] = (await worker.request("GET", f"/v1/history/{broadcast}")).json()["captions"]
    assert (saved["source"], saved["translation"], saved["terms"]) == (
        "開けて", "Open", [{"source": "弁", "target": "valve"}])


@pytest.mark.parametrize("error", [TimeoutError(), aiohttp.ClientConnectionError(),
                                   lkapi.TwirpError("unavailable", "", status=503)])
async def test_livekit_outage_is_told_apart_from_our_own_failures(world, monkeypatch, error):
    async def fail(room):
        raise error

    worker, supporter = await world.user("作業者"), await world.user("支援者")
    monkeypatch.setattr(world.livekit, "create_room", fail)
    r = await worker.post("/v1/broadcasts", language="ja")
    assert (r.status_code, r.json()) == (503, {"detail": "server_unavailable"})
    monkeypatch.undo()

    broadcast = await worker.broadcast()  # 始められなかった配信は残らず、やり直せる
    assert [b["id"] for b in await supporter.list()] == [broadcast]
    monkeypatch.setattr(world.livekit, "delete_room", fail)
    r = await worker.request("POST", f"/v1/broadcasts/{broadcast}/end")
    assert r.status_code == 204  # 配信は終わっている。ルームは、後で見回りが閉じる
    assert await supporter.list() == []
    monkeypatch.undo()
    assert broadcast in world.livekit.present
    await world.sweep()
    assert broadcast not in world.livekit.present


async def test_database_outage_ends_soon_after_the_database_returns(world):
    """止まっていた時間に応じて延びる、つなぎ直しの待ち時間を引きずらない。"""
    worker = await world.user("作業者")
    seen = []

    async def relay(reader, writer):
        if broken:
            return writer.transport.abort()
        seen.append(writer)
        there, back = await asyncio.open_connection(url.hostname, url.port or 5432)

        async def copy(source, target):
            with contextlib.suppress(OSError):
                while data := await source.read(65536):
                    target.write(data)
            target.close()
        await asyncio.gather(copy(reader, back), copy(there, writer))

    broken, url = False, urlsplit(DATABASE_URL)
    async with await asyncio.start_server(relay, "127.0.0.1", 0) as server:
        port = server.sockets[0].getsockname()[1]
        address = url._replace(netloc=url.netloc.rpartition("@")[0] + f"@127.0.0.1:{port}").geturl()
        pool = await open_pool(address)
        world.app.state.store = Store(CONFIG, pool)
        assert await worker.list() == []
        broken = True
        for writer in seen:
            writer.transport.abort()
        r = await worker.request("GET", "/v1/broadcasts")
        assert (r.status_code, r.json()) == (503, {"detail": "server_unavailable"})
        assert (await world.client.get("/healthz")).status_code == 200
        await asyncio.sleep(4)
        broken = False
        async with asyncio.timeout(4):
            while (await worker.request("GET", "/v1/broadcasts")).status_code != 200:
                await asyncio.sleep(0.1)
        await pool.close()


async def test_wrong_codes_are_refused_for_a_while(world):
    async def sign_in(code, address):
        r = await world.client.post("/v1/sessions", json={"access_code": code, "name": "A"},
                                    headers={"x-forwarded-for": address})
        return r.status_code

    # 左側は送り主が自由に書けるので、変えても別の人とは数えない
    codes = [await sign_in("wrong", f"192.0.2.{i}, 203.0.113.1") for i in range(11)]
    assert codes == [401] * 10 + [429]
    assert await sign_in("open-sesame", "203.0.113.1") == 429
    assert await sign_in("open-sesame", "203.0.113.2") == 200  # ほかの人は入れる


def test_failures_are_forgotten_after_a_while():
    now = 0
    limit = FailureLimit(failures=2, seconds=60, clock=lambda: now)
    for _ in range(2):
        limit.check("a")
        limit.failed("a")
    with pytest.raises(HTTPException) as e:
        limit.check("a")
    assert (e.value.status_code, e.value.headers) == (429, {"retry-after": "60"})
    now = 60
    limit.check("a")
    limit.failed("a")
    limit.check("a")


async def test_too_large_requests_are_refused_before_reading_them(world):
    sent = 0

    async def endless():
        nonlocal sent
        while True:
            sent += 1
            yield b"x" * 16 * 1024

    for path in ("/v1/sessions", "/v1/livekit/webhook", "/v1/internal/recordings/x",
                 "/v1/internal/broadcasts/x/captions"):
        r = await world.client.post(path, content=b"x" * (64 * 1024 + 1))
        assert (r.status_code, r.json()["detail"]) == (413, "too_large"), path
        sent = 0
        r = await world.client.post(path, content=endless())  # 長さを示さずに送り続ける
        assert (r.status_code, sent) == (413, 5), path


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


async def calls(world, count):
    """日本語の配信と、英語の支援者の組。"""
    pairs = []
    for i in range(count):
        worker, supporter = await world.user(f"作業者{i}"), await world.user(f"S{i}")
        pairs.append((await worker.broadcast(), worker, supporter))
    return pairs


@pytest.mark.parametrize("world", [{"max_translated_calls": 2}], indirect=True)
async def test_translated_calls_never_exceed_the_limit(world, monkeypatch):
    count = Store._translated_calls

    async def slowly(self, c):
        """数えてから席を取るまでに、ほかの人が割り込めるだけの間を空ける。"""
        result = await count(self, c)
        await asyncio.sleep(0.1)
        return result

    pairs = await calls(world, 8)
    monkeypatch.setattr(Store, "_translated_calls", slowly)
    results = await asyncio.gather(*(s.join(b) for b, _, s in pairs))
    assert sorted(r.status_code for r in results) == [200, 200] + [409] * 6
    assert {r.json()["detail"] for r in results if r.status_code == 409} == {"translation_full"}


@pytest.mark.parametrize("world", [{"gemini_connections": 12}], indirect=True)
async def test_agents_are_told_when_connections_run_short(world):
    async def ask(room, aud="connections"):
        r = await world.client.get(f"/v1/internal/broadcasts/{first}/connections",
                                   headers=authorization("s" * 32, room, aud))
        return r.json()["roomy"] if r.status_code == 200 else r.status_code

    (first, _, a), (second, _, b), (third, _, c), (local, _, d) = await calls(world, 4)
    await a.join(first)
    await b.join(second)
    await d.join(local, "ja")  # 同じ言語の通話は、Geminiを使わない
    assert await ask(first) is True
    await c.join(third)
    assert await ask(first) is False
    await c.post(f"/v1/broadcasts/{third}/leave")
    assert await ask(first) is True
    assert (await ask("b_other"), await ask(first, "context")) == (403, 401)


async def test_there_is_always_room_without_a_limit(world):
    [(first, _, a)] = await calls(world, 1)
    await a.join(first)
    r = await world.client.get(f"/v1/internal/broadcasts/{first}/connections",
                               headers=authorization("s" * 32, first, "connections"))
    assert r.json() == {"roomy": True}


@pytest.mark.parametrize("world", [{"max_translated_calls": 1}], indirect=True)
async def test_same_language_calls_are_not_limited(world):
    (first, _, a), (second, _, b), (third, _, _) = await calls(world, 3)
    assert (await a.join(first)).status_code == 200
    assert (await b.join(second)).status_code == 409
    assert (await b.join(second, "ja")).status_code == 200
    local = await world.user("日本語の支援者")
    assert (await local.join(third, "ja")).status_code == 200
    assert world.livekit.translators == [first]  # 翻訳エージェントの枠も使わない


@pytest.mark.parametrize("world", [{"max_translated_calls": 1}], indirect=True)
async def test_list_tells_when_translation_is_full(world):
    (first, worker, a), (second, _, b) = await calls(world, 2)
    assert {x["can_translate"] for x in await b.list()} == {True}
    await a.join(first)
    assert {x["id"]: (x["available"], x["can_translate"]) for x in await b.list()} == {
        first: (False, True), second: (True, False)}
    await worker.post(f"/v1/broadcasts/{first}/end")
    assert [(x["id"], x["can_translate"]) for x in await b.list()] == [(second, True)]


@pytest.mark.parametrize("world", [{"max_translated_calls": 1}], indirect=True)
async def test_dropped_supporter_can_return_to_the_call(world):
    (first, worker, a), (second, _, b) = await calls(world, 2)
    await a.join(first)
    await a.connect(first, "PA_1")
    await world.notify("participant_left", first, a.id, "PA_1")  # 電波が切れた
    assert (await b.join(second)).status_code == 409  # 戻ってくるまで、枠を取っておく
    assert (await a.join(first)).status_code == 200
    await a.connect(first, "PA_2")
    await world.notify("participant_left", first, worker.id, "PA_worker")
    assert (await worker.join(first, "ja")).status_code == 200  # 配信者は断られない
    await a.post(f"/v1/broadcasts/{first}/leave")  # 自分で終えたら、すぐ次の人が使える
    assert (await b.join(second)).status_code == 200


@pytest.mark.parametrize("world", [{"max_translated_calls": 1, "reconnect_seconds": 1}],
                         indirect=True)
async def test_translation_is_released_when_nobody_returns(world):
    (first, _, a), (second, _, b) = await calls(world, 2)
    await a.join(first)
    await a.connect(first, "PA_1")
    await world.notify("participant_left", first, a.id, "PA_1")
    assert (await b.join(second)).status_code == 409
    await asyncio.sleep(1.1)
    assert (await b.join(second)).status_code == 200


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


async def test_sweep_calls_the_translator_again(world):
    worker, a = await world.user("作業者"), await world.user("A")
    broadcast = await worker.broadcast()
    await world.sweep()
    assert world.livekit.translators == []  # 支援者がいない間は翻訳を動かさない
    await a.join(broadcast)
    world.livekit.present[broadcast][a.id] = "PA_2"
    world.livekit.translators.clear()
    await world.sweep()
    assert world.livekit.translators == [broadcast]


async def test_sweep_works_without_any_notice(world):
    """LiveKitからの通知を受け取れない環境（公開URLのない開発用PC）でも、一覧と席が正しく動く。"""
    worker, a, b = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast(connect=False)
    await world.sweep()
    assert await a.list() == []
    world.livekit.present[broadcast][worker.id] = "PA_1"
    await world.sweep()
    assert [x["id"] for x in await a.list()] == [broadcast]
    await a.join(broadcast)
    world.livekit.present[broadcast][a.id] = "PA_2"
    await world.sweep()
    assert (await b.join(broadcast)).status_code == 409
    del world.livekit.present[broadcast][a.id]  # アプリが落ちて、退出の連絡もなかった
    await world.sweep()
    assert (await b.join(broadcast)).status_code == 200


@pytest.mark.parametrize("world", [{"reconnect_seconds": 1}], indirect=True)
async def test_sweep_ends_broadcasts_when_notices_are_lost(world):
    worker, other, a = [await world.user(n) for n in ("作業者", "作業者2", "A")]
    lost, alive = await worker.broadcast(), await other.broadcast()
    world.livekit.present[lost].clear()
    await world.sweep()
    assert [x["id"] for x in await a.list()] == [alive]  # 接続していない配信はすぐ一覧から消える
    await asyncio.sleep(1.1)
    await world.sweep()
    assert set(world.livekit.present) == {alive}
    assert (await a.join(lost)).status_code == 404


@pytest.mark.parametrize("world", [{"reconnect_seconds": 1}], indirect=True)
async def test_trouble_with_one_call_does_not_stop_the_sweep(world):
    """1つの通話の様子が見られなくても、ほかの通話の記録と片付けを続ける。"""
    worker, other, third, a = [await world.user(n) for n in ("作業者", "作業者2", "作業者3", "A")]
    broken, lost, alive = [await w.broadcast() for w in (worker, other, third)]
    world.livekit.present[lost].clear()
    world.livekit.broken = {broken}
    await world.sweep()
    assert {x["id"] for x in await a.list()} == {broken, alive}
    await asyncio.sleep(1.1)
    await world.sweep()
    assert set(world.livekit.present) == {broken, alive}


async def test_a_phone_that_returns_after_the_end_is_told_so(world):
    """長く止まっていた端末は、手元の許可で入り直し、ルームを作り直してしまう。"""
    worker, a = await world.user("作業者"), await world.user("A")
    broadcast = await worker.broadcast()
    await worker.post(f"/v1/broadcasts/{broadcast}/end")
    present = world.livekit.present
    elsewhere = "b_elsewhere"  # 同じLiveKitを使う、別の環境の配信
    present[elsewhere] = {}
    present[broadcast] = {worker.id: "PA_9"}
    await world.sweep()
    assert set(present) == {elsewhere}
    present[broadcast] = {}
    await world.notify("participant_joined", broadcast, worker.id, "PA_10")
    assert set(present) == {elsewhere}
    assert await a.list() == []


# ---- 録画と字幕の履歴 ----

def caption(id="c1", translation="Open the panel", **changes):
    return {"id": id, "speaker": "u1", "source_language": "ja", "language": "en",
            "source": "配電盤を開けて", "translation": translation,
            "terms": [{"source": "配電盤", "target": "distribution board"}],
            "spoken_at": 1_800_000_000.0} | changes


async def save_captions(world, broadcast, *captions, room=None, aud="captions"):
    token = jwt.encode({"sub": room or broadcast, "aud": aud, "exp": 4_000_000_000}, "s" * 32)
    return await world.client.post(f"/v1/internal/broadcasts/{broadcast}/captions",
                                   json=list(captions),
                                   headers={"authorization": f"Bearer {token}"})


async def talk(world, **options):
    """2人がつながった配信を用意する。"""
    worker, a = await world.user("作業者"), await world.user("A")
    broadcast = await worker.broadcast(**options)
    r = await a.join(broadcast)
    assert (r.json()["keep_recording"], r.json()["keep_captions"]) == (
        options.get("keep_recording", False), options.get("keep_captions", False))
    await a.connect(broadcast, "PA_2")
    return worker, a, broadcast


async def finish(world, worker, broadcast, work=None):
    await worker.post(f"/v1/broadcasts/{broadcast}/end")
    await world.app.state.recorder.idle()
    if work:
        await world.report(work, "saved")
    await world.sweep()


async def test_nothing_is_kept_by_default(world):
    worker, a, broadcast = await talk(world)
    assert world.livekit.keep_captions is False
    assert (await save_captions(world, broadcast, caption())).status_code == 204
    await world.sweep()
    await finish(world, worker, broadcast)
    assert await world.recordings(broadcast) == []
    assert await worker.history() == await a.history() == []
    assert (await (await world.sql("SELECT count(*) FROM captions")).fetchone())[0] == 0


async def test_recording_starts_when_both_are_there_and_can_be_played(world):
    worker, a, other = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast(keep_recording=True, recording_days=30, portrait=True)
    await world.sweep()
    assert await world.claim() is None  # 支援者を待っている間は録画しない
    assert (await a.list())[0]["keep_recording"] is True  # 入る前に、録画されると分かる
    await a.join(broadcast)
    await a.connect(broadcast, "PA_2")
    await world.sweep()
    work = await world.claim()
    assert (work["broadcaster_id"], work["portrait"]) == (worker.id, True)
    assert await world.claim() is None  # 同じ録画を、2つの録画係に渡さない
    assert await world.report(work) is True

    await worker.post(f"/v1/broadcasts/{broadcast}/end")
    await world.app.state.recorder.idle()
    [item] = await a.history()
    assert (item["has_recording"], item["has_captions"], item["mine"]) == (True, False, False)
    detail = (await a.request("GET", f"/v1/history/{broadcast}")).json()
    assert [(r["state"], r["url"]) for r in detail["recordings"]] == [("processing", None)]

    assert await world.report(work) is False  # 通話が終わったので、仕上げさせる
    await finish(world, worker, broadcast, work)
    detail = (await worker.request("GET", f"/v1/history/{broadcast}")).json()
    [recording] = detail["recordings"]
    assert (recording["state"], recording["seconds"]) == ("saved", 65.0)
    assert recording["url"].startswith(
        f"https://assist.blob.core.windows.net/recordings/{broadcast}/")
    assert "sp=r&" in recording["url"] + "&"  # 読み取りだけができる
    assert recording["url"].split("?")[0] == work["upload_url"].split("?")[0]
    assert [p["name"] for p in detail["people"]] == ["作業者", "A"]

    assert await other.history() == []  # 参加していない人には見せない
    assert (await other.request("GET", f"/v1/history/{broadcast}")).status_code == 404


async def test_the_recorder_gets_only_what_it_needs(world):
    worker, a, broadcast = await talk(world, keep_recording=True)
    user_token = (await a.join(broadcast)).json()["token"]
    r = await world.client.post("/v1/internal/recordings/claim",
                                headers={"authorization": f"Bearer {user_token}"})
    assert r.status_code == 401  # 参加者のトークンでは引き受けられない
    assert (await world.worker("claim", secret="t" * 32)).status_code == 401
    assert (await world.worker("claim", aud="captions")).status_code == 401
    work = await world.claim()
    token = claims(work)
    assert (token.video.room, token.identity) == (broadcast, work["id"])
    assert (token.video.hidden, token.video.recorder) == (True, True)
    assert not (token.video.can_publish or token.video.can_publish_data)
    assert not (token.video.room_admin or token.video.room_record)
    query = parse_qs(urlsplit(work["upload_url"]).query)
    assert (query["sr"], query["sp"], query["spr"]) == (["b"], ["cwd"], ["https"])  # この1つだけ


@pytest.mark.parametrize("world", [{"reconnect_seconds": 1}], indirect=True)
async def test_recording_survives_a_short_break_and_stops_after_a_long_one(world):
    worker, a, broadcast = await talk(world, keep_recording=True)
    work = await world.claim()
    await world.notify("participant_left", broadcast, a.id, "PA_2")
    assert await world.report(work) is True
    await asyncio.sleep(1.1)
    await world.sweep()
    assert await world.report(work) is False
    await world.report(work, "saved")
    world.app.state.recorder._retry_at.clear()
    await a.join(broadcast)
    await a.connect(broadcast, "PA_3")
    assert (await world.claim())["id"] != work["id"]
    assert await world.recordings(broadcast) == ["saved", "recording"]


async def test_another_recorder_takes_over_when_one_is_gone(world):
    worker, a, broadcast = await talk(world, keep_recording=True)
    lost, kept = await world.claim(), world.app.state.recorder
    await world.report(lost)
    await world.sql("UPDATE recordings SET seen_at = now() - interval '1 minute'")
    kept._retry_at.clear()
    await world.sweep()
    assert await world.recordings(broadcast) == ["recording"]  # APIの起動の直後は、判断を待つ
    kept._since -= recorder.LOST_SECONDS + 1
    await world.sweep()
    work = await world.claim()
    assert work["id"] != lost["id"]
    assert await world.recordings(broadcast) == ["saved", "recording"]  # 送った所までは残る
    assert await world.report(lost, "recording", 70.0, 2000) is False  # 無事だったら、終わらせる
    await world.report(lost, "saved", 71.0, 2100)
    await finish(world, worker, broadcast, work)
    detail = (await a.request("GET", f"/v1/history/{broadcast}")).json()
    assert [(r["state"], r["seconds"]) for r in detail["recordings"]] == [
        ("saved", 71.0), ("saved", 65.0)]


async def test_recording_failure_does_not_stop_the_call_or_repeat_forever(world):
    worker, a, broadcast = await talk(world, keep_recording=True)
    for _ in range(6):
        if work := await world.claim():
            await world.report(work, "failed", 0, 0)
        assert await world.claim() is None  # 失敗しても、すぐには繰り返さない
        world.app.state.recorder._retry_at.clear()
        await world.sweep()
    assert await world.recordings(broadcast) == ["failed"] * 3
    await finish(world, worker, broadcast)
    detail = (await a.request("GET", f"/v1/history/{broadcast}")).json()
    assert {r["state"] for r in detail["recordings"]} == {"failed"}  # 残っていないと分かるようにする


async def test_nobody_records(world):
    worker, a, broadcast = await talk(world, keep_recording=True)
    await finish(world, worker, broadcast)
    assert await world.claim() is None
    detail = (await a.request("GET", f"/v1/history/{broadcast}")).json()
    assert [r["state"] for r in detail["recordings"]] == ["failed"]


async def test_unreachable_storage_does_not_hold_up_the_call(world, monkeypatch):
    monkeypatch.setattr(recorder, "PREPARE_SECONDS", 0.1)
    world.storage.unreachable = True
    async with asyncio.timeout(5):
        _, _, broadcast = await talk(world, keep_recording=True)
        await world.sweep()
    assert world.livekit.translators
    assert await world.recordings(broadcast) == []
    world.storage.unreachable = False
    world.app.state.recorder._retry_at.clear()
    await world.sweep()
    assert await world.claim()  # つながったら、そこから録る


async def test_recorder_job_is_started_early_and_again_if_nobody_answers(world, monkeypatch):
    job = world.app.state.recorder._job = FakeJob()
    monkeypatch.setattr(recorder, "CLAIM_SECONDS", 0)
    worker, a = await world.user("作業者"), await world.user("A")
    await worker.broadcast()
    await world.app.state.recorder.idle()
    assert job.started == 0  # 録画しない配信では、動かさない
    broadcast = await worker.broadcast(keep_recording=True)
    assert job.started == 1  # 支援者が入る前に、起動しておく
    await a.join(broadcast)
    await a.connect(broadcast, "PA_2")
    await world.sweep()
    assert job.started == 1  # 起動の途中かもしれないので、待つ
    world.app.state.recorder._launch_at.clear()
    await world.sweep()
    await world.sweep()
    assert job.started == 2
    assert await world.claim()
    world.app.state.recorder._launch_at.clear()
    await world.sweep()
    assert job.started == 2


async def test_recorder_job_is_started_with_the_managed_identity(monkeypatch):
    seen = []

    async def token(request):
        seen.append((dict(request.query), request.headers["X-IDENTITY-HEADER"]))
        return web.json_response({"access_token": "t-1"})

    async def start(request):
        seen.append((request.path, request.query["api-version"], request.headers["authorization"]))
        return web.json_response({"name": "recorder-abc"}, status=202)

    app = web.Application()
    app.router.add_get("/token", token)
    app.router.add_post("/{path:.+}", start)
    async with test_utils.TestServer(app) as server:
        url = str(server.make_url("")).rstrip("/")
        monkeypatch.setattr(jobs, "MANAGEMENT", url)
        monkeypatch.setenv("IDENTITY_ENDPOINT", f"{url}/token")
        monkeypatch.setenv("IDENTITY_HEADER", "h-1")
        await jobs.RecorderJob("/subscriptions/s/jobs/recorder", "client-1").start()
    assert seen == [
        ({"api-version": "2019-08-01", "resource": f"{url}/", "client_id": "client-1"}, "h-1"),
        ("/subscriptions/s/jobs/recorder/start", jobs.VERSION, "Bearer t-1")]


@pytest.mark.parametrize("world", [{"storage": None}], indirect=True)
async def test_recording_needs_a_place_to_store(world):
    assert (await world.client.get("/v1/info")).json()["recording_available"] is False
    worker = await world.user("作業者")
    r = await worker.post("/v1/broadcasts", language="ja", keep_recording=True)
    assert (r.status_code, r.json()["detail"]) == (409, "recording_unavailable")
    assert (await worker.post("/v1/broadcasts", language="ja", keep_captions=True)).status_code == 201


@pytest.mark.parametrize("world", [{"livekit_url": "wss://demo.livekit.cloud"}], indirect=True)
async def test_livekit_cloud_can_be_recorded_without_its_recording_feature(world):
    """LiveKitの録画機能は、録画中の一時ファイルを国外に置きうるので使わない。"""
    assert (await world.client.get("/v1/info")).json()["recording_available"] is True
    await talk(world, keep_recording=True)
    assert await world.claim()
    used = "".join(p.read_text("utf-8") for d in ("api", "recorder", "agent")
                   for p in Path(d).glob("*.py"))
    assert "egress" not in used.lower()


async def test_a_long_backlog_of_captions_is_accepted(world):
    worker, a, broadcast = await talk(world, keep_captions=True)
    long = [caption(f"c{i}", "開けてください" * 100) for i in range(200)]
    assert len(json.dumps(long)) > 800_000
    assert (await save_captions(world, broadcast, *long)).status_code == 204


async def test_captions_are_updated_and_shown_to_participants(world):
    worker, a, broadcast = await talk(world, keep_captions=True, captions_days=7)
    assert world.livekit.keep_captions is True
    assert (await save_captions(world, broadcast, caption(translation="Open"))).status_code == 204
    await save_captions(world, broadcast, caption("c2", spoken_at=1_800_000_005.0), caption())
    assert (await save_captions(world, broadcast, caption(), room="b_other")).status_code == 403
    assert (await save_captions(world, broadcast, caption(), aud="x")).status_code == 401
    user_token = (await a.join(broadcast)).json()["token"]  # 参加者のトークンでは書き込めない
    r = await world.client.post(f"/v1/internal/broadcasts/{broadcast}/captions", json=[],
                                headers={"authorization": f"Bearer {user_token}"})
    assert r.status_code == 401

    await finish(world, worker, broadcast)
    await save_captions(world, broadcast, caption("c3", spoken_at=1_800_000_009.0))  # 終了直後の残り
    detail = (await a.request("GET", f"/v1/history/{broadcast}")).json()
    assert [(c["id"], c["translation"]) for c in detail["captions"]] == [
        ("c1", "Open the panel"), ("c2", "Open the panel"), ("c3", "Open the panel")]
    assert detail["captions"][0]["terms"] == [{"source": "配電盤", "target": "distribution board"}]
    assert (detail["has_recording"], detail["captions_days"]) == (False, 7)


async def test_translator_learns_what_the_call_is_about(world):
    info = (await world.client.get("/v1/info")).json()
    scene = info["scenes"][0]
    # 選べるどの言語の画面にも、場面の名前がある（画面の言語では、pt-BRをptと呼ぶ）
    assert set(scene) == {"id", "names"}
    assert set(scene["names"]) == {code.replace("pt-BR", "pt") for code in info["languages"]}
    assert {"ja", "en", "zh", "zh-Hant", "th", "vi", "pt-BR"} <= set(info["languages"])

    async def context(broadcast, room=None, aud="context"):
        token = jwt.encode({"sub": room or broadcast, "aud": aud, "exp": 4_000_000_000}, "s" * 32)
        return await world.client.get(f"/v1/internal/broadcasts/{broadcast}/context",
                                      headers={"authorization": f"Bearer {token}"})
    worker, _, broadcast = await talk(world, scene=scene["id"], topic=" 室外機の交換 ")
    assert (await context(broadcast)).json() == {"scene": scene["id"], "topic": "室外機の交換"}
    assert (await context(broadcast, room="b_other")).status_code == 403
    assert (await context(broadcast, aud="captions")).status_code == 401
    assert (await context("b_none")).status_code == 404
    await finish(world, worker, broadcast)
    assert (await context(broadcast)).json()["topic"] == ""  # 自由に書いた内容は残さない

    other = await worker.broadcast(scene="gone")  # サーバーから消えた場面でも、配信は始められる
    assert (await context(other)).json() == {"scene": None, "topic": ""}
    r = await worker.request("POST", "/v1/broadcasts", json={"language": "ja", "topic": "x" * 201})
    assert r.status_code == 422


async def test_recording_and_captions_expire_separately(world):
    worker, a, broadcast = await talk(world, keep_recording=True, recording_days=7,
                                      keep_captions=True)
    await save_captions(world, broadcast, caption())
    await finish(world, worker, broadcast)
    purge = world.app.state.recorder.purge

    await world.sql("UPDATE broadcasts SET ended_at = now() - interval '6 days 23 hours'")
    await purge()
    assert world.storage.deleted == []
    await world.sql("UPDATE broadcasts SET ended_at = now() - interval '7 days 1 minute'")
    [item] = await a.history()
    assert (item["has_recording"], item["has_captions"]) == (False, True)  # 消す前でも見せない
    world.storage.error = True
    with pytest.raises(RuntimeError):
        await purge()
    world.storage.error = False
    await purge()  # 失敗しても、次の回で消す
    assert world.storage.deleted == [f"{broadcast}/"]
    await purge()
    assert world.storage.deleted == [f"{broadcast}/"]

    await world.sql("UPDATE broadcasts SET ended_at = now() - interval '20 years'")
    await purge()
    assert len(await a.history()) == 1  # 日数なしの字幕は、自動では消えない


# ---- 要約と作業報告 ----

async def ended_call(world, **options):
    """字幕を残して終わった通話。"""
    worker, supporter, broadcast = await talk(world, **{"keep_captions": True, **options})
    await save_captions(world, broadcast, caption(speaker=worker.id))
    await worker.post(f"/v1/broadcasts/{broadcast}/end")
    return worker, supporter, broadcast


async def report_of(person, broadcast):
    r = await person.request("GET", f"/v1/history/{broadcast}")
    assert r.status_code == 200, r.text
    return r.json()["report"]


async def test_report_is_made_after_the_call_in_both_languages(world):
    reporter, model = world.app.state.reporter, world.app.state.reporter._model
    worker, supporter, broadcast = await talk(world, keep_captions=True, scene="maintenance")
    await save_captions(world, broadcast, caption(speaker=worker.id))
    await reporter.work()
    assert not model.calls  # 通話中は作らない
    await worker.post(f"/v1/broadcasts/{broadcast}/end")
    assert await report_of(worker, broadcast) is None
    await reporter.work()
    await reporter.work()
    [call] = model.calls  # 1回だけ
    assert call.languages == ["ja", "en"] and call.broadcaster_id == worker.id
    assert call.setting.startswith("Inspection and repair")
    for person in (worker, supporter):
        report = await report_of(person, broadcast)
        assert report["state"] == "saved" and set(report["summary"]) == {"ja", "en"}
        assert report["items"] == [{"kind": "done", "captions": ["c1"], "unproven": False,
                                    "texts": {"ja": "配電盤を開けて", "en": "Open the panel"}}]


async def test_no_report_without_kept_captions(world):
    worker, _, broadcast = await talk(world, keep_recording=True)
    await save_captions(world, broadcast, caption())
    await finish(world, worker, broadcast, await world.claim())
    empty, _, second = await talk(world, keep_captions=True)  # 字幕が1つもない
    await empty.post(f"/v1/broadcasts/{second}/end")
    await world.app.state.reporter.work()
    assert not world.app.state.reporter._model.calls
    assert (await (await world.sql("SELECT count(*) FROM reports")).fetchone())[0] == 0


async def test_old_calls_are_not_summarized_all_at_once(world):
    _, _, broadcast = await ended_call(world)
    await world.sql("UPDATE broadcasts SET ended_at = now() - interval '2 days'")
    await world.app.state.reporter.work()
    assert not world.app.state.reporter._model.calls


async def test_report_disappears_with_the_captions(world):
    reporter = world.app.state.reporter
    worker, _, broadcast = await ended_call(world, captions_days=7, keep_recording=True)
    await reporter.work()
    await world.sql("UPDATE broadcasts SET ended_at = now() - interval '8 days'")
    await world.sql("INSERT INTO recordings (id, broadcast_id, path, state) "
                    "VALUES ('r', %s, 'p', 'saved')", broadcast)
    assert await report_of(worker, broadcast) is None  # 消す処理が動く前でも出さない
    await world.app.state.recorder.purge()
    assert (await (await world.sql("SELECT count(*) FROM reports")).fetchone())[0] == 0


async def test_deleting_while_the_report_is_made_leaves_nothing(world):
    reporter = world.app.state.reporter
    worker, _, broadcast = await ended_call(world)

    async def delete():
        assert (await worker.request("DELETE", f"/v1/history/{broadcast}")).status_code == 204
    reporter._model.meanwhile = delete
    await reporter.work()
    assert reporter._model.calls
    assert (await (await world.sql("SELECT count(*) FROM reports")).fetchone())[0] == 0


async def test_failed_report_is_tried_again_and_then_given_up(world, caplog):
    reporter = world.app.state.reporter
    worker, _, broadcast = await ended_call(world)
    reporter._model.error = ValueError("配電盤を開けて")
    for attempt in range(1, 6):
        await reporter.work()
        await reporter.work()  # すぐには繰り返さない
        assert len(reporter._model.calls) == min(attempt, 3)
        assert (await report_of(worker, broadcast))["state"] == ("working" if attempt < 3 else "failed")
        await world.sql("UPDATE reports SET changed_at = now() - interval '2 minutes'")
    assert "配電盤" not in caplog.text  # 会話の内容を記録に出さない


async def test_report_left_by_a_crash_is_made_again_only_once(world):
    reporter, store = world.app.state.reporter, world.app.state.store
    worker, _, broadcast = await ended_call(world)
    lost = await store.claim_report()
    await reporter.work()
    assert not reporter._model.calls  # ほかのAPIが作っている間は、手を出さない
    await world.sql("UPDATE reports SET changed_at = now() - interval '6 minutes'")
    claims = await asyncio.gather(*(store.claim_report() for _ in range(5)))
    [again] = [c for c in claims if c]
    assert again["attempts"] == 2
    assert not await store.finish_report(broadcast, lost["attempts"], {"summary": {}}, "late")
    assert await store.finish_report(broadcast, 2, {"summary": {"ja": "済み"}, "items": []}, "m")
    assert (await report_of(worker, broadcast))["summary"] == {"ja": "済み"}


async def test_only_the_broadcaster_can_change_or_delete(world):
    worker, a, broadcast = await talk(world, keep_recording=True, recording_days=7,
                                      keep_captions=True, captions_days=30)
    await save_captions(world, broadcast, caption())
    path = f"/v1/history/{broadcast}"
    assert (await worker.request("DELETE", path)).status_code == 404  # 通話中は履歴にない
    await finish(world, worker, broadcast)

    assert (await a.request("PATCH", path, recording_days=1)).status_code == 403
    assert (await a.request("DELETE", path)).status_code == 403
    assert (await worker.request("PATCH", path, recording_days=0)).status_code == 422
    assert (await worker.request("PATCH", path, recording_days=365)).status_code == 204
    r = await world.client.patch(path, json={"captions_days": None}, headers=worker.headers)
    assert r.status_code == 204
    [item] = await a.history()
    assert (item["recording_days"], item["captions_days"]) == (365, None)

    assert (await worker.request("DELETE", path)).status_code == 204
    assert world.storage.deleted == [f"{broadcast}/"]
    assert await worker.history() == await a.history() == []
    await save_captions(world, broadcast, caption("late"))
    assert (await (await world.sql("SELECT count(*) FROM captions")).fetchone())[0] == 0


# ---- Microsoft Entra External ID ----

ENTRA = EntraConfig(subdomain="contoso", tenant_id="tenant-1", api_client_id="api-1",
                    app_client_id="app-1")
ISSUER = "https://tenant-1.ciamlogin.com/tenant-1/v2.0"
KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
OTHER_KEY = rsa.generate_private_key(public_exponent=65537, key_size=2048)
fetched = []


async def fetch_entra(url):
    fetched.append(url)
    if url == ENTRA.discovery_url:
        return {"issuer": ISSUER, "jwks_uri": "https://keys.test"}
    assert url == "https://keys.test"
    return {"keys": [jwt.algorithms.RSAAlgorithm.to_jwk(KEY.public_key(), as_dict=True)
                     | {"kid": "k1", "use": "sig"}]}


def entra_token(oid="person-1", key=KEY, kid="k1", alg="RS256", **changes):
    claims = {"iss": ISSUER, "aud": "api-1", "tid": "tenant-1", "oid": oid, "scp": "access",
              "name": "佐藤", "exp": 4_000_000_000} | changes
    return jwt.encode({k: v for k, v in claims.items() if v is not None}, key, algorithm=alg,
                      headers={"kid": kid})


entra_world = pytest.mark.parametrize(
    "world", [{"entra": ENTRA, "access_code": None, "session_secret": ""}], indirect=True)


async def test_revoked_signing_keys_are_forgotten_within_a_day(monkeypatch):
    now, reachable, offered = 1000.0, True, "k1"

    async def fetch(url):
        if not reachable:
            raise TimeoutError
        found = await fetch_entra(url)
        return found | {"keys": [k | {"kid": offered} for k in found["keys"]]} if "keys" in found else found

    monkeypatch.setattr("api.auth.time.monotonic", lambda: now)
    verifier = EntraVerifier(ENTRA, fetch)
    assert (await verifier.verify(entra_token())).name == "佐藤"
    now, reachable = now + 25 * 3600, False
    assert (await verifier.verify(entra_token())).name == "佐藤"  # 確かめられない間は、前の鍵を使う
    reachable, offered = True, "k2"
    now += 61
    with pytest.raises(auth.InvalidToken):
        await verifier.verify(entra_token())
    assert (await verifier.verify(entra_token(kid="k2"))).name == "佐藤"


@entra_world
async def test_only_genuine_entra_tokens_are_accepted(world):
    async def status(token):
        r = await world.client.get("/v1/me", headers={"authorization": f"Bearer {token}"})
        return r.status_code
    assert await status(entra_token()) == 200
    for bad in (entra_token(key=OTHER_KEY), entra_token(aud="app-1"), entra_token(tid="tenant-2"),
                entra_token(iss="https://evil.test"), entra_token(exp=1), entra_token(scp="other"),
                entra_token(scp=None), entra_token(oid=None), "nonsense",
                jwt.encode({"sub": "u_x", "name": "x", "exp": 4_000_000_000}, "x" * 32),
                jwt.encode({"sub": "u_x", "exp": 4_000_000_000}, "", algorithm="none")):
        assert await status(bad) == 401
    count = len(fetched)
    for i in range(5):
        assert await status(entra_token(kid=f"unknown-{i}")) == 401
    assert len(fetched) == count  # 知らない鍵のたびに問い合わせない
    r = await world.client.post("/v1/sessions", json={"access_code": "", "name": "A"})
    assert r.status_code == 404  # 開発用の入り口は開いていない
    login = (await world.client.get("/v1/info")).json()["login"]
    assert (login["type"], login["client_id"]) == ("entra", "app-1")
    assert "api://api-1/access" in login["scopes"]


@entra_world
async def test_people_only_see_their_own_organization(world):
    orgs = world.app.state.organizations
    _, invite_a = await orgs.create("A社")
    b, invite_b = await orgs.create("B社")

    async def member(oid, invite, name):
        headers = {"authorization": f"Bearer {entra_token(oid)}"}
        me = (await world.client.get("/v1/me", headers=headers)).json()
        assert (me["name"], me["organization"]) == ("佐藤", None)
        assert (await world.client.get("/v1/broadcasts", headers=headers)).status_code == 403
        r = await world.client.post("/v1/organization", json={"invite": invite, "name": name},
                                    headers=headers)
        assert r.status_code == 204, r.text
        return Person(world, me["user_id"], headers)

    worker = await member("p1", invite_a, "作業者")
    colleague = await member("p2", invite_a.lower().replace("-", " "), "同僚")
    outsider = await member("p3", invite_b, "他社")
    r = await worker.post("/v1/organization", invite=invite_b, name="作業者")
    assert (r.status_code, r.json()["detail"]) == (409, "already_member")
    r = await worker.post("/v1/organization", invite="WRONG", name="作業者")
    assert r.status_code == 403

    broadcast = await worker.broadcast(keep_captions=True)
    assert len(await colleague.list()) == 1
    assert await outsider.list() == []
    assert (await outsider.join(broadcast)).status_code == 404
    assert (await colleague.join(broadcast)).status_code == 200
    await colleague.connect(broadcast, "PA_2")
    await save_captions(world, broadcast, caption())
    await worker.post(f"/v1/broadcasts/{broadcast}/end")
    assert len(await colleague.history()) == 1

    await orgs.renew_invite(b)
    late = {"authorization": f"Bearer {entra_token('p4')}"}
    r = await world.client.post("/v1/organization", json={"invite": invite_b, "name": "後の人"},
                                headers=late)
    assert r.status_code == 403  # 作り直す前の招待コードは使えない
    await orgs.remove_member(colleague.id)
    r = await colleague.request("GET", "/v1/history")
    assert (r.status_code, r.json()["detail"]) == (403, "organization_required")


def test_entra_and_the_shared_code_cannot_be_mixed(monkeypatch):
    for name, value in {"DATABASE_URL": "x", "LIVEKIT_URL": "ws://x", "LIVEKIT_API_KEY": "k",
                        "LIVEKIT_API_SECRET": "s", "ENTRA_TENANT_ID": "t", "ACCESS_CODE": "c",
                        "SESSION_SECRET": "x" * 32}.items():
        monkeypatch.setenv(name, value)
    with pytest.raises(RuntimeError, match="どちらか一方"):
        Config.from_env()
    monkeypatch.delenv("ENTRA_TENANT_ID")
    assert Config.from_env().access_code == "c"


@pytest.mark.parametrize("world", [{"reconnect_seconds": 1}], indirect=True)
async def test_a_phone_that_returns_late_does_not_make_a_third_person(world):
    """席を次の人に渡した後に、止まっていた端末が手元の許可で入り直しても、通話に加えない。"""
    worker, a, b = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast()
    await a.join(broadcast)
    await a.connect(broadcast, "PA_2")
    await world.notify("participant_left", broadcast, a.id, "PA_2")
    await asyncio.sleep(1.1)
    assert (await b.join(broadcast)).status_code == 200
    await b.connect(broadcast, "PA_3")
    await a.connect(broadcast, "PA_4")
    assert set(world.livekit.present[broadcast]) == {worker.id, b.id}
    world.livekit.present[broadcast][a.id] = "PA_5"
    await world.sweep()
    assert set(world.livekit.present[broadcast]) == {worker.id, b.id}
    await world.notify("participant_left", broadcast, b.id, "PA_3")
    await asyncio.sleep(1.1)
    await a.connect(broadcast, "PA_6")  # 席が空いていれば、戻れる
    assert a.id in world.livekit.present[broadcast]


@pytest.mark.parametrize("world", [{"reserve_seconds": 1}], indirect=True)
@pytest.mark.parametrize("notified", [True, False])
async def test_a_supporter_who_connects_late_does_not_make_a_third_person(world, notified):
    """許可を受け取ったままつながらず、席を次の人に渡した後につながっても、通話に加えない。"""
    worker, a, b = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast()
    assert (await a.join(broadcast)).status_code == 200
    await asyncio.sleep(1.1)
    assert (await b.join(broadcast)).status_code == 200
    await b.connect(broadcast, "PA_3")
    if notified:
        await a.connect(broadcast, "PA_4")
    else:  # 通知が届かなくても、見回りで気づく
        world.livekit.present[broadcast][a.id] = "PA_4"
        await world.sweep()
    assert set(world.livekit.present[broadcast]) == {worker.id, b.id}


@pytest.mark.parametrize("world", [{"reserve_seconds": 1}], indirect=True)
async def test_a_supporter_who_connects_late_can_enter_a_free_seat(world):
    worker, a, b = [await world.user(n) for n in ("作業者", "A", "B")]
    broadcast = await worker.broadcast()
    await a.join(broadcast)
    await asyncio.sleep(1.1)
    await a.connect(broadcast, "PA_2")
    assert a.id in world.livekit.present[broadcast]
    assert (await b.join(broadcast)).status_code == 409
