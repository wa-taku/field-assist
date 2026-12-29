"""iPhoneの通話の相手をする。届いた映像、声、字幕の量を、2秒ごとに書き出す。

python peer.py broadcast [フォルダ]   配信する側になり、iPhoneが見に来るのを待つ
python peer.py watch [フォルダ]       iPhoneの配信を見つけて、見る側になる

フォルダに hold というファイルがある間は、アプリと同じ知らせを送り、保留中になる。
見る側のとき、ask というファイルができたら、AIに画像を1枚送る。
"""

import asyncio
import base64
import json
import math
import pathlib
import sys
import time
from array import array

import httpx
import numpy as np
from livekit import rtc

RATE = 48000
CYCLE = 8  # この秒数ごとに1秒話す。iPhone側の声（audio.py）は、6秒ずらしてある
TONE = 450  # 訳の声の高さ（audio.py と同じ）


def say(*words):
    print(time.strftime("%H:%M:%S", time.gmtime()), *words, flush=True)


def strength(x, hz, rate=16000):
    """その高さの音の大きさ。最大は32767。"""
    return 2 * abs(np.mean(x * np.exp(-2j * np.pi * hz * np.arange(len(x)) / rate)))


def upright(width, height, turn):
    """正しい向きで見たときの幅と高さと、その位置が、送られた絵のどこにあるかを返す関数。"""
    if turn == 90:
        return height, width, lambda u, v: (v, height - 1 - u)
    if turn == 180:
        return width, height, lambda u, v: (width - 1 - u, height - 1 - v)
    if turn == 270:
        return height, width, lambda u, v: (width - 1 - v, u)
    return width, height, lambda u, v: (u, v)


def picture(grey, turn, width=640, height=360, side=(255, 0, 0)):
    """正しい向きで見ると、上が緑、左が赤になる絵。simulator.py と同じ模様。"""
    w, h, at = upright(width, height, turn)
    u, v = np.meshgrid(np.arange(w), np.arange(h))
    image = np.full((height, width, 4), (grey, grey, grey, 255), np.uint8)
    x, y = at(u, v)
    for where, color in ((u < w / 4, side), (v < h / 4, (0, 176, 0))):
        image[y[where], x[where]] = (*color, 255)
    return image


def describe(frame, turn):
    """届いた絵の向きと、上と左の色。"""
    w, h, at = upright(frame.width, frame.height, turn)
    if frame.type != rtc.VideoBufferType.RGBA:
        frame = frame.convert(rtc.VideoBufferType.RGBA)
    image = np.frombuffer(frame.data, np.uint8).reshape(frame.height, frame.width, 4)

    def color(u, v):
        x, y = at(int(w * u), int(h * v))
        r, g, b = map(int, image[y, x, :3])
        return "緑" if g > max(r, b) + 60 else "赤" if r > max(g, b) + 60 else "青" if b > max(r, g) + 60 else "灰"

    shape = "縦長" if h > w else "横長"
    return f"{shape} 上={color(.5, .1)} 下={color(.5, .9)} 左={color(.1, .6)} 右={color(.9, .6)}"


async def sign_in(name):
    http = httpx.AsyncClient(base_url="http://127.0.0.1:8000", trust_env=False, timeout=60)
    r = await http.post("/v1/sessions", json={"access_code": "dev-code", "name": name})
    r.raise_for_status()
    http.headers["authorization"] = f"Bearer {r.json()['token']}"
    return http, r.json()["user_id"]


async def find_broadcast(http):
    """これから始まる配信を待つ。前の試験が途中で止まって残った配信には、入らない。"""
    old = None
    async with asyncio.timeout(240):
        while True:
            try:
                live = (await http.get("/v1/broadcasts")).json()
            except httpx.TransportError as error:  # Macが混んでいると、つなぎ直しになることがある
                say(f"一覧を取れない（{type(error).__name__}）")
            else:
                if old is None:
                    old = {b["id"] for b in live}
                for b in live:
                    if b["available"] and b["id"] not in old:
                        return b["id"]
            await asyncio.sleep(1)


