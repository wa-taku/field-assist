"""発言ごとに接続を替える仕組みのテスト。時計を早送りして、待ち時間も確かめる。"""

import asyncio
import math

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
from agent.pickup import PlayedVoices, Sound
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
        second.say("止まって。", 0.2)
        await call.sound(1)
        assert not call.played
        second.hear("Stop.")  # 文字が遅れて届いたら、そこで流す
        await call.sound(1)
        assert call.played == [0.2] and call.said == [(2, "止まって。")]
        await call.close()
    run(scenario)


@pytest.mark.parametrize("text", ["", ".", "<noise>"])
def test_a_voice_for_a_sound_without_words_is_not_played(text):
    async def scenario():
        call = Call()
        await call.speak()  # せきや物音
        first = call.service.connections[0]
        first.say("ん", 0.1)
        if text:
            first.hear(text)
        await call.sound(0.5)
        await call.speak()
        second = call.service.connections[1]
        second.hear("Please wait.")
        second.say("待ってください。", 0.2)
        await call.sound(2.5)  # 後の発言を、長くは待たせない
        assert call.played == [0.2] and call.heard == [(2, "Please wait.")]
        assert call.said == [(2, "待ってください。")]
        await call.close()
    run(scenario)


def test_sound_picked_up_by_the_microphone_is_ignored():
    async def scenario():
        call = Call(source="ja", target="en")
        ignored = []
        call.model.on_picked_up = ignored.append
        for alike, overlapped, text, language, expected in [
                (0.7, False, "こういう作品", "ja", False),  # 拾った訳は、話していない言葉になる
                (0.1, True, "My new favorite", "en", False),  # 相手の声を、別の言葉と聞き違えた
                (0.1, True, "バルブを開けました。", "ja", True),  # 2人が同時に話した
                (0.1, False, "OK", "en", True)]:  # 本人が相手の言語で話した言葉は、字幕で届ける
            call.model.likeness = lambda _: alike
            call.model.overlapped = lambda start, end: overlapped and 0.9 < end - start < 1.1
            call.model.voices_end = lambda: math.inf if alike > 0.5 else 0.0
            count, remote = len(call.heard), call.service.connections[-1]
            await call.sound(1.0, 0.3)
            remote.hear(text, language=language)
            assert (len(call.heard) > count) is (expected and language == "ja")
            await call.sound(2)
            assert (len(call.heard) > count) is expected, text
            await call.sound(8)
        assert len(ignored) == 2
        await call.close()
    run(scenario)


def test_an_answer_right_after_the_translation_is_heard_from_its_start():
    async def scenario():
        call = Call()
        now = asyncio.get_running_loop().time
        end = now() + 2.0
        call.model.voices_end = lambda: end
        call.model.likeness = lambda _: 0.9 if now() < end else 0.1
        await call.sound(2.2, 0.3)  # スピーカーから出た訳を拾った
        assert len(call.service.connections) == 2
        await call.sound(0.3)  # 0.7秒空けずに、本人が返事をした
        await call.sound(1.0, 0.3)
        await call.sound(1)
        answer = call.service.connections[1]
        assert 1.0 <= answer.speech < 1.25  # 話し始める直前の、短い無音も含む
        assert call.service.connections[0].silence < 1.0  # 捨てた接続に、無音を送り続けない
        answer.hear("Got it.")
        answer.say("分かりました。", 0.2)
        await call.sound(1)
        assert call.heard == [(2, "Got it.")] and call.played == [0.2]
        await call.close()
    run(scenario)


def test_a_translation_of_picked_up_sound_does_not_stop_the_next_words():
    async def scenario():
        call = Call()
        now = asyncio.get_running_loop().time
        end = now() + 2.0
        call.model.voices_end = lambda: end
        call.model.likeness = lambda _: 0.9 if now() < end else 0.1
        await call.sound(1.5, 0.3)
        call.service.connections[0].say("拾った訳", 0.1)  # 捨てた後に、訳が返ってきた
        await call.sound(0.7, 0.3)
        await call.sound(0.3)
        await call.sound(1.0, 0.3)
        await call.sound(1)
        assert call.service.connections[1].speech >= 1.0 and not call.played
        await call.close()
    run(scenario)


def test_words_are_not_judged_before_the_whole_text_arrives():
    async def scenario():
        call = Call(source="ja", target="en")
        call.model.overlapped = lambda *_: True  # 2人が同時に話した
        remote = call.service.connections[0]
        await call.sound(1.0, 0.3)
        remote.hear("OK", language="en", final=False)
        await call.sound(1)
        remote.hear("OK、バルブを開けました。", language="ja")
        await call.sound(1)
        assert call.heard[-1] == (1, "OK、バルブを開けました。")
        await call.close()
    run(scenario)


def test_speech_is_not_dropped_once_it_is_shown():
    async def scenario():
        call = Call()
        call.model.likeness = lambda _: 0.1
        await call.sound(3, 0.3)
        call.service.connections[0].hear("Please wait there while I check it.", final=False)
        assert call.heard
        call.model.likeness = lambda _: 1.0  # 後から相手が復唱しても、消さない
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


