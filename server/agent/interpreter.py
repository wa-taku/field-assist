"""1つのルームの通訳。「誰の声を、何語に」の組ごとに翻訳を動かす。"""

import asyncio
import json
import logging
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass

from livekit import rtc
from livekit.agents.beta.translation import TranslationRoomOptions, TranslationSession
from livekit.agents.voice.room_io import AudioInputOptions, AudioOutputOptions

from . import captions, hearing, languages
from .archive import CaptionArchive
from .captions import CaptionBuilder, UtteranceCaptions
from .glossary import Glossary
from .hearing import HearingCheck
from .listening import keep_subscribed
from .pickup import PlayedVoices
from .utterances import OUTPUT_PAUSE, UtteranceModel

log = logging.getLogger("interpreter")

RETRY_SECONDS = (2, 5, 10, 30)
MISSED_CHECK_SECONDS = 1
OVERLAP_MARGIN = 0.5
RECENT_CAPTION_SECONDS = 90  # 切れていた人に送り直す字幕。サーバーが席を空けるまでの60秒より長くする
VOICE_TOPIC = "voice"  # 翻訳音声の再生の開始と終了を知らせる


@dataclass(frozen=True)
class Pair:
    speaker: str
    track_sid: str
    source: str
    target: str


@dataclass(frozen=True)
class Person:
    identity: str
    language: str
    microphone: str | None  # マイクのトラックID。まだ公開していなければNone
    heard: bool = True  # その声が、ここまで届いているか


def required_pairs(people: list[Person]) -> set[Pair]:
    """必要な翻訳。同じ言語を聞く人が何人いても、1つの訳を共有する。"""
    return {
        Pair(p.identity, p.microphone, p.language, other.language)
        for p in people if p.microphone
        for other in people if other.identity != p.identity
        and languages.base(other.language) != languages.base(p.language)}


def track_name(pair: Pair) -> str:
    """アプリはこの名前から、自分が聞くべき翻訳音声を見つける。"""
    return f"tr|{pair.speaker}|{pair.target}"


def _is_microphone(person: rtc.RemoteParticipant, track: rtc.RemoteTrackPublication) -> bool:
    return (person.kind == rtc.ParticipantKind.PARTICIPANT_KIND_STANDARD
            and track.source == rtc.TrackSource.SOURCE_MICROPHONE)


