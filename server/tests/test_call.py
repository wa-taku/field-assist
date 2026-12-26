"""起動中のサーバー一式を使い、実際に音声を送って確かめるテスト。

E2E_API_URL、E2E_ACCESS_CODE、LIVEKIT_URL、LIVEKIT_API_KEY、LIVEKIT_API_SECRET を設定して実行する。TRANSLATION_ENGINE=fake が前提。
"""

import asyncio
import contextlib
import json
import math
import os
from array import array

import httpx
import pytest
from livekit import api, rtc

API = os.environ.get("E2E_API_URL")
pytestmark = pytest.mark.skipif(not API, reason="E2E_API_URL がありません")
RATE = 48000


class Phone:
    """アプリの代わりになる参加者。"""

    def __init__(self, name, language):
        self.name, self.language = name, language
        self.http = httpx.AsyncClient(base_url=API, trust_env=False)
        self.room = rtc.Room()
        self.captions, self.heard, self.voice = {}, {}, []
        self.talking = False
        self.tasks = []

    async def sign_in(self):
        r = await self.http.post("/v1/sessions", json={
            "access_code": os.environ["E2E_ACCESS_CODE"], "name": self.name})
        r.raise_for_status()
        self.id = r.json()["user_id"]
        self.http.headers["authorization"] = f"Bearer {r.json()['token']}"
        return self

    async def enter(self, path):
        r = await self.http.post(path, json={"language": self.language})
        r.raise_for_status()
        self.broadcast = r.json()["broadcast_id"]
        self.room.on("data_received", self._on_data)
        self.room.on("track_subscribed", self._on_track)
        await self.room.connect(r.json()["livekit_url"], r.json()["token"])
        self.source = rtc.AudioSource(RATE, 1)
        self.mic = rtc.LocalAudioTrack.create_audio_track("mic", self.source)
        await self.room.local_participant.publish_track(
            self.mic, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_MICROPHONE))
        self.tasks.append(asyncio.create_task(self._speak()))

    def _on_data(self, packet):
        if packet.topic == "caption":
            c = json.loads(packet.data)
            self.captions[c["id"]] = c
        elif packet.topic == "voice":
            v = json.loads(packet.data)
            self.voice.append((v["speaker"], v["language"], v["playing"]))

    def _on_track(self, track, publication, participant):
        if track.kind == rtc.TrackKind.KIND_AUDIO:
            self.tasks.append(asyncio.create_task(self._listen(track, publication.name)))

    async def _listen(self, track, name):
        self.heard.setdefault(name, 0.0)
        async for event in rtc.AudioStream(track, sample_rate=16000, num_channels=1):
            samples = array("h", event.frame.data.tobytes())
            if sum(map(abs, samples)) / len(samples) > 300:
                self.heard[name] += len(samples) / 16000

    async def _speak(self):
        i = 0
        while True:
            n = RATE // 50
            level = 9000 if self.talking else 0
            data = array("h", (int(level * math.sin(2 * math.pi * 300 * (i + k) / RATE))
                               for k in range(n)))
            i += n
            await self.source.capture_frame(rtc.AudioFrame(data.tobytes(), RATE, 1, n))

    async def say(self, seconds=1.0):
        self.talking = True
        await asyncio.sleep(seconds)
        self.talking = False

    @property
    def interpreter(self):
        return next((p for p in self.room.remote_participants.values()
                     if p.kind == rtc.ParticipantKind.PARTICIPANT_KIND_AGENT), None)

    def state(self):
        return self.interpreter.attributes.get("translation") if self.interpreter else None

    async def hang_up(self):
        for t in self.tasks:
            t.cancel()
        await self.room.disconnect()


async def until(check, seconds=15, what=""):
    async with asyncio.timeout(seconds):
        while not check():
            await asyncio.sleep(0.05)