def refuse(remote: Remote, reason: str = "RESOURCE_EXHAUSTED") -> None:
    remote.emit("error", TranslationModelError(
        timestamp=0, label="x", error=RuntimeError(reason), recoverable=False))


def test_an_utterance_is_tried_again_when_its_connection_is_refused():
    async def scenario():
        call = Call()
        connections = call.service.connections
        await call.speak()
        connections[0].hear("Please call me Ken.")
        connections[0].say("ケンと呼んでください。", 0.1)
        await call.sound(8)

        await call.sound(0.5, 0.3)
        refuse(connections[1])  # 話している途中で断られた
        assert not call.errors and len(connections) == 4
        await call.sound(0.5, 0.3)
        assert connections[1].closed
        await call.sound(1)
        assert connections[3].speech == pytest.approx(1.0, abs=0.05)  # 出だしから送り直す
        connections[3].hear("Please call me Sato.")
        connections[3].say("サトウと呼んでください。", 0.2)
        await call.sound(8)
        assert call.played == [0.1, 0.2]

        await call.speak()  # 待機していた2番の接続を使う
        refuse(connections[2], "network is unreachable")
        refuse(connections[-1], "network is unreachable")  # やり直してもつながらなければ、上に伝える
        assert len(call.errors) == 1
        await call.close()
    run(scenario)


def test_only_one_utterance_is_given_up_when_gemini_is_full():
    async def scenario():
        call = Call()
        connections = call.service.connections

        async def refused_twice():
            spare = call.session._standby.session
            await call.speak()
            refuse(spare)
            refuse(connections[-1])  # やり直し

        await refused_twice()  # まだ一度も訳せていなくても、設定の誤りとはみなさない
        assert not call.errors
        await call.speak()  # 諦めた発言を待たずに、次の訳を流す
        used = next(c for c in connections if c.speech and not c.closed and c is not connections[2])
        used.hear("Please call me Sato.")
        used.say("サトウと呼んでください。", 0.2)
        await call.sound(1)
        assert call.played == [0.2] and not call.errors
        await call.sound(8)

        await refused_twice()
        assert not call.errors  # 訳せた後なので、また1つ目から数える
        await call.sound(1)
        await refused_twice()
        assert len(call.errors) == 1  # 続けて訳せなければ、翻訳できないことを画面に出す
        await call.close()
    run(scenario)


def test_connections_are_opened_only_when_needed_if_there_is_no_room():
    async def scenario():
        call = Call()
        connections, roomy = call.service.connections, False
        call.model.roomy = lambda: roomy
        opened = lambda: [i for i, c in enumerate(connections) if not c.closed]
        assert opened() == [0]
        await call.sound(utterances.PROBE_SECONDS + 1)
        assert opened() == []  # 話していない間は、1つも使わない

        await call.speak()
        assert opened() == [1]
        assert connections[1].speech == pytest.approx(1.0, abs=0.05)  # 出だしから届く
        connections[1].hear("Please wait.")
        connections[1].say("待ってください。", 0.1)
        await call.sound(1.5)
        assert opened() == [1]  # 遅れて届く続きを待つ
        await call.sound(utterances.SHORT_LINGER)
        assert opened() == [] and call.played == [0.1]

        roomy = True
        await call.sound(0.5)
        assert opened() == [2]  # 余裕ができたら、次の発言の前に開いておく
        await call.sound(60)
        assert opened() == [2]
        roomy = False
        await call.sound(0.5)
        assert opened() == []
        assert len(connections) == 3 and not call.errors
        await call.close()
    run(scenario)


def test_a_spare_connection_is_used_even_after_the_room_runs_out():
    async def scenario():
        call = Call()
        connections = call.service.connections
        call.model.roomy = lambda: False
        await call.speak()  # 通話の始めの接続が、まだ残っている
        assert len(connections) == 1 and connections[0].speech > 0.9
        await call.close()
        assert all(c.closed for c in connections)
    run(scenario)


def test_a_late_answer_to_a_short_word_is_waited_for_without_room():
    async def scenario():
        call = Call()
        connections = call.service.connections
        call.model.roomy = lambda: False
        await call.sound(utterances.PROBE_SECONDS + 1)
        await call.sound(0.3, 0.3)
        await call.sound(4.5)  # つなぐのに時間がかかり、返事が遅れている
        connections[1].hear("Yes.")
        connections[1].say("はい。", 0.1)
        await call.sound(1)
        assert call.played == [0.1]
        await call.close()
    run(scenario)


def test_wrong_settings_are_told_before_anyone_speaks_even_without_room():
    async def scenario():
        call = Call()
        call.model.roomy = lambda: False
        await call.sound(1)
        refuse(call.service.connections[0], "permission denied")
        assert len(call.errors) == 1
        await call.close()
    run(scenario)