class Interpreter:
    def __init__(self, room: rtc.Room, glossary: Glossary, engine: str,
                 create_model: Callable[[str, str, Glossary], UtteranceModel],
                 leave: Callable[[], None], archive: CaptionArchive | None = None,
                 roomy: Callable[[], bool] = lambda: True) -> None:
        """roomyは、Geminiに同時に開ける接続の数に余裕があるか。"""
        self._room, self._glossary, self._engine = room, glossary, engine
        self._create_model = create_model
        self._leave, self._archive, self._roomy = leave, archive, roomy
        self._enabled = True
        self._off_for: set[str] = set()  # 翻訳を切ったときにいた人
        self._sessions: dict[Pair, TranslationSession] = {}
        self._checks: dict[Pair, tuple[UtteranceCaptions, HearingCheck]] = {}
        self._failures: dict[Pair, int] = {}
        self._waiting: set[Pair] = set()  # 失敗後、再試行を待っている組
        self._playing: dict[Pair, float] = {}  # 流れている訳と、その開始時刻
        self._played: deque[tuple[float, float]] = deque(maxlen=20)  # 最近流れた訳の、開始と終了
        self._voices = PlayedVoices()
        self._changed = asyncio.Event()
        self._tasks: set[asyncio.Task] = set()
        self._session_count = 0
        self._closing = False
        self._arrived: dict[str, float] = {}  # 参加者が、最初に入った時刻
        self._recent: dict[str, tuple[float, captions.Caption]] = {}  # 最近の字幕と、話し始めの時刻

    # ---- 外から呼ぶもの ----

    def start(self) -> None:
        # LiveKitのサーバーが落ちて別のサーバーにつなぎ直すと、マイクのトラックIDが変わる。
        # そのときに届く合図は reconnected だけのことがある
        for event in ("participant_connected", "participant_disconnected", "track_published",
                      "track_unpublished", "track_subscribed", "track_unsubscribed",
                      "participant_attributes_changed", "reconnected"):
            self._room.on(event, lambda *_: self._changed.set())
        self._room.local_participant.register_rpc_method("set_translation", self._set_translation)
        self._room.local_participant.register_rpc_method("missed_captions", self._send_missed)
        self._changed.set()
        self._spawn(self._run())
        self._spawn(keep_subscribed(self._room, _is_microphone))
        self._spawn(self._report_missed())

    async def aclose(self) -> None:
        self._closing = True
        for task in list(self._tasks):
            task.cancel()
        sessions, self._sessions = list(self._sessions.values()), {}
        await asyncio.gather(*(s.aclose() for s in sessions), return_exceptions=True)
        if self._archive:
            await self._archive.aclose()

    # ---- 内部 ----

    async def _run(self) -> None:
        """状況が変わるたびに、動いている翻訳を必要なものに合わせる。"""
        while True:
            await self._changed.wait()
            self._changed.clear()
            if self._is_duplicate():
                log.warning("another translator is in the room; leaving")
                self._leave()
                return
            try:
                await self._reconcile()
                await self._publish_state()
            except Exception:  # 一時的な失敗で通訳全体を止めない
                log.exception("reconcile failed")
                await asyncio.sleep(1)
                self._changed.set()

    def _is_duplicate(self) -> bool:
        """通信の復旧などで翻訳エージェントが2つになったら、二重に訳さないよう片方だけが残る。"""
        me = self._room.local_participant.identity
        return any(p.kind == rtc.ParticipantKind.PARTICIPANT_KIND_AGENT and p.identity < me
                   for p in self._room.remote_participants.values())

    def _people(self) -> list[Person]:
        people = []
        for p in self._room.remote_participants.values():
            language = p.attributes.get("language")
            if p.kind != rtc.ParticipantKind.PARTICIPANT_KIND_STANDARD or language not in languages.NAMES:
                continue
            mic = next((t for t in p.track_publications.values()
                        if t.source == rtc.TrackSource.SOURCE_MICROPHONE), None)
            people.append(Person(p.identity, language, mic.sid, mic.subscribed) if mic
                          else Person(p.identity, language, None))
        return people

    async def _report_missed(self) -> None:
        """聞き取れなかった発言と、訳が出なかった発言を、話した人に知らせる。"""
        while True:
            await asyncio.sleep(MISSED_CHECK_SECONDS)
            for pair in list(self._checks.keys() & self._sessions.keys()):
                texts, check = self._checks[pair]
                if n := texts.check_missed():
                    log.warning("no translation: %s -> %s (%d)", pair.source, pair.target, n)
                unheard = [s for s in check.take_unheard()
                           if not hearing.overlaps(s, self._other_sounds(pair.speaker))]
                if unheard:
                    log.warning("speech was not transcribed: %s -> %s (%.1fs)",
                                pair.source, pair.target, sum(e - s for s, e in unheard))
                    self._send(hearing.TOPIC, json.dumps(
                        {"v": 1, "speaker": pair.speaker, "language": pair.target}))

    def _other_sounds(self, speaker: str) -> list[tuple[float, float]]:
        """話した人のマイクが拾うかもしれない音。ほかの人の声と、流れた訳。"""
        now = asyncio.get_running_loop().time()
        return [*(s for p, (_, check) in self._checks.items() if p.speaker != speaker
                  for s in check.recent()),
                *self._played, *((start, now) for start in self._playing.values())]

    def _words_in(self, language: str) -> list[str]:
        """この言語で、最近話された言葉と、流れた訳。"""
        words = []
        for pair, (texts, _) in self._checks.items():
            if pair.source == language:
                words += texts.recent_words(translated=False)
            if pair.target == language:
                words += texts.recent_words(translated=True)
        return words

    async def _set_translation(self, data: rtc.RpcInvocationData) -> str:
        if data.payload not in ("on", "off"):
            raise rtc.RpcError(1400, "payload must be on or off")
        self._enabled = data.payload == "on"
        self._off_for = {p.identity for p in self._people()}
        self._changed.set()
        return data.payload

    async def _send_missed(self, data: rtc.RpcInvocationData) -> str:
        """通信が切れていた人が戻ったときに、その間の字幕を送り直す。声は送らない。

        自分が入る前の会話は、渡さない。
        """
        me = data.caller_identity
        # 入り直した直後は、本人がまだ見えていないことがある
        for _ in range(30):
            language = next((p.language for p in self._people() if p.identity == me), None)
            if language:
                break
            await asyncio.sleep(0.1)
        arrived = self._arrived.get(me)
        if language is None or arrived is None:
            return "0"
        missed = [c for at, c in self._latest() if at >= arrived and me != c.speaker
                  and c.language == language and (c.translation or c.missed)]
        for caption in missed:
            await self._room.local_participant.publish_data(
                captions.encode(caption), reliable=True, topic=captions.MISSED_TOPIC,
                destination_identities=[me])
        return str(len(missed))

    def _latest(self) -> list[tuple[float, captions.Caption]]:
        """最近の字幕を、話した順に返す。古いものは忘れる。"""
        oldest = asyncio.get_running_loop().time() - RECENT_CAPTION_SECONDS
        self._recent = {i: r for i, r in self._recent.items() if r[0] >= oldest}
        return list(self._recent.values())

    async def _reconcile(self) -> None:
        people = self._people()
        for person in people:
            self._arrived.setdefault(person.identity, asyncio.get_running_loop().time())
        # 切ったことを知らない人が入ったら、訳のない通話にならないように戻す
        if any(p.identity not in self._off_for for p in people):
            self._enabled = True
        # 声が届くまでは始めない。始めるとアプリは原音を止めるので、その間の発言は、訳も原音も
        # 相手に届かなくなる。LiveKitにつなぎ直した後は、届くまでに数秒かかることがある
        heard = {p.microphone for p in people if p.heard}
        wanted = {p for p in required_pairs(people) if p.track_sid in heard} \
            if self._enabled else set()
        for pair in [p for p in self._sessions if p not in wanted]:
            await self._sessions.pop(pair).aclose()
        # LiveKitの部品は、終わった翻訳の音声トラックを残す。残っているとアプリが訳を待ち続け、
        # 原音に戻らないため、ここで取り下げる
        speaking = {track_name(p) for p in self._sessions}
        for publication in list(self._room.local_participant.track_publications.values()):
            if publication.name not in speaking:
                try:
                    await self._room.local_participant.unpublish_track(publication.sid)
                except rtc.participant.UnpublishTrackError:
                    # つなぎ直しの後は、古いトラックがすでにサーバーから消えていることがある
                    log.debug("the track is already gone: %s", publication.sid)
        self._waiting &= wanted
        self._checks = {p: c for p, c in self._checks.items() if p in wanted}
        # 再生の途中で切れた翻訳は、終わりの通知が来ない
        self._playing = {p: t for p, t in self._playing.items() if p in self._sessions}
        self._failures = {p: n for p, n in self._failures.items() if p in wanted}
        for pair in wanted - self._sessions.keys() - self._waiting:
            try:
                await self._start(pair)
            except Exception:
                log.exception("failed to start a translation")
                self._retry_later(pair)

    async def _start(self, pair: Pair) -> None:
        self._session_count += 1
        now = asyncio.get_running_loop().time
        key = f"{self._room.local_participant.sid}-{self._session_count}"
        texts = UtteranceCaptions(lambda number: CaptionBuilder(
            key=f"{key}-{number}", speaker=pair.speaker,
            source_language=pair.source, language=pair.target, glossary=self._glossary,
            send=self._send_caption, now=now,
            heard_nearby=lambda: self._words_in(pair.target)))
        check = HearingCheck(now)
        model = self._create_model(pair.source, pair.target, self._glossary)

        def on_picked_up(reason: str) -> None:
            check.on_transcript()  # 本人は話していないので、「もう一度」とは知らせない
            log.info("ignored a sound picked up by the microphone: %s -> %s (%s)",
                     pair.source, pair.target, reason)

        def overlapped(start: float, end: float) -> bool:
            # 端末ごとに届く時刻が少し違うので、余裕を持たせる
            return hearing.overlaps((start, end), [
                (s - OVERLAP_MARGIN, e + OVERLAP_MARGIN)
                for s, e in self._other_sounds(pair.speaker)])

        def on_heard(number: int, text: str, final: bool, language: str | None) -> None:
            check.on_transcript()
            texts[number].on_source(text, final, language)

        def on_translated(number: int, text: str, final: bool) -> None:
            self._failures.pop(pair, None)  # 訳が出たので、次に失敗しても短い間隔から再試行する
            texts[number].on_translation(text, final)

        model.on_audio = lambda frame: check.on_audio(frame.duration, hearing.loudness(frame))
        model.on_speaking = check.on_voice
        model.on_picked_up, model.overlapped = on_picked_up, overlapped
        model.roomy = self._roomy
        model.on_source, model.on_translation = on_heard, on_translated
        model.on_voice = lambda frame, at: self._voices.add(pair.speaker, pair.target, frame, at)
        model.likeness, model.voices_end = self._voices.likeness, self._voices.end
        session = TranslationSession(model=model, output_segment_timeout=OUTPUT_PAUSE)

        def on_close(_) -> None:
            if not self._closing and self._sessions.get(pair) is session:
                del self._sessions[pair]
                self._retry_later(pair)
                self._changed.set()

        session.on("close", on_close)
        self._sessions[pair], self._checks[pair] = session, (texts, check)
        try:
            await session.start(room=self._room, room_options=TranslationRoomOptions(
                track=pair.track_sid,
                audio_input=AudioInputOptions(pre_connect_audio=False),
                audio_output=AudioOutputOptions(track_name=track_name(pair)),
                text_output=False,  # 発言者・言語・用語を含めた独自の字幕を送る
                close_on_disconnect=False))
        except BaseException:
            self._sessions.pop(pair, None)
            raise
        # スピーカーで聞いているアプリは、再生中の翻訳音声をマイクが拾わないようにする
        voice = session.output.audio
        voice.on("playback_started", lambda _: self._send_voice(pair, True))
        voice.on("playback_finished", lambda _: self._send_voice(pair, False))
        log.info("translation started: %s -> %s", pair.source, pair.target)

    def _retry_later(self, pair: Pair) -> None:
        n = self._failures.get(pair, 0)
        self._failures[pair] = n + 1
        self._waiting.add(pair)

        async def wait() -> None:
            await asyncio.sleep(RETRY_SECONDS[min(n, len(RETRY_SECONDS) - 1)])
            self._waiting.discard(pair)
            self._changed.set()

        self._spawn(wait())

    async def _publish_state(self) -> None:
        """アプリに表示する翻訳の状態。"""
        # 切れている間に送ると、返事が来ないまま約5秒待ち、つながった後の翻訳の開始が遅れる。
        # つながれば reconnected が届き、改めてここに来る
        if self._room.connection_state != rtc.ConnectionState.CONN_CONNECTED:
            return
        if not self._enabled:
            state = "off"
        elif self._waiting:
            state = "error"
        elif self._sessions and required_pairs(self._people()) <= self._sessions.keys():
            state = "on"
        else:  # 片方の声だけが届いている間も、準備中とする
            state = "idle"
        await self._room.local_participant.set_attributes(
            {"translation": state, "engine": self._engine})

    def _send_caption(self, caption: captions.Caption) -> None:
        if self._archive:
            self._archive.add(caption)
        self._latest()
        at, _ = self._recent.get(caption.id, (asyncio.get_running_loop().time(), None))
        self._recent[caption.id] = (at, caption)
        self._send(captions.TOPIC, captions.encode(caption))

    def _send_voice(self, pair: Pair, playing: bool) -> None:
        now = asyncio.get_running_loop().time()
        if playing:
            self._playing[pair] = now
        elif (start := self._playing.pop(pair, None)) is not None:
            self._played.append((start, now))
        self._send(VOICE_TOPIC, json.dumps(
            {"v": 1, "speaker": pair.speaker, "language": pair.target, "playing": playing}))

    def _send(self, topic: str, payload: str) -> None:
        self._spawn(self._room.local_participant.publish_data(payload, reliable=True, topic=topic))

    def _spawn(self, coro) -> None:
        task = asyncio.create_task(coro)
        self._tasks.add(task)

        def done(t: asyncio.Task) -> None:
            self._tasks.discard(t)
            if not t.cancelled() and t.exception():
                log.error("background task failed", exc_info=t.exception())

        task.add_done_callback(done)