@contextlib.asynccontextmanager
async def call(worker_language="ja", supporter_language="en"):
    worker = await Phone("作業者", worker_language).sign_in()
    supporter = await Phone("Supporter", supporter_language).sign_in()
    try:
        await worker.enter("/v1/broadcasts")

        async def listed():
            r = await supporter.http.get("/v1/broadcasts")
            return any(b["id"] == worker.broadcast for b in r.json())
        async with asyncio.timeout(10):
            while not await listed():
                await asyncio.sleep(0.1)
        await supporter.enter(f"/v1/broadcasts/{worker.broadcast}/join")
        yield worker, supporter
    finally:
        await supporter.hang_up()
        await worker.hang_up()
        await worker.http.post(f"/v1/broadcasts/{worker.broadcast}/end")
        await worker.http.aclose()
        await supporter.http.aclose()


async def test_speech_is_translated_both_ways():
    async with call() as (worker, supporter):
        await until(lambda: supporter.state() == "on")
        assert supporter.interpreter.attributes["engine"] == "fake"
        await asyncio.sleep(1)
        await worker.say()
        await until(lambda: any(c["translation_final"] for c in supporter.captions.values()))
        caption = next(iter(supporter.captions.values()))
        assert caption["speaker"] == worker.id
        assert (caption["source_language"], caption["language"]) == ("ja", "en")
        assert caption["source"] == "配電盤の遮断器を切ってください。"
        assert {t["target"] for t in caption["terms"]} == {"distribution board", "circuit breaker"}
        await until(lambda: supporter.heard.get(f"tr|{worker.id}|en", 0) > 0.8)
        await until(lambda: len(supporter.voice) == 2)
        assert supporter.voice == [(worker.id, "en", True), (worker.id, "en", False)]

        await supporter.say()
        await until(lambda: any(c["speaker"] == supporter.id and c["translation_final"]
                                for c in worker.captions.values()))
        await until(lambda: worker.heard.get(f"tr|{supporter.id}|ja", 0) > 0.8)


async def test_translation_can_be_switched_off_and_on():
    async with call() as (worker, supporter):
        await until(lambda: supporter.state() == "on")

        async def switch(value):
            await supporter.room.local_participant.perform_rpc(
                destination_identity=supporter.interpreter.identity, method="set_translation",
                payload=value)
        await switch("off")
        await until(lambda: worker.state() == "off")
        await until(lambda: not worker.interpreter.track_publications)
        await worker.say()
        await asyncio.sleep(2)
        assert supporter.captions == {}
        await switch("on")
        await until(lambda: worker.state() == "on")
        await asyncio.sleep(1)
        await worker.say()
        await until(lambda: supporter.captions)


async def test_same_language_needs_no_translation():
    async with call("ja", "ja") as (worker, supporter):
        await until(lambda: supporter.state() == "idle")
        await worker.say()
        await until(lambda: supporter.heard.get("mic", 0) > 0.5)
        assert supporter.captions == {}


async def test_translation_follows_a_supporter_who_reconnects():
    async with call() as (worker, supporter):
        await until(lambda: supporter.state() == "on")
        await supporter.hang_up()
        await until(lambda: worker.state() == "idle")
        supporter.room, supporter.tasks = rtc.Room(), []
        await supporter.enter(f"/v1/broadcasts/{worker.broadcast}/join")
        await until(lambda: supporter.state() == "on")
        await asyncio.sleep(1)
        await supporter.say()
        await until(lambda: worker.captions)


async def test_only_one_translator_stays():
    async with call() as (_, supporter):
        await until(lambda: supporter.state() == "on")
        async with api.LiveKitAPI(os.environ["LIVEKIT_URL"].replace("ws", "http", 1)) as livekit:
            await livekit.agent_dispatch.create_dispatch(
                api.CreateAgentDispatchRequest(agent_name="translator", room=supporter.broadcast))

        def translators():
            return [p for p in supporter.room.remote_participants.values()
                    if p.kind == rtc.ParticipantKind.PARTICIPANT_KIND_AGENT]
        # 重複した側は入室の通知が届く前に抜けることもあるので、落ち着いた後の状態で確かめる
        await asyncio.sleep(5)
        assert len(translators()) == 1
        await until(lambda: supporter.state() == "on")


async def test_supporter_cannot_publish_video():
    async with call() as (_, supporter):
        source = rtc.VideoSource(320, 240)
        track = rtc.LocalVideoTrack.create_video_track("cam", source)
        with pytest.raises(Exception):
            async with asyncio.timeout(5):
                await supporter.room.local_participant.publish_track(
                    track, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_CAMERA))