def test_a_refused_spare_connection_does_not_stop_the_translation():
    async def scenario():
        call = Call()
        connections = call.service.connections
        await call.sound(0.5, 0.3)
        connections[0].hear("Please wait", final=False)
        refuse(connections[1])
        await call.sound(1)
        connections[0].say("待ってください。", 0.1)
        await call.sound(1)
        assert not call.errors and call.played == [0.1] and len(connections) == 2
        await call.sound(utterances.RETRY_SECONDS)
        assert len(connections) == 3  # 少し待って、つなぎ直す
        refuse(connections[2])
        await call.speak()
        assert connections[2].speech == 0 and connections[3].speech > 0.9  # 断られた接続は使わない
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


def test_picked_up_translation_is_told_apart_from_other_speech():
    rng, voices = np.random.default_rng(0), PlayedVoices()
    translation, worker = babble(1, 2), babble(2, 2)
    for at, frame in frames(translation):
        voices.add("supporter", "ja", frame, 50 + at)

    def heard(samples, start, seconds=2.0):
        quiet = np.zeros(RATE // 2)
        x = np.concatenate([quiet, samples[: int(seconds * RATE)] * 0.1, quiet])
        sound = Sound()
        for at, frame in frames(x + rng.normal(0, 20, len(x))):
            sound.push(frame, start - 0.5 + at)
        return voices.likeness(sound)

    assert voices.end() == pytest.approx(52, abs=0.05)
    assert heard(translation, 50.4) > 0.8
    assert heard(translation[RATE:], 51.3, 0.8) > 0.7  # 訳の終わりの部分だけ
    assert heard(worker, 50.4) < 0.5  # 訳が鳴っている間に、本人が話した
    assert heard(translation, 80) == 0  # 後で同じことを言った
    assert heard(translation, 50.4, 0.2) == 0  # 短すぎて決められない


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
    ("เปิดวาล์วด้วยครับ", "ja", "th", None, True),
    ("เปิด valve ด้วยครับ", "th", "en", None, False),
    ("Откройте клапан.", "ja", "ru", None, True),
    ("밸브를 열어 주세요.", "ko", "ja", "ja", False),
    ("Vui lòng mở van.", "vi", "en", None, False),  # 同じ文字の言語どうしは、判定がなければ訳を流す
    ("Vui lòng mở van.", "vi", "en", "vi", False),
    ("Please open the valve.", "vi", "en", "en-US", True),
])
def test_language_of_the_whole_utterance(text, source, target, detected, expected):
    assert spoken_in_target(text, source, target, detected) is expected


def test_a_wrong_guess_between_languages_of_the_same_script_does_not_stop_the_translation():
    spoken = lambda translation: spoken_in_target("Please call me Ken.", "en", "vi", "vi", translation)
    assert not spoken("Vui lòng gọi")  # 訳が原文と違うので、英語から訳している
    assert spoken("") and spoken("Please call") and spoken("Please call me Ken.")


def test_the_start_and_end_of_a_voice_are_told_once():
    async def scenario():
        call, told = Call(), []
        call.model.on_speaking = lambda speaking, delay: told.append((speaking, delay))
        await call.speak()
        await call.speak()
        await call.close()
        return told
    assert run(scenario) == [(True, utterances.MIN_SPEECH), (False, utterances.PAUSE)] * 2


def split_by_level(*sounds):
    """声が途切れないまま、大きさだけが変わる音を区切る。発言ごとの、大きさと秒数を返す。"""
    utterances_, current, quiet = [], [], []
    splitter = utterances.CrowdSplitter(
        current.append, lambda: (utterances_.append(list(current)), current.clear()),
        lambda: quiet.append(True))
    pushed = []
    for level, seconds in sounds:
        for _ in range(round(seconds / 0.02)):
            pushed.append(tone(level))
            splitter.push(pushed[-1])
    splitter.end()
    assert [f for u in utterances_ for f in u] == pushed  # 音を捨てず、順番も変えない
    return [(sum(hearing.loudness(f) > 0.05 for f in u) * 0.02, len(u) * 0.02)
            for u in utterances_], len(quiet)


def test_speech_is_split_even_while_others_keep_talking():
    crowd, voice = 0.03, 0.1
    found, quiet = split_by_level((crowd, 8), (voice, 2), (crowd, 3), (voice, 1), (crowd, 3))
    assert [round(loud, 1) for loud, _ in found] == [0, 2, 1] and quiet == 3
    # 次の発言には、声が大きくなる前の0.4秒ほども含む
    assert found[1][1] == pytest.approx(2 + 3, abs=0.2)
    assert found[0][1] == pytest.approx(8 - 0.4, abs=0.15)


def test_one_person_talking_for_long_is_not_split():
    syllables = [(0.1, 0.3), (0.02, 0.2)] * 30
    assert len(split_by_level(*syllables)[0]) == 1


def test_a_brief_rise_of_other_voices_does_not_split():
    crowd = 0.03
    assert len(split_by_level((crowd, 7), (0.07, 0.15), (crowd, 3), (0.07, 0.15), (crowd, 3))[0]) == 1
