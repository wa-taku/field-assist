"""発言ごとに接続を替える仕組みのテスト。時計を早送りして、待ち時間も確かめる。"""

import asyncio

import numpy as np
import pytest
from livekit import rtc
from livekit.agents.beta.translation import (
    InputTranscript,
    OutputTranscript,
    TranslatedAudioFrame,
    TranslationCapabilities,
    TranslationModel,
    TranslationModelError,
    TranslationModelSession,
)
from livekit.agents.utils import aio

from agent import hearing, utterances
from agent.pickup import Nearby, Sound
from agent.utterances import LoudnessDetector, UtteranceModel, spoken_in_target

RATE = 16000


class FastLoop(asyncio.SelectorEventLoop):
    """待ち時間を飛ばす。"""

    def __init__(self) -> None:
        super().__init__()
        self._skipped, select = 0.0, self._selector.select

        def skip(timeout=None):
            if timeout:
                self._skipped += timeout
            return select(0 if timeout else timeout)

        self._selector.select = skip

    def time(self) -> float:
        return super().time() + self._skipped


def run(scenario):
    loop = FastLoop()
    try:
        return loop.run_until_complete(asyncio.wait_for(scenario(), 300))
    finally:
        loop.close()


def tone(level: float, seconds: float = 0.02) -> rtc.AudioFrame:
    n = int(RATE * seconds)
    return rtc.AudioFrame((np.sin(np.arange(n) / 5) * level * 32767 * 1.414)
                          .astype(np.int16).tobytes(), RATE, 1, n)


class Remote(TranslationModelSession):
    """代わりの翻訳サービスの、1つの接続。届いた音声を覚えておく。"""

    def __init__(self, model) -> None:
        super().__init__(model)
        self.audio, self.closed = aio.Chan(), False
        self.speech = self.silence = 0.0

    @property
    def audio_stream(self):
        return self.audio

    def push_audio(self, frame) -> None:
        if hearing.loudness(frame) >= hearing.LOUD:
            self.speech += frame.duration
        else:
            self.silence += frame.duration

    def hear(self, text, final=True, language=None) -> None:
        self.emit("input_transcript", InputTranscript(text, final, language))

    def say(self, text, level) -> None:
        """訳を話す。どの発言の訳かは、音の大きさで見分ける。"""
        self.emit("output_transcript", OutputTranscript(text, False))
        for _ in range(25):
            self.audio.send_nowait(TranslatedAudioFrame(tone(level)))

    async def aclose(self) -> None:
        self.closed = True
        self.audio.close()


class Service(TranslationModel):
    def __init__(self) -> None:
        super().__init__(capabilities=TranslationCapabilities(), target_language="ja")
        self.connections: list[Remote] = []

    def session(self) -> Remote:
        self.connections.append(Remote(self))
        return self.connections[-1]

    async def aclose(self) -> None:
        pass


class Call:
    def __init__(self, source="en", target="ja", whole=False) -> None:
        self.service = Service()
        self.model = UtteranceModel(source_language=source, target_language=target,
                                    inner=self.service, detector=LoudnessDetector, whole=whole)
        self.said, self.heard, self.played, self.errors = [], [], [], []
        self.model.on_source = lambda n, text, final, language: self.heard.append((n, text))
        self.model.on_translation = lambda n, text, final: self.said.append((n, text))
        self.session = self.model.session()
        self.session.on("error", self.errors.append)
        self._reader = asyncio.create_task(self._read())

    async def _read(self) -> None:
        async for event in self.session.audio_stream:
            level = round(hearing.loudness(event.frame), 1)
            if not self.played or self.played[-1] != level:
                self.played.append(level)

    async def sound(self, seconds: float, level: float = 0.0) -> None:
        for _ in range(round(seconds / 0.02)):
            self.session.push_audio(tone(level))
            await asyncio.sleep(0.02)

    async def speak(self) -> None:
        await self.sound(1.0, 0.3)
        await self.sound(1.0)

    async def close(self) -> None:
        await self.session.aclose()
        await self._reader


def test_each_utterance_gets_its_own_connection():
    async def scenario():
        call = Call()
        for n, name in enumerate(("Ken", "Sato", "Mori")):
            await call.speak()
            remote = call.service.connections[n]
            assert remote.speech == pytest.approx(1.0, abs=0.05)  # ほかの発言は届かない
            remote.hear(f"Please call me {name}.")
            remote.say(f"{name}と呼んでください。", 0.1 * (n + 1))
            await call.sound(1.0)
        assert call.said == [(1, "Kenと呼んでください。"), (2, "Satoと呼んでください。"),
                             (3, "Moriと呼んでください。")]
        assert call.played == [0.1, 0.2, 0.3]
        await call.sound(8)
        assert [c.closed for c in call.service.connections] == [True] * 3 + [False]  # 次の1つだけが待つ
        await call.close()
        assert all(c.closed for c in call.service.connections)
    run(scenario)