async def main(role, folder=".", language="ja"):
    http, me = await sign_in("Worker" if role == "broadcast" else "Supporter")
    path = "/v1/broadcasts"
    if role == "watch":
        path += f"/{await find_broadcast(http)}/join"
    # 履歴と要約も確かめられるよう、配信するときは字幕を残す
    r = await http.post(path, json={"language": language, **({"keep_captions": True} if role == "broadcast" else {})})
    r.raise_for_status()

    room, gone, tasks, watching = rtc.Room(), asyncio.Event(), [], {}
    count = {"映像": 0, "声": 0.0, "訳の声": 0.0, "回り込み": 0.0}
    captions, playing = {}, {}
    voice = None  # iPhoneの声のトラック
    held = False  # iPhoneが、電話などで保留中だと伝えてきた

    def is_phone(p):
        return p.kind == rtc.ParticipantKind.PARTICIPANT_KIND_STANDARD

    def kind(publication):
        return "カメラ" if publication.source == rtc.TrackSource.SOURCE_CAMERA else "マイク"

    async def listen(track, name):
        rest = np.zeros(0)
        async for event in rtc.AudioStream(track, sample_rate=16000, num_channels=1):
            rest = np.concatenate([rest, np.frombuffer(event.frame.data, np.int16)])
            while len(rest) >= 1600:
                block, rest = rest[:1600], rest[1600:]
                if name == "声" and strength(block, TONE) > max(100, strength(block, 300) / 2):
                    count["回り込み"] += 0.1  # iPhoneが再生した訳の声が、マイクから戻ってきた
                elif np.mean(np.abs(block)) > 300:
                    count[name] += 0.1

    async def look(track):
        seen, before = 0, ""
        async for event in rtc.VideoStream(track):
            count["映像"] += 1
            if seen % 5 == 0:
                now = describe(event.frame, int(event.rotation) * 90)
                if now != before:
                    say("★ iPhoneの映像:", now)
                before = now
            seen += 1

    @room.on("track_subscribed")
    def subscribed(track, publication, participant):
        nonlocal voice
        if track.kind == rtc.TrackKind.KIND_VIDEO:
            work = look(track)
        else:
            if is_phone(participant):
                voice = track
            work = listen(track, "声" if is_phone(participant) else "訳の声")
        watching[track.sid] = asyncio.create_task(work)

    @room.on("track_unsubscribed")
    def unsubscribed(track, publication, participant):
        # 残すと、iPhoneが入り直した後に、別の人の音や映像まで数えてしまう
        if task := watching.pop(track.sid, None):
            task.cancel()

    @room.on("data_received")
    def received(packet):
        nonlocal held
        if packet.topic == "hold":
            now = packet.data == b"on"  # 保留の間は、くり返し届く
            if now != held:
                say("★ iPhoneが保留中" if now else "★ iPhoneの保留が終わった")
            held = now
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
            if role == "broadcast":  # 見る側のiPhoneが戻らなければ、通話を終えたとみなす。配信する側のiPhoneなら、待ち続ける
                asyncio.get_running_loop().call_later(
                    8, lambda: any(map(is_phone, room.remote_participants.values())) or gone.set())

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
        """スマートフォンを縦に持って撮った映像と同じく、横長の絵に「90度回す」という印を付けて送る。"""
        video = rtc.VideoSource(640, 360)
        await room.local_participant.publish_track(
            rtc.LocalVideoTrack.create_video_track("cam", video),
            rtc.TrackPublishOptions(source=rtc.TrackSource.SOURCE_CAMERA))
        frames = [rtc.VideoFrame(640, 360, rtc.VideoBufferType.RGBA, picture(60 + grey, 90).tobytes())
                  for grey in range(0, 160, 8)]
        while True:
            video.capture_frame(frames[int(time.time() * 15) % len(frames)], rotation=rtc.VideoRotation.VIDEO_ROTATION_90)
            await asyncio.sleep(1 / 15)

    async def hold():
        """アプリ（call_controller.dart）と同じく、保留の間は3秒ごとに伝え続ける。"""
        file, before, sent_at = pathlib.Path(folder, "hold"), False, 0.0
        while True:
            now = file.exists()
            if now != before or (now and time.time() - sent_at >= 3):
                if now != before:
                    say("★ 自分が保留になった" if now else "★ 自分の保留が終わった")
                await room.local_participant.publish_data(b"on" if now else b"off", reliable=True, topic="hold")
                before, sent_at = now, time.time()
            await asyncio.sleep(0.2)

    async def question():
        file = pathlib.Path(folder, "ask")
        file.unlink(missing_ok=True)
        while True:
            if file.exists():
                file.unlink()
                photo = base64.b64encode(b"\xff\xd8\xff" + bytes(1000)).decode()  # テスト用のAIは、中身を見ない
                answer = await http.post(f"/v1/broadcasts/{r.json()['broadcast_id']}/questions",
                                         json={"image": photo, "question": "型番は？"})
                say("★ AIに聞いた:", answer.status_code, answer.text.replace("\n", " ")[:80])
            await asyncio.sleep(0.2)

    tasks += [asyncio.create_task(speak()), asyncio.create_task(hold())]
    if role == "watch":
        tasks.append(asyncio.create_task(question()))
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
            f"訳の声 {now['訳の声'] - before['訳の声']:3.1f}秒 回り込み {now['回り込み'] - before['回り込み']:3.1f}秒 | 字幕 iPhone {len(captions) - mine} 相手 {mine}")
        before, sent = now, total
    await http.post(f"/v1/broadcasts/{r.json()['broadcast_id']}/{'end' if role == 'broadcast' else 'leave'}")
    for task in (*tasks, *watching.values()):
        task.cancel()
    await room.disconnect()


asyncio.run(main(*sys.argv[1:]))
