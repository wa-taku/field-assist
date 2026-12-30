"""起動中のサーバー一式を使い、実際に音声を送って確かめるテスト。

E2E_API_URL、E2E_ACCESS_CODE、LIVEKIT_URL、LIVEKIT_API_KEY、LIVEKIT_API_SECRET を設定して実行する。TRANSLATION_ENGINE=fake と ASSIST_ENGINE=fake が前提。
"""

import asyncio
import base64
import contextlib
import io
import json
import math
import os
from array import array

import av
import httpx
import numpy as np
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
        self.captions, self.missed, self.heard, self.voice = {}, {}, {}, []
        self.asked = 0
        self.talking = False
        self.tasks = []

    async def sign_in(self):
        r = await self.http.post("/v1/sessions", json={
            "access_code": os.environ["E2E_ACCESS_CODE"], "name": self.name})
        r.raise_for_status()
        self.id = r.json()["user_id"]
        self.http.headers["authorization"] = f"Bearer {r.json()['token']}"
        return self

    async def enter(self, path, **options):
        r = await self.http.post(path, json={"language": self.language} | options)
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

    async def show_camera(self, width=360, height=640):
        """上半分が緑、下半分が赤の映像を送る。"""
        source = rtc.VideoSource(width, height)
        await self.room.local_participant.publish_track(
            rtc.LocalVideoTrack.create_video_track("cam", source),
            rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_CAMERA))
        half = width * height // 2
        frame = rtc.VideoFrame(width, height, rtc.VideoBufferType.RGBA,
                               bytes([0, 200, 0, 255]) * half + bytes([200, 0, 0, 255]) * half)

        async def send():
            while True:
                source.capture_frame(frame)
                await asyncio.sleep(1 / 15)
        self.tasks.append(asyncio.create_task(send()))

    def _on_data(self, packet):
        if packet.topic == "caption":
            c = json.loads(packet.data)
            self.captions[c["id"]] = c
        elif packet.topic == "missed_caption":
            c = json.loads(packet.data)
            self.missed[c["id"]] = c
        elif packet.topic == "voice":
            v = json.loads(packet.data)
            self.voice.append((v["speaker"], v["language"], v["playing"]))
        elif packet.topic == "assist" and packet.participant is None:  # サーバーからの通知
            self.asked += 1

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
async def call(worker_language="ja", supporter_language="en", **options):
    worker = await Phone("作業者", worker_language).sign_in()
    supporter = await Phone("Supporter", supporter_language).sign_in()
    try:
        await worker.enter("/v1/broadcasts", **options)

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


async def test_worker_is_told_when_the_supporter_asks_the_ai():
    """ASSIST_ENGINE=fake が前提。"""
    async with call() as (worker, supporter):
        await until(lambda: supporter.room.remote_participants)
        r = await supporter.http.post(f"/v1/broadcasts/{worker.broadcast}/questions", json={
            "image": base64.b64encode(b"\xff\xd8\xff").decode(), "question": "型番は？"})
        assert r.status_code == 200
        answer = [json.loads(line) for line in r.text.splitlines()]
        assert (len(answer), answer[-1]) == (3, {"done": True})
        await until(lambda: worker.asked == 1)
        assert supporter.asked == 0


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


@pytest.mark.parametrize("ours, theirs", [("th", "vi"), ("zh-Hant", "ar"), ("pt-BR", "ja")])
async def test_other_languages_are_translated_both_ways(ours, theirs):
    async with call(ours, theirs) as (worker, supporter):
        await until(lambda: supporter.state() == "on")
        await asyncio.sleep(1)
        for speaker, listener in ((worker, supporter), (supporter, worker)):
            await speaker.say()
            await until(lambda: any(
                (c["speaker"], c["source_language"], c["language"], c["translation_final"])
                == (speaker.id, speaker.language, listener.language, True)
                and c["source"] and c["translation"] for c in listener.captions.values()))
            await until(lambda: listener.heard.get(f"tr|{speaker.id}|{listener.language}", 0) > 0.8)


