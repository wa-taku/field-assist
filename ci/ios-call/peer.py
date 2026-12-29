"""iPhoneの通話の相手をする。届いた映像、声、字幕の量を、2秒ごとに書き出す。

python peer.py broadcast   配信する側になり、iPhoneが見に来るのを待つ
python peer.py watch       iPhoneの配信を見つけて、見る側になる
"""

import asyncio
import json
import math
import sys
import time
from array import array

import httpx
from livekit import rtc

RATE = 48000
CYCLE = 8  # この秒数ごとに1秒話す。iPhone側の声（audio.py）とは、4秒ずらす


def say(*words):
    print(time.strftime("%H:%M:%S", time.gmtime()), *words, flush=True)


def is_loud(samples):
    return sum(map(abs, samples)) / max(len(samples), 1) > 300


async def sign_in(name):
    http = httpx.AsyncClient(base_url="http://127.0.0.1:8000", trust_env=False)
    r = await http.post("/v1/sessions", json={"access_code": "dev-code", "name": name})
    r.raise_for_status()
    http.headers["authorization"] = f"Bearer {r.json()['token']}"
    return http, r.json()["user_id"]


async def find_broadcast(http):
    async with asyncio.timeout(240):
        while True:
            live = [b for b in (await http.get("/v1/broadcasts")).json() if b["available"]]
            if live:
                return live[0]["id"]
            await asyncio.sleep(1)


async def main(role, language="ja"):
    http, me = await sign_in("Worker" if role == "broadcast" else "Supporter")
    path = "/v1/broadcasts"
    if role == "watch":
        path += f"/{await find_broadcast(http)}/join"
    r = await http.post(path, json={"language": language})
    r.raise_for_status()

    room, gone, tasks = rtc.Room(), asyncio.Event(), []
    count = {"映像": 0, "声": 0.0, "訳の声": 0.0}
    captions, playing = {}, {}
    voice = None  # iPhoneの声のトラック

    def is_phone(p):
        return p.kind == rtc.ParticipantKind.PARTICIPANT_KIND_STANDARD

    def kind(publication):
        return "カメラ" if publication.source == rtc.TrackSource.SOURCE_CAMERA else "マイク"

    async def listen(track, name):
        async for event in rtc.AudioStream(track, sample_rate=16000, num_channels=1):
            samples = array("h", event.frame.data.tobytes())
            if is_loud(samples):
                count[name] += len(samples) / 16000

    async def look(track):
        async for _ in rtc.VideoStream(track):
            count["映像"] += 1

    @room.on("track_subscribed")
    def subscribed(track, publication, participant):
        nonlocal voice
        if track.kind == rtc.TrackKind.KIND_VIDEO:
            tasks.append(asyncio.create_task(look(track)))
        else:
            if is_phone(participant):
                voice = track
            tasks.append(asyncio.create_task(listen(track, "声" if is_phone(participant) else "訳の声")))

    @room.on("data_received")
    def received(packet):
        body = json.loads(packet.data) if packet.topic in ("caption", "voice") else {}
        if packet.topic == "caption":
            captions[body["id"]] = body["speaker"]
        elif packet.topic == "voice":
            playing[body["speaker"]] = body["playing"]

    room.on("track_muted", lambda p, pub: say(f"★ iPhoneが{kind(pub)}を止めた"))
    room.on("track_unmuted", lambda p, pub: say(f"★ iPhoneが{kind(pub)}を戻した"))
    room.on("participant_connected", lambda p: is_phone(p) and say("★ iPhoneが入った"))

    @room.on("participant_disconnected")
    def left(p):
        if is_phone(p):
            say("★ iPhoneが抜けた")
            gone.set()

    room.on("disconnected", lambda *_: (say("★ 通話が終わった"), gone.set()))
    await room.connect(r.json()["livekit_url"], r.json()["token"])
    say("入った", role)

    source = rtc.AudioSource(RATE, 1)
    await room.local_participant.publish_track(
        rtc.LocalAudioTrack.create_audio_track("mic", source),
        rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_MICROPHONE))

    async def speak():
        n, i = RATE // 50, 0
        while True:
            level = 9000 if time.time() % CYCLE < 1 else 0
            data = array("h", (int(level * math.sin(2 * math.pi * 300 * (i + k) / RATE)) for k in range(n)))
            i += n
            await source.capture_frame(rtc.AudioFrame(data.tobytes(), RATE, 1, n))

    async def show():
        """縦に動く帯。止まっていないことを、画面の写真で見分けられるようにする。"""
        width, height = 640, 360
        video = rtc.VideoSource(width, height)
        await room.local_participant.publish_track(
            rtc.LocalVideoTrack.create_video_track("cam", video),
            rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_CAMERA))
        green, white = bytes([0, 120, 60, 255]) * width, bytes([255, 255, 255, 255]) * width
        while True:
            top = int(time.time() * 60) % (height - 40)
            frame = green * top + white * 40 + green * (height - 40 - top)
            video.capture_frame(rtc.VideoFrame(width, height, rtc.VideoBufferType.RGBA, frame))
            await asyncio.sleep(1 / 15)

    tasks.append(asyncio.create_task(speak()))
    if role == "broadcast":
        tasks.append(asyncio.create_task(show()))

    async def packets():
        for s in await voice.get_stats() if voice else []:
            if s.HasField("inbound_rtp"):
                return s.inbound_rtp.received.packets_received
        return 0

    before, sent, started = dict(count), 0, time.time()
    while not gone.is_set() and time.time() - started < 900:
        await asyncio.sleep(2)
        now, total = dict(count), await packets()
        mine = sum(speaker == me for speaker in captions.values())
        say(f"iPhoneから: 映像 {(now['映像'] - before['映像']) / 2:4.1f}枚/秒 "
            f"音声 {max(total - sent, 0) / 2:3.0f}個/秒 声 {now['声'] - before['声']:3.1f}秒 "
            f"訳の声 {now['訳の声'] - before['訳の声']:3.1f}秒 | 字幕 iPhone {len(captions) - mine} 相手 {mine}")
        before, sent = now, total
    await http.post(f"/v1/broadcasts/{r.json()['broadcast_id']}/{'end' if role == 'broadcast' else 'leave'}")
    for task in tasks:
        task.cancel()
    await room.disconnect()


asyncio.run(main(*sys.argv[1:]))