def test_translations_are_played_in_the_order_they_were_spoken():
    async def scenario():
        call = Call()
        await call.speak()
        await call.speak()
        first, second = call.service.connections[:2]
        first.hear("Open the left valve. Then wait.")
        second.hear("Close it.")
        first.say("左のバルブを開けてください。", 0.1)
        second.say("閉めてください。", 0.2)
        await call.sound(1.0)
        assert call.played == [0.1]  # 前の訳に続きがあるので、待つ
        assert [n for n, _ in call.said] == [1, 2]  # 字幕は待たない
        first.say("そして待ってください。", 0.1)
        await call.sound(0.5)
        assert call.played == [0.1]
        await call.sound(0.7)
        assert call.played == [0.1, 0.2]
        await call.close()
    run(scenario)


def test_a_sound_that_is_not_speech_does_not_hold_up_the_next_translation():
    async def scenario():
        call = Call()
        await call.speak()  # 物音。何も文字にならない
        await call.speak()
        second = call.service.connections[1]
        second.hear("Stop.")
        second.say("止まって。", 0.2)
        await call.sound(1.5)
        assert call.played == [0.2]
        await call.close()
    run(scenario)


def test_speech_already_in_the_listeners_language_is_not_played():
    async def scenario():
        call = Call()
        await call.speak()
        first = call.service.connections[0]
        first.say("学校に", 0.1)  # 文字より先に声が届いても、何語か分かるまで流さない
        await call.sound(0.3)
        first.hear("学校に遅れます。", language="ja")
        first.say("遅れます。", 0.1)
        await call.sound(8)
        assert first.closed and not call.played and not call.said
        await call.speak()
        second = call.service.connections[1]
        second.say("止まって。", 0.2)  # 文字が届かなくても、少し待って流す
        await call.sound(1.2)
        assert call.played == [0.2] and call.said == [(2, "止まって。")]
        await call.close()
    run(scenario)


def test_sound_picked_up_by_the_microphone_is_ignored():
    async def scenario():
        call = Call(source="ja", target="en")
        ignored = []
        call.model.on_picked_up = ignored.append
        for alike, text, language, expected in [
                ((0.7, 0), "こういう作品", "ja", False),  # 拾った訳は、話していない言葉になる
                ((0.55, 0), "Being good", "en", False),  # 訳す先の言語なら、低めでも疑う
                ((0, 0.7), "Being good", "en", False),  # 相手の声を拾った
                ((0.55, 0), "はい、開けました。", "ja", True),
                ((0, 0.9), "バルブを開けました。", "ja", True),  # 相手のマイクにも入った、本人の声
                ((0.2, 0.2), "OK", "en", True)]:  # 本人が相手の言語で話した言葉は、字幕で届ける
            call.model.likeness = lambda _: alike
            count, remote = len(call.heard), call.service.connections[-1]
            await call.speak()
            remote.hear(text, language=language)
            await call.sound(1)
            assert (len(call.heard) > count) is expected, text
            await call.sound(8)
        assert ignored == [0.7, 0.55, 0.7]
        await call.close()
    run(scenario)


def test_speech_is_not_dropped_once_it_is_shown():
    async def scenario():
        call = Call()
        call.model.likeness = lambda _: (0.1, 0.1)
        await call.sound(3, 0.3)
        call.service.connections[0].hear("Please wait there while I check it.", final=False)
        assert call.heard
        call.model.likeness = lambda _: (1.0, 1.0)  # 後から相手が復唱しても、消さない
        await call.sound(2, 0.3)
        await call.sound(1)
        call.service.connections[0].say("そこで待ってください。", 0.2)
        await call.sound(1)
        assert call.played == [0.2]
        await call.close()
    run(scenario)


def test_waiting_for_the_whole_utterance():
    async def scenario():
        call = Call(whole=True)
        await call.sound(1.0, 0.3)
        first = call.service.connections[0]
        assert first.speech == 0
        await call.sound(1.0)
        assert first.speech == pytest.approx(1.0, abs=0.05) and first.silence > 0.7
        await call.sound(9.8, 0.3)
        second = call.service.connections[1]
        assert second.speech == 0
        await call.sound(1.0, 0.3)  # 長く話し続けるときは、待たずに送る
        assert second.speech == pytest.approx(10.8, abs=0.1)
        await call.close()
    run(scenario)