async def test_same_language_needs_no_translation():
    async with call("zh", "zh-Hant") as (worker, supporter):  # 文字が違うだけなら、訳さずに通じる
        await until(lambda: supporter.heard.keys() >= {"mic"})
        await worker.say()
        await until(lambda: supporter.heard["mic"] > 0.5)
        await asyncio.sleep(3)  # 見回りが済んでも、翻訳エージェントは呼ばれない
        assert supporter.interpreter is None and supporter.captions == {}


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


async def test_words_missed_while_cut_off_arrive_as_text():
    async with call() as (worker, supporter):
        await until(lambda: supporter.state() == "on")
        await asyncio.sleep(1)
        await worker.say()
        await until(lambda: any(c["translation"] for c in supporter.captions.values()))
        old = set(supporter.captions)

        # 電波が切れたときと同じく、抜けると告げずに消える。翻訳は、相手が抜けたと分かるまで続く
        for task in supporter.tasks:
            task.cancel()
        supporter.room.off("data_received", supporter._on_data)
        await worker.say()
        await until(lambda: any(c["translation"] for i, c in worker.captions.items() if i not in old))
        await supporter.room.disconnect()

        supporter.room, supporter.tasks = rtc.Room(), []
        await supporter.enter(f"/v1/broadcasts/{worker.broadcast}/join")
        await until(lambda: supporter.interpreter)
        await supporter.room.local_participant.perform_rpc(
            destination_identity=supporter.interpreter.identity, method="missed_captions", payload="")
        await until(lambda: supporter.missed.keys() - old)
        assert all(c["speaker"] == worker.id and c["translation"] for c in supporter.missed.values())
        assert worker.missed == {}  # 切れていない人には送らない


def voices(phone):
    """流れている訳の声の、言語。"""
    return [t.name.split("|")[2] for p in phone.room.remote_participants.values()
            if p.kind == rtc.ParticipantKind.PARTICIPANT_KIND_AGENT
            for t in p.track_publications.values()]


async def test_only_one_translator_stays():
    async with call() as (_, supporter):
        await until(lambda: supporter.state() == "on")
        async with api.LiveKitAPI(os.environ["LIVEKIT_URL"].replace("ws", "http", 1)) as livekit:
            await livekit.agent_dispatch.create_dispatch(
                api.CreateAgentDispatchRequest(agent_name="translator", room=supporter.broadcast))

        # 訳の声が二重に流れないことを確かめる。接続し終わる前に抜けた側は、声を出していなくても、
        # 参加者の一覧には20秒ほど残ることがあるので、人数では数えない
        await asyncio.sleep(5)
        # 後から来た側が残るときは、接続に時間がかかり、声がまだ出ていないことがある
        await until(lambda: sorted(voices(supporter)) == ["en", "ja"])
        await until(lambda: supporter.state() == "on")


async def test_supporter_cannot_publish_video():
    async with call() as (_, supporter):
        source = rtc.VideoSource(320, 240)
        track = rtc.LocalVideoTrack.create_video_track("cam", source)
        with pytest.raises(Exception):
            async with asyncio.timeout(5):
                await supporter.room.local_participant.publish_track(
                    track, rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_CAMERA))


async def history(phone, broadcast, ready, seconds=60):
    """履歴が整うまで待って返す。"""
    async with asyncio.timeout(seconds):
        while True:
            r = await phone.http.get(f"/v1/history/{broadcast}")
            if r.status_code == 200 and ready(r.json()):
                return r.json()
            await asyncio.sleep(0.5)


def loud(samples):
    return float(np.abs(samples).mean()) > 0.01


async def needs_recording():
    async with httpx.AsyncClient(base_url=API, trust_env=False) as http:
        if not (await http.get("/v1/info")).json()["recording_available"]:
            pytest.skip("録画の保存先がありません")


