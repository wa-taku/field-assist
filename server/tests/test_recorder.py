import asyncio
import io
from types import SimpleNamespace

import av
import numpy as np
import pytest
from azure.core.exceptions import ServiceRequestError
from livekit import rtc

from recorder import main, movie
from recorder.call import DELAY, TOO_MUCH, Capture, Voice, mix
from recorder.movie import BLOCK, FPS, RATE, Movie
from recorder.upload import Upload


def picture(width, height, top=200, bottom=50):
    """上半分が明るく、下半分が暗い映像。"""
    y = np.full((height, width), bottom, np.uint8)
    y[:height // 2] = top
    color = bytes([128]) * (2 * ((width + 1) // 2) * ((height + 1) // 2))
    return rtc.VideoFrame(width, height, rtc.VideoBufferType.I420, y.tobytes() + color)


async def film(target, seconds, frame=None, rotation=0, begin=0):
    """左だけに音がある映像を書く。"""
    sound = np.zeros((BLOCK, 2), np.int16)
    sound[:, 0] = 8000 * np.sin(np.arange(BLOCK) * 2 * np.pi * 400 / RATE)
    for i in range(int(begin * FPS), int((begin + seconds) * FPS)):
        target.add_video(i, frame, rotation)
        for k in range(i * RATE // FPS // BLOCK, (i + 1) * RATE // FPS // BLOCK):
            target.add_audio(k * BLOCK, sound)
        while target.waiting > 20:
            await asyncio.sleep(0.001)


def watch(data):
    with av.open(io.BytesIO(data)) as f:
        video = [x.to_ndarray(format="gray") for x in f.decode(video=0)]
    with av.open(io.BytesIO(data)) as f:
        sound = np.concatenate([x.to_ndarray() for x in f.decode(audio=0)], axis=1)
    return video, sound


def boxes(data):
    at, found = 0, []
    while at < len(data):
        found.append(data[at + 4:at + 8])
        at += int.from_bytes(data[at:at + 4])
    return found


async def test_recording_can_be_played_even_if_it_stops_halfway():
    m = Movie(320, 180)
    await film(m, 7, picture(320, 180))
    while m.waiting:
        await asyncio.sleep(0.01)
    first = m.output.take()
    halfway = m.output.head + first
    video, sound = watch(halfway)  # 区切りのよい所で切れているので、最後まで読める
    assert 2 * FPS <= len(video) < 7 * FPS
    assert boxes(halfway)[-1] == b"mdat"

    await film(m, 1, picture(320, 180), begin=7)
    await m.close()
    assert m.error is None
    whole = m.output.head + first + m.output.take(everything=True)
    assert b"moof" not in boxes(whole)  # 早送りできる、普通のMP4
    video, sound = watch(whole)
    assert len(video) == 8 * FPS
    assert np.abs(sound[0]).mean() > 0.1 > 0.01 > np.abs(sound[1]).mean()  # 左右が混ざらない


@pytest.mark.parametrize("width, height, rotation, bright, dark", [
    (90, 160, 0, (40, 90), (280, 90)),
    (45, 81, 0, (40, 90), (280, 90)),  # 縮小された、奇数の大きさ
    (160, 90, rtc.VideoRotation.VIDEO_ROTATION_90, (160, 150), (160, 30)),
    (160, 90, rtc.VideoRotation.VIDEO_ROTATION_270, (160, 30), (160, 150)),
    (90, 160, rtc.VideoRotation.VIDEO_ROTATION_180, (280, 90), (40, 90))])
async def test_picture_is_upright_and_fits(width, height, rotation, bright, dark):
    result = movie.Fit(180, 320)(picture(width, height), rotation)
    assert (result.width, result.height) == (180, 320)
    gray = result.to_ndarray(format="gray")
    assert gray[bright] > 150 > 80 > gray[dark]


def test_wide_picture_gets_black_bars():
    gray = movie.Fit(180, 320)(picture(160, 90), 0).to_ndarray(format="gray")
    assert gray[20, 90] < 20 and gray[300, 90] < 20
    assert gray[130, 90] > 150


@pytest.mark.parametrize("first, rotation, size", [
    (picture(320, 180), 0, (320, 180)),
    (picture(320, 180), rtc.VideoRotation.VIDEO_ROTATION_90, (180, 320)),  # 横のまま送り、向きを添える端末
    (picture(90, 160), 0, (180, 320)),
    (None, 0, (180, 320)),  # カメラが止まっていれば、画面の向き
])
async def test_recording_takes_the_shape_of_the_first_picture(first, rotation, size):
    m = Movie(180, 320)
    await film(m, 1, first, rotation)
    await m.close()
    assert m.error is None
    rest = m.output.take(everything=True)
    video, _ = watch(m.output.head + rest)
    assert video[0].shape == size[::-1]


async def test_empty_recording_can_be_closed():
    m = Movie(180, 320)
    await asyncio.wait_for(m.close(), 5)


def test_voices_are_mixed_by_side_without_gaps():
    worker, supporter, translation = Voice(0), Voice(0), Voice(1)
    for voice, level in ((worker, 100), (supporter, 20), (translation, 7)):
        voice.add(np.full(DELAY + BLOCK, level, np.int16))
    sound = mix([worker, supporter, translation])
    assert sound.shape == (BLOCK, 2)
    assert (sound[:, 0] == 120).all() and (sound[:, 1] == 7).all()
    loud = [Voice(0), Voice(0)]
    for voice in loud:
        voice.add(np.full(DELAY, 30000, np.int16))
    assert mix(loud)[0, 0] == 32767  # 重なっても、音が割れて裏返らない


def test_voice_waits_until_it_can_flow_and_does_not_lag():
    voice = Voice(0)
    voice.add(np.ones(DELAY - 1, np.int16))
    assert voice.read() is None
    voice.add(np.ones(TOO_MUCH, np.int16))
    voice.catch_up()
    count = 0
    while voice.read() is not None:
        count += 1
    assert count == DELAY // BLOCK  # たまりすぎた分は捨てて、映像に合わせる


class FakeBlob:
    delete_failures = 0

    def __init__(self):
        self.staged, self.data, self.failures, self.deleted = {}, None, 0, False

    async def stage_block(self, id, data):
        if self.failures:
            self.failures -= 1
            raise ServiceRequestError("offline")
        self.staged[id] = bytes(data)

    async def commit_block_list(self, blocks, content_settings):
        assert content_settings.content_type == "video/mp4"
        self.data = b"".join(self.staged[b.id] for b in blocks)

    async def delete_blob(self):
        if self.delete_failures:
            self.delete_failures -= 1
            raise ServiceRequestError("offline")
        self.deleted = True

    async def close(self):
        pass


async def test_upload_continues_after_the_storage_was_unreachable():
    m, blob = Movie(320, 180), FakeBlob()
    upload = Upload("https://assist.blob.core.windows.net/recordings/a/b.mp4?sig=x", m.output)
    await upload.aclose()
    upload._blob = blob
    assert await upload.send()
    assert (blob.data, upload.bytes) == (None, 0)  # 再生できるものがないうちは、何も置かない
    await film(m, 6, picture(320, 180))
    while m.waiting:
        await asyncio.sleep(0.01)
    assert await upload.send()
    assert upload.bytes == len(blob.data) > 0
    assert watch(blob.data)[0]
    blob.failures = 2
    await film(m, 6, picture(320, 180), begin=6)
    await m.close()
    assert not await upload.send()
    assert not await upload.send(everything=True)
    assert await upload.send(everything=True)
    assert upload.bytes == len(blob.data)
    assert len(watch(blob.data)[0]) == 12 * FPS


class FakeApi:
    def __init__(self, *work):
        self.work, self.reports, self.go_on, self.deleted = list(work), [], True, False

    async def claim(self):
        return self.work.pop(0) if self.work else None

    async def report(self, id, state, seconds, size):
        self.reports.append((id, state, size > 0))
        if self.deleted:
            raise main.Deleted
        return self.go_on


@pytest.fixture
def studio(monkeypatch):
    """通話と保存先の代わり。"""
    blobs = []

    async def run(self, url, token, finished):
        if token == "refused":
            raise ConnectionError
        while not finished():
            await film(self._movie, 1, begin=self.seconds)
            self.seconds += 1
            await asyncio.sleep(0.01)

    def upload(url, output):
        made = Upload("https://assist.blob.core.windows.net/recordings/a/b.mp4", output)
        made._blob = FakeBlob()
        blobs.append(made._blob)
        return made

    monkeypatch.setattr(Capture, "run", run)
    monkeypatch.setattr(main, "Upload", upload)
    for name in ("ASK_SECONDS", "SEND_SECONDS", "REPORT_SECONDS", "NEXT_SECONDS",
                 "PATIENCE_SECONDS"):
        monkeypatch.setattr(main, name, 0.05)
    return SimpleNamespace(blobs=blobs, work=lambda id, token="ok": {
        "id": id, "broadcaster_id": "u", "portrait": False, "token": token, "upload_url": ""})


async def test_job_records_until_told_to_stop_and_then_leaves(studio):
    api = FakeApi(studio.work("r1"))

    async def stop():
        while not any(size for _, _, size in api.reports):
            await asyncio.sleep(0.01)
        api.go_on = False

    async with asyncio.timeout(30):
        await asyncio.gather(main.serve(api, "", True, 1, asyncio.Event()), stop())
    assert api.reports[-1] == ("r1", "saved", True)
    assert {state for _, state, _ in api.reports[:-1]} == {"recording"}
    assert watch(studio.blobs[0].data)[0]


async def test_shutdown_finishes_the_recording(studio):
    api, closing = FakeApi(studio.work("r1")), asyncio.Event()
    serving = asyncio.create_task(main.serve(api, "", False, 1, closing))
    while not api.reports:
        await asyncio.sleep(0.01)
    closing.set()
    async with asyncio.timeout(20):
        await serving
    assert api.reports[-1][:2] == ("r1", "saved")


async def test_failed_recording_is_reported_and_the_next_one_goes_on(studio):
    api = FakeApi(studio.work("r1", "refused"), studio.work("r2", "refused"))
    async with asyncio.timeout(20):
        await main.serve(api, "", True, 1, asyncio.Event())
    assert [r for r in api.reports if r[1] != "recording"] == [
        ("r1", "failed", False), ("r2", "failed", False)]
    assert all(blob.data is None for blob in studio.blobs)


@pytest.mark.parametrize("failures", [0, 2])
async def test_deleted_recording_does_not_stay_in_the_storage(studio, monkeypatch, failures):
    monkeypatch.setattr(FakeBlob, "delete_failures", failures)
    monkeypatch.setattr(main, "RETRY_SECONDS", 0.05)
    api = FakeApi(studio.work("r1"))
    api.deleted = True
    async with asyncio.timeout(20):
        await main.serve(api, "", True, 1, asyncio.Event())
    assert studio.blobs[0].deleted