def test_only_connections_in_use_can_fail_the_translation():
    async def scenario():
        call = Call()
        lost = lambda c, recoverable=False: c.emit("error", TranslationModelError(
            timestamp=0, label="x", error=RuntimeError(), recoverable=recoverable))
        lost(call.service.connections[0])  # つないですぐの失敗は、設定の誤り
        assert len(call.errors) == 1
        await call.sound(utterances.STARTUP_SECONDS + 1)
        lost(call.service.connections[0])
        assert len(call.errors) == 1 and len(call.service.connections) == 2  # 黙って替える
        await call.sound(utterances.REFRESH_SECONDS + 1)
        assert len(call.service.connections) == 3 and call.service.connections[1].closed
        await call.speak()
        lost(call.service.connections[2])
        assert len(call.errors) == 2
        await call.close()
    run(scenario)


def babble(seed: int, seconds: float) -> np.ndarray:
    """声のように、高さと大きさが変わる音。"""
    rng, n = np.random.default_rng(seed), int(RATE * seconds)
    points = np.arange(0, n + 1600, 1600)
    curve = lambda low, high: np.interp(np.arange(n), points, rng.uniform(low, high, len(points)))
    tones = (np.sin(2 * np.pi * np.cumsum(curve(low, high)) / RATE) * curve(0, 1) ** 2
             for low, high in ((200, 900), (900, 2500), (2500, 5000)))
    return sum(tones) * 6000


def frames(samples: np.ndarray):
    for i in range(0, len(samples) - 319, 320):
        yield i / RATE, rtc.AudioFrame(samples[i: i + 320].astype(np.int16).tobytes(), RATE, 1, 320)


def test_picked_up_sound_is_told_apart_from_people_talking_at_once():
    rng, clock = np.random.default_rng(0), [0.0]
    nearby = Nearby(lambda: clock[0])
    supporter, worker, translation = babble(1, 2), babble(2, 2), babble(3, 2)
    quiet = np.zeros(RATE)

    def record(name, samples, start):
        for at, frame in frames(samples + rng.normal(0, 20, len(samples))):
            clock[0] = start + at + frame.duration
            nearby.on_mic(name, frame)

    def heard(name, samples, start, seconds=2.0):
        x = np.concatenate([quiet[: RATE // 2], samples[: int(seconds * RATE)], quiet[: RATE // 2]])
        sound = Sound()
        for at, frame in frames(x + rng.normal(0, 20, len(x))):
            sound.push(frame, start - 0.5 + at)
        return nearby.likeness(name, sound)

    # 支援者の声を、作業者のマイクも小さく拾った
    record("supporter", np.concatenate([quiet, supporter, quiet]), 10)
    assert heard("worker", supporter * 0.1, 11.2)[1] > 0.8
    assert heard("worker", worker, 11.2)[1] < 0.5  # 同時に話しただけ
    assert heard("worker", supporter * 0.1, 40) == (0, 0)  # 後で同じことを言った
    assert heard("worker", worker, 11.5, 0.2) == (0, 0.5)  # 短すぎて決められない
    assert heard("worker", worker, 40, 0.2) == (0, 0)
    assert heard("supporter", supporter, 11) == (0, 0)  # 自分のマイクの音とは比べない

    # スピーカーから出た訳は、どちらの端末のマイクが拾っても分かる
    for at, frame in frames(translation):
        nearby.on_voice("supporter", "ja", frame, 50 + at)
    for name in ("worker", "supporter"):
        assert heard(name, translation * 0.1, 50.4)[0] > 0.8
        assert heard(name, translation[RATE:] * 0.1, 51.3, 0.8)[0] > 0.7  # 訳の終わりの部分だけ
        assert heard(name, worker, 50.4)[0] < 0.5


@pytest.mark.parametrize("text, source, target, detected, expected", [
    ("学校に遅れます。", "en", "ja", None, True),
    ("Please call me Ken.", "en", "ja", "ja", False),  # Geminiの判定が誤っていても、訳は流す
    ("おはよう。 Please open the valve now.", "en", "ja", None, False),
    ("Modbusの設定を確認します。", "en", "ja", None, True),
    ("Please open the valve.", "ja", "en", None, True),
    ("OK、分かりました。", "ja", "en", None, False),
    ("请打开阀门。", "zh", "ja", "zh-Hans", False),
    ("バルブを開けて。", "zh", "ja", None, True),
    ("了解。", "zh", "ja", "ja", True),
    ("请打开阀门。", "ja", "zh", "zh", True),
    ("点検開始。", "ja", "zh", "ja", False),
    ("请打开阀门。", "en", "zh", None, True),
    ("0.35", "en", "ja", None, False),
])
def test_language_of_the_whole_utterance(text, source, target, detected, expected):
    assert spoken_in_target(text, source, target, detected) is expected