async def test_recording_and_captions_are_kept():
    await needs_recording()
    options = dict(portrait=True, keep_recording=True, recording_days=7, keep_captions=True)
    async with call(**options) as (worker, supporter):
        await worker.show_camera()
        await until(lambda: supporter.state() == "on")
        await until(lambda: supporter.room.is_recording, 30)  # 参加者に、録画中と分かる
        await asyncio.sleep(2)
        await worker.say(2)
        await until(lambda: supporter.heard.get(f"tr|{worker.id}|en", 0) > 0.8)
        await asyncio.sleep(1)
        broadcast = worker.broadcast
        await worker.http.post(f"/v1/broadcasts/{broadcast}/end")
        detail = await history(supporter, broadcast,
                               lambda d: d["captions"] and d["recordings"][0]["state"] != "processing")
        [saved] = detail["captions"]
        assert (saved["speaker"], saved["source"]) == (worker.id, "配電盤の遮断器を切ってください。")
        assert saved["translation"]

        [recording] = detail["recordings"]
        assert recording["state"] == "saved"
        async with httpx.AsyncClient(trust_env=False) as http:
            video = await http.get(recording["url"])
            assert video.status_code == 200
            assert video.headers["content-type"] == "video/mp4"
            bare = await http.get(recording["url"].split("?")[0])
            assert bare.status_code in (401, 403, 404, 409)  # 署名のないURLでは見られない
        with av.open(io.BytesIO(video.content)) as f:
            size = f.streams.video[0].codec_context
            assert (size.width, size.height) == (720, 1280)
            last = [x for x in f.decode(video=0)][-1].to_ndarray(format="rgb24")
        assert last[200, 360, 1] > 120 > last[200, 360, 0]  # 上が緑（回転していない）
        assert last[1080, 360, 0] > 120 > last[1080, 360, 1]
        with av.open(io.BytesIO(video.content)) as f:
            sound = np.concatenate([x.to_ndarray() for x in f.decode(audio=0)], axis=1)
        left, right = [[loud(c[i:i + RATE // 2]) for i in range(0, len(c), RATE // 2)]
                       for c in sound]
        assert any(left) and any(right)  # 左が原音、右が翻訳音声
        assert left != right

        r = await worker.http.delete(f"/v1/history/{broadcast}")
        assert r.status_code == 204
        assert (await supporter.http.get("/v1/history")).json() == []
        async with httpx.AsyncClient(trust_env=False) as http:
            assert (await http.get(recording["url"])).status_code == 404


async def test_recording_continues_after_the_broadcaster_reconnects():
    await needs_recording()
    async with call(keep_recording=True) as (worker, supporter):
        if not supporter.room.is_recording:
            await until(lambda: supporter.room.is_recording, 30)
        await worker.show_camera()
        await asyncio.sleep(3)
        await worker.hang_up()
        await asyncio.sleep(3)
        worker.room, worker.tasks = rtc.Room(), []
        await worker.enter(f"/v1/broadcasts/{worker.broadcast}/join")
        await worker.show_camera()
        await until(lambda: supporter.room.is_recording, 30)
        await asyncio.sleep(4)
        assert supporter.room.is_recording
        await worker.http.post(f"/v1/broadcasts/{worker.broadcast}/end")
        detail = await history(supporter, worker.broadcast,
                               lambda d: all(r["state"] != "processing" for r in d["recordings"]))
        assert all(r["state"] == "saved" for r in detail["recordings"])
        total = sum(r["seconds"] for r in detail["recordings"])
        assert total > 7, detail["recordings"]
        await worker.http.delete(f"/v1/history/{worker.broadcast}")


async def test_nothing_is_kept_unless_asked():
    async with call() as (worker, supporter):
        await worker.show_camera()
        await until(lambda: supporter.state() == "on")
        await asyncio.sleep(1)
        await worker.say()
        await until(lambda: any(c["translation_final"] for c in supporter.captions.values()))
        await asyncio.sleep(3)
        assert not supporter.room.is_recording
        await worker.http.post(f"/v1/broadcasts/{worker.broadcast}/end")
        await asyncio.sleep(3)
        assert (await worker.http.get("/v1/history")).json() == []
