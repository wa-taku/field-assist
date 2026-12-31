"""配信の作成・一覧・入室・終了と、録画・字幕の履歴を扱うAPI。"""

import asyncio
import base64
import contextlib
import datetime
import json
import logging
import re
from collections.abc import AsyncIterator
from typing import Annotated, Literal

import aiohttp
import jwt
import psycopg
from fastapi import Depends, FastAPI, HTTPException, Path, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, StreamingResponse
from livekit.api import TwirpError
from pydantic import AfterValidator, BaseModel, BeforeValidator, Field, StringConstraints
from starlette.datastructures import Headers
from starlette.types import Scope

from agent import languages
from agent.glossary import GLOSSARY, Glossary, load_scenes

from . import assistant, auth, voice
from .auth import EntraVerifier, Identity, User
from .config import Config
from .jobs import RecorderJob
from .limits import BODY_BYTES, CAPTIONS_BODY_BYTES, FailureLimit, LimitBody, client_address
from .livekit_gateway import LiveKitGateway
from .organizations import AlreadyMember, InvalidInvite, Organizations
from .recorder import Recorder
from .reports import Model, Reporter
from .storage import Storage
from .store import Full, NotFound, Retention, Store, TranslationFull, open_pool

log = logging.getLogger("api")

Language = Literal[languages.CODES]


def _visible(name: str) -> str:
    if not any(c.isprintable() and not c.isspace() for c in name):
        raise ValueError("no visible character")
    return name


def _without(pattern: str) -> BeforeValidator:
    return BeforeValidator(lambda x: re.sub(pattern, "", x) if isinstance(x, str) else x)


# データベースに入らない文字を除く。混ざると、その行を保存できず、同じ操作が失敗し続ける
Storable = Annotated[str, _without("[\x00\ud800-\udfff]")]
# 名前は、ほかの人の画面の1行に出る。改行と、周りの文字の並びまで逆にする印を除く
Name = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=40),
                 AfterValidator(_visible),
                 _without("[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]")]
Id = Annotated[str, Path(pattern=r"^[\x21-\x7e]{1,100}$")]
Days = Annotated[int, Field(ge=1, le=3650)] | None  # Noneなら自動では消さない
CurrentUser = Annotated[User, Depends(auth.current_user)]
CurrentIdentity = Annotated[Identity, Depends(auth.current_identity)]


class Login(BaseModel):
    """アプリがサインインに使う情報。秘密の値は含まない。"""

    type: Literal["access_code", "entra"]
    discovery_url: str | None = None
    client_id: str | None = None
    scopes: list[str] = []


class Scene(BaseModel):
    """作業の場面。名前は、アプリの表示言語ごとに用意する。"""

    id: str
    names: dict[str, str]


class ServerInfo(BaseModel):
    login: Login
    recording_available: bool
    scenes: list[Scene]
    languages: tuple[Language, ...] = languages.CODES  # 話す言語として選べるもの


class SignIn(BaseModel):
    access_code: Annotated[str, StringConstraints(max_length=200)]
    name: Name


class Session(BaseModel):
    user_id: str
    name: str
    token: str


class JoinOrganization(BaseModel):
    invite: Annotated[str, StringConstraints(max_length=100)]
    name: Name


class Me(BaseModel):
    user_id: str
    name: str
    organization: str | None = None
    assist: bool = False  # 通話をせずに、写真についてAIに質問できるか
    voice: bool = False   # その質問を声でして、答えを声で聞けるか


class Enter(BaseModel):
    language: Language


class Start(Enter):
    portrait: bool = False  # 端末を縦に持っているか。録画の向きに使う
    keep_recording: bool = False
    recording_days: Days = None
    keep_captions: bool = False
    captions_days: Days = None
    scene: Annotated[str, StringConstraints(max_length=40)] | None = None
    topic: Annotated[Storable, StringConstraints(strip_whitespace=True, max_length=200)] = ""


class Context(BaseModel):
    scene: str | None
    topic: str


class Room(BaseModel):
    roomy: bool


class Connection(BaseModel):
    broadcast_id: str
    role: Literal["broadcaster", "supporter"]
    livekit_url: str
    token: str
    keep_recording: bool
    keep_captions: bool
    assist: bool = False  # 映像の1枚について、AIに質問できるか


QUESTION = 600  # 質問の文字数。声で30秒話すと、英語では500字ほどになる
HEARD_PER_QUESTION = 5  # 1日に聞き取る回数は、質問の5倍まで。入れたままのマイクは、周りの話も拾う
NO_STORE = {"cache-control": "no-store"}


class Ask(BaseModel):
    image: Annotated[str, Field(max_length=assistant.MAX_IMAGE_BYTES * 4 // 3 + 4)]  # base64のJPEG
    question: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=QUESTION)]

    def photo(self) -> bytes:
        try:
            image = base64.b64decode(self.image, validate=True)
        except ValueError:
            image = b""
        if not image.startswith(b"\xff\xd8\xff"):
            raise HTTPException(422, "invalid_image")
        return image


class Turn(BaseModel):
    question: Annotated[str, StringConstraints(max_length=QUESTION)]
    answer: Annotated[str, StringConstraints(max_length=2000)]


class Alone(Enter):
    """1人で使うときの、どの質問にも付けるもの。"""

    scene: Annotated[str, StringConstraints(max_length=40)] | None = None
    aloud: bool = False  # 答えの声も返すか
    before: Annotated[list[Turn], Field(max_length=3)] = []  # この画面での、直前のやり取り

    def turns(self) -> tuple[tuple[str, str], ...]:
        return tuple((t.question, t.answer) for t in self.before)


class AskAlone(Ask, Alone):
    pass


class Spoken(Alone):
    """声の質問。音は、16kHz、16ビット、1チャンネルの、ヘッダーのないPCM。"""

    sound: Annotated[str, Field(max_length=voice.MAX_SOUND_BYTES * 4 // 3 + 4)]  # base64

    def pcm(self) -> bytes:
        try:
            sound = base64.b64decode(self.sound, validate=True)
        except ValueError:
            sound = b""
        if not sound or len(sound) % 2:
            raise HTTPException(422, "invalid_sound")
        return sound


class Heard(BaseModel):
    text: str  # 何も聞き取れなければ空


class Broadcast(BaseModel):
    id: str
    broadcaster_name: str
    language: Language
    started_at: datetime.datetime
    available: bool  # falseなら「対応中」
    can_translate: bool  # falseなら、同じ言語の人だけが入れる
    keep_recording: bool
    keep_captions: bool


class Participant(BaseModel):
    id: str
    name: str
    language: Language
    role: Literal["broadcaster", "supporter"]


class HistoryItem(BaseModel):
    id: str
    started_at: datetime.datetime
    ended_at: datetime.datetime
    people: list[Participant]
    mine: bool  # 保存期間の変更と削除ができるか
    has_recording: bool
    recording_days: int | None
    has_captions: bool
    captions_days: int | None


class Recording(BaseModel):
    state: Literal["processing", "saved", "failed"]
    started_at: datetime.datetime
    seconds: float | None
    url: str | None  # 約2時間だけ使える


class SavedCaption(BaseModel):
    id: str
    speaker: str
    source_language: Language
    language: Language
    source: str
    translation: str
    terms: list[dict]
    spoken_at: datetime.datetime


class ReportItem(BaseModel):
    kind: Literal["done", "finding", "instruction", "remaining", "caution"]
    texts: dict[str, str]  # 言語ごとの文
    captions: list[str]    # もとになった字幕のID
    unproven: bool         # もとの字幕にない数値が入っている


class Report(BaseModel):
    """AIが字幕から作った、通話の要約と作業報告。"""

    state: Literal["working", "saved", "failed"]
    summary: dict[str, str] = {}
    summary_unproven: bool = False
    items: list[ReportItem] = []


class HistoryDetail(HistoryItem):
    recordings: list[Recording]
    captions: list[SavedCaption]
    report: Report | None  # まだ作り始めていないか、作らない通話ならNone


class ChangeRetention(BaseModel):
    """送られた項目だけを変える。"""

    recording_days: Days = None
    captions_days: Days = None


class CaptionToSave(BaseModel):
    id: Annotated[Storable, StringConstraints(max_length=100)]
    speaker: Annotated[Storable, StringConstraints(max_length=100)]
    source_language: Language
    language: Language
    source: Storable
    translation: Storable
    terms: list[dict[str, Storable]]
    spoken_at: Annotated[float, Field(ge=0, lt=1e11)]  # 秒。データベースと画面で扱える範囲


class RecordingWork(BaseModel):
    """録画係に頼むこと。"""

    id: str
    broadcaster_id: str
    portrait: bool
    token: str
    upload_url: str


class RecordingReport(BaseModel):
    state: Literal["recording", "saved", "failed"]
    seconds: Annotated[float, Field(ge=0, lt=1e9)]
    bytes: Annotated[int, Field(ge=0, lt=2**63)]


class RecordingOrder(BaseModel):
    go_on: bool


async def call_translator(store: Store, livekit: LiveKitGateway, broadcast_id: str) -> None:
    async with store.exclusive(broadcast_id) as c:
        # 同じ言語どうしの通話では呼ばない。翻訳が必要な通話のために、エージェントの枠を空けておく
        if await store.needs_translation(c, broadcast_id):
            await livekit.ensure_translator(broadcast_id,
                                            await store.keeps_captions(c, broadcast_id))


async def admit(store: Store, livekit: LiveKitGateway, broadcast_id: str, user_id: str,
                sid: str) -> None:
    """ルームに入った人を記録する。席を次の人に渡した後に、手元の許可で戻ってきた人は出す。"""
    if not await store.connected(broadcast_id, user_id, sid):
        await livekit.remove(broadcast_id, user_id)


@contextlib.contextmanager
def keep_going(work: str):
    """1つがうまくいかなくても、残りの見回りを続ける。次の回で、もう一度試す。"""
    try:
        yield
    except Exception:
        log.exception("failed to %s", work)


async def sweep(store: Store, livekit: LiveKitGateway, recorder: Recorder) -> None:
    """LiveKitの実際の様子に、こちらの記録を合わせる。通知が届かない環境でも、これだけで動く。"""
    rooms = await livekit.rooms()
    for broadcast_id, seats in (await store.seats()).items():
        with keep_going("look at a call"):
            present = await livekit.participants(broadcast_id) if broadcast_id in rooms else {}
            here = 0
            for seat in seats:
                user_id, state = seat["user_id"], seat["state"]
                if user_id in present:
                    here += 1
                    # 退出の直後は、まだルームに残っていることがある
                    if state == "reserved" or (state == "left" and seat["settled"]):
                        await admit(store, livekit, broadcast_id, user_id, present[user_id])
                elif state == "joined" and seat["settled"]:
                    await store.leave(broadcast_id, user_id)
            if here > 1:
                await call_translator(store, livekit, broadcast_id)
    with keep_going("end abandoned calls"):
        for broadcast_id in await store.abandoned():
            if await store.end(broadcast_id, "abandoned"):
                await livekit.delete_room(broadcast_id)
    with keep_going("close ended calls"):
        await close_ended(store, livekit, rooms)
    await recorder.sweep()


async def close_ended(store: Store, livekit: LiveKitGateway, rooms: set[str]) -> None:
    """終わった配信のルームを閉じる。

    長く止まっていた端末は、手元に残った許可で入り直し、同じ名前のルームを作ってしまう。
    閉じないと、誰にも見えないのに、配信者には「配信中」と出続ける。
    """
    for broadcast_id in await store.ended(rooms):
        await livekit.delete_room(broadcast_id)


def create_app(config: Config, livekit: LiveKitGateway | None = None,
               storage: Storage | None = None, entra: EntraVerifier | None = None,
               summarizer: Model | None = None,
               assist_model: assistant.Model | None = None,
               voice_engine: voice.Engine | None = None) -> FastAPI:
    scenes = [Scene(id=s["id"], names=s["names"]) for s in load_scenes(GLOSSARY)]

    @contextlib.asynccontextmanager
    async def lifespan(app: FastAPI):
        pool = await open_pool(config.database_url)
        blobs = storage or (Storage(config.storage) if config.storage else None)
        gateway = livekit or LiveKitGateway(config)
        store = Store(config, pool)
        job = (RecorderJob(config.recorder_job, config.identity_client_id)
               if config.recorder_job else None)
        recorder = Recorder(store, blobs, job)
        reporter = app.state.reporter = Reporter(store, config.summary, summarizer)
        app.state.config, app.state.store, app.state.livekit = config, store, gateway
        app.state.storage, app.state.recorder = blobs, recorder
        app.state.organizations = Organizations(pool)
        app.state.assistant = (assistant.Assistant(config.assist, assist_model)
                               if config.assist else None)
        app.state.voice = (voice.Voice(config.voice, voice_engine)
                           if config.assist and config.voice else None)
        app.state.entra = entra or (EntraVerifier(config.entra) if config.entra else None)

        async def every(seconds: float, work) -> None:
            while True:
                await asyncio.sleep(seconds)
                try:
                    await work()
                except Exception:
                    log.exception("periodic work failed")

        tasks = [asyncio.create_task(every(config.sweep_seconds,
                                           lambda: sweep(store, gateway, recorder))),
                 asyncio.create_task(every(config.purge_seconds, recorder.purge)),
                 asyncio.create_task(every(config.report_seconds, reporter.work))]
        try:
            yield
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
            await recorder.idle()
            await reporter.aclose()
            if app.state.assistant:
                await app.state.assistant.aclose()
            await gateway.aclose()
            if blobs:
                await blobs.aclose()
            await pool.close()

    def body_limit(scope: Scope) -> int:
        if scope["path"].startswith("/v1/internal/"):
            with contextlib.suppress(jwt.InvalidTokenError):
                agent_claims(Headers(scope=scope), "captions")
                return CAPTIONS_BODY_BYTES
        if config.assist and scope["path"].endswith("/questions"):
            return assistant.MAX_IMAGE_BYTES * 4 // 3 + BODY_BYTES
        if config.voice and scope["path"] in ("/v1/questions/voice", "/v1/questions/spoken"):
            return voice.MAX_SOUND_BYTES * 4 // 3 + BODY_BYTES
        return BODY_BYTES

    app = FastAPI(title="Remote Assist API", lifespan=lifespan)
    app.add_middleware(LimitBody, allowed=body_limit)
    app.add_middleware(CORSMiddleware, allow_origins=list(config.allowed_origins),
                       allow_methods=["GET", "POST", "PATCH", "DELETE"],
                       allow_headers=["authorization", "content-type"])

    @app.exception_handler(RequestValidationError)
    async def invalid_request(request: Request, error: RequestValidationError) -> JSONResponse:
        """どの項目が誤りかだけを返す。

        既定では送られた値も返すので、数でない値（NaN）や壊れた文字があると、応答を作れずに500になる。
        """
        return JSONResponse({"detail": "invalid_request", "errors": [
            {"where": [str(x) for x in e["loc"]], "type": e["type"]} for e in error.errors()[:20]]},
            422)

    @app.exception_handler(psycopg.OperationalError)
    @app.exception_handler(TwirpError)
    @app.exception_handler(aiohttp.ClientError)
    @app.exception_handler(TimeoutError)
    async def unavailable(request: Request, error: Exception) -> JSONResponse:
        """データベースかLiveKitにつながらない。待てば直るものなので、APIの不具合（500）と分ける。"""
        log.error("unavailable: %s %s: %s", request.method, request.url.path, type(error).__name__)
        return JSONResponse({"detail": "server_unavailable"}, 503)

    def connection(request: Request, broadcast_id: str, user: User, role: str, language: str,
                   retention: Retention, assist: bool = False) -> Connection:
        return Connection(
            broadcast_id=broadcast_id, role=role, livekit_url=config.livekit_url,
            token=request.app.state.livekit.token(broadcast_id, user.id, user.name, role, language),
            keep_recording=retention.recording, keep_captions=retention.captions,
            assist=assist)

    async def may_ask(request: Request, user: User) -> bool:
        """AIへの質問は、サーバーで有効にし、さらに了承を得た会社だけが使える。"""
        if request.app.state.assistant is None:
            return False
        # 開発用のログインには会社がないので、サーバーの設定だけで決まる
        return config.entra is None or await request.app.state.organizations.may_ask(
            user.organization_id)

    def known_scene(id: str | None) -> str | None:
        """サーバーから場面を消した後に、アプリが古い選択のまま送ってきても、断らずに続ける。"""
        return id if any(s.id == id for s in scenes) else None

    def answer(request: Request, *asked, **options) -> StreamingResponse:
        return stream(request.app.state.assistant.answer(*asked, **options))

    def stream(lines: AsyncIterator[str]) -> StreamingResponse:
        return StreamingResponse(lines, media_type="application/x-ndjson", headers=NO_STORE)

    @app.get("/healthz")
    async def healthz() -> dict:
        return {"ok": True}

    # ---- サインイン ----

    @app.get("/v1/info")
    async def info(request: Request) -> ServerInfo:
        login = Login(type="access_code")
        if e := config.entra:
            login = Login(type="entra", discovery_url=e.discovery_url, client_id=e.app_client_id,
                          scopes=["openid", "profile", "offline_access",
                                  f"api://{e.api_client_id}/{auth.SCOPE}"])
        return ServerInfo(login=login, recording_available=config.can_record, scenes=scenes)

    if config.access_code:
        wrong_codes = FailureLimit()

        @app.post("/v1/sessions")
        async def sign_in(request: Request, body: SignIn) -> Session:
            address = client_address(request)
            wrong_codes.check(address)
            try:
                identity, token = auth.sign_in(body.access_code, body.name,
                                               expected=config.access_code,
                                               secret=config.session_secret)
            except HTTPException:
                wrong_codes.failed(address)
                raise
            return Session(user_id=identity.id, name=identity.name, token=token)

    @app.get("/v1/me")
    async def me(request: Request, identity: CurrentIdentity) -> Me:
        """organizationがNoneなら、招待コードの入力が必要。"""
        if config.entra is None:
            return Me(user_id=identity.id, name=identity.name, organization="",
                      assist=request.app.state.assistant is not None,
                      voice=request.app.state.voice is not None)
        member = await request.app.state.organizations.member(identity.id)
        if member is None:
            return Me(user_id=identity.id, name=identity.name)
        user = User(identity.id, member["name"], member["organization_id"])
        assist = await may_ask(request, user)
        return Me(user_id=user.id, name=user.name, organization=member["organization_name"],
                  assist=assist, voice=assist and request.app.state.voice is not None)

    @app.post("/v1/organization", status_code=204)
    async def join_organization(request: Request, body: JoinOrganization,
                                identity: CurrentIdentity) -> None:
        if config.entra is None:
            raise HTTPException(404)
        try:
            await request.app.state.organizations.join(identity, body.invite, body.name)
        except InvalidInvite:
            raise HTTPException(403, "invalid_invite") from None
        except AlreadyMember:
            raise HTTPException(409, "already_member") from None

    # ---- 配信 ----

    @app.get("/v1/broadcasts")
    async def list_broadcasts(request: Request, user: CurrentUser) -> list[Broadcast]:
        return [Broadcast(started_at=r["created_at"], **r)
                for r in await request.app.state.store.live(user)]

    @app.post("/v1/broadcasts", status_code=201)
    async def start_broadcast(request: Request, body: Start, user: CurrentUser) -> Connection:
        store, gateway = request.app.state.store, request.app.state.livekit
        if body.keep_recording and not config.can_record:
            raise HTTPException(409, "recording_unavailable")
        retention = Retention(body.keep_recording, body.recording_days,
                              body.keep_captions, body.captions_days)
        scene = known_scene(body.scene)
        broadcast_id, replaced = await store.create(user, body.language, retention, body.portrait,
                                                    scene, body.topic)
        try:
            for old in replaced:
                await gateway.delete_room(old)
            await gateway.create_room(broadcast_id)
        except Exception:
            await store.end(broadcast_id, "failed")
            raise
        if body.keep_recording:
            request.app.state.recorder.warm_up(broadcast_id)
        return connection(request, broadcast_id, user, "broadcaster", body.language, retention)

    @app.post("/v1/broadcasts/{broadcast_id}/join")
    async def join(request: Request, broadcast_id: Id, body: Enter, user: CurrentUser) -> Connection:
        store, gateway = request.app.state.store, request.app.state.livekit
        try:
            seat = await store.join(broadcast_id, user, body.language)
        except NotFound:
            raise HTTPException(404, "broadcast_ended") from None
        except Full:
            raise HTTPException(409, "broadcast_busy") from None
        except TranslationFull:
            raise HTTPException(409, "translation_full") from None
        if seat.role == "supporter":
            try:
                await call_translator(store, gateway, broadcast_id)
            except Exception:
                # 翻訳がなくても映像と音声はつなぐ。アプリは翻訳なしと表示する
                log.exception("failed to dispatch the translator")
        return connection(request, broadcast_id, user, seat.role, body.language, seat.retention,
                          seat.role == "supporter" and await may_ask(request, user))

    @app.post("/v1/broadcasts/{broadcast_id}/questions")
    async def ask(request: Request, broadcast_id: Id, body: Ask,
                  user: CurrentUser) -> StreamingResponse:
        """映像の1枚についての質問に、AIが答える。通話中の支援者だけが使える。"""
        if not await may_ask(request, user):
            raise HTTPException(403, "assist_unavailable")
        image = body.photo()
        try:
            call = await request.app.state.store.ask(broadcast_id, user,
                                                     config.assist.questions_per_call)
        except NotFound:
            raise HTTPException(404, "broadcast_ended") from None
        except Full:
            raise HTTPException(429, "assist_limit") from None
        try:  # 映っている側に知らせられないときは、AIに送らない
            await request.app.state.livekit.tell(broadcast_id, call["broadcaster_id"], "assist")
        except Exception:
            log.exception("failed to tell the broadcaster about a question")
            raise HTTPException(503, "assist_failed") from None
        return answer(request, assistant.Question(
            image, body.question, assistant.instruction(call["language"], call["scene"])),
            broadcast_id)

    @app.post("/v1/questions")
    async def ask_alone(request: Request, body: AskAlone, user: CurrentUser) -> StreamingResponse:
        """写真1枚についての質問に、AIが答える。通話をせずに、1人で使える。"""
        if not await may_ask(request, user):
            raise HTTPException(403, "assist_unavailable")
        image = body.photo()
        try:
            await request.app.state.store.ask_alone(user, config.assist.questions_per_day)
        except Full:
            raise HTTPException(429, "assist_limit") from None
        return answer(request, assistant.Question(
            image, body.question, assistant.instruction(body.language, known_scene(body.scene)),
            body.turns()), say=aloud(request, body))

    def aloud(request: Request, body: Alone):
        voices = request.app.state.voice
        return (lambda text: voices.say(text, body.language)) if body.aloud and voices else None

    async def hear(request: Request, body: Spoken, user: User) -> str:
        if request.app.state.voice is None or not await may_ask(request, user):
            raise HTTPException(403, "assist_unavailable")
        if body.language not in voice.LOCALES:
            raise HTTPException(409, "voice_language")
        sound = body.pcm()
        try:
            await request.app.state.store.ask_alone(
                user, HEARD_PER_QUESTION * config.assist.questions_per_day, heard=True)
        except Full:
            raise HTTPException(429, "assist_limit") from None
        words = Glossary.load(GLOSSARY, known_scene(body.scene)).words(body.language)
        try:
            text = await request.app.state.voice.hear(sound, body.language, words)
        except voice.VoiceError:
            raise HTTPException(503, "voice_failed") from None
        return text[:QUESTION]

    @app.post("/v1/questions/voice")
    async def ask_by_voice(request: Request, body: Spoken, user: CurrentUser) -> Heard:
        """声の質問を文字にして返す。アプリは、その文を見せてから /v1/questions に送る。"""
        return Heard(text=await hear(request, body, user))

    @app.post("/v1/questions/spoken")
    async def ask_hands_free(request: Request, body: Spoken,
                             user: CurrentUser) -> StreamingResponse:
        """入れたままのマイクが拾った声に応じる。

        最初に {"heard"} で聞き取った文を返し、続けて、写真が要るなら {"photo"}、質問でなければ
        {"ignored"}、写真なしで答えられるなら答えを返す。写真が要るときは、アプリが撮って
        /v1/questions に送る。
        """
        text = await hear(request, body, user)
        question = assistant.Question(
            None, text, assistant.instruction(body.language, known_scene(body.scene), photo=False),
            body.turns())

        async def lines():
            yield json.dumps({"heard": text}, ensure_ascii=False) + "\n"
            if not text:
                yield '{"ignored": true}\n{"done": true}\n'
                return
            answer = request.app.state.assistant.answer(question, say=aloud(request, body))
            async with contextlib.aclosing(answer):
                async for line in answer:
                    yield line

        return stream(lines())

    @app.post("/v1/broadcasts/{broadcast_id}/leave", status_code=204)
    async def leave(request: Request, broadcast_id: Id, user: CurrentUser) -> None:
        await request.app.state.store.leave(broadcast_id, user.id, by_choice=True)
        request.app.state.recorder.poke(broadcast_id)

    @app.post("/v1/broadcasts/{broadcast_id}/end", status_code=204)
    async def end(request: Request, broadcast_id: Id, user: CurrentUser) -> None:
        if await request.app.state.store.end(broadcast_id, "ended", by=user.id):
            request.app.state.recorder.poke(broadcast_id)
            try:
                await request.app.state.livekit.delete_room(broadcast_id)
            except Exception:  # 配信は終わっている。ルームは見回りが閉じる
                log.exception("failed to close the room of %s", broadcast_id)

    # ---- 履歴 ----

    def history_item(row: dict, user: User) -> dict:
        return row | {"started_at": row["created_at"], "mine": row["broadcaster_id"] == user.id}

    async def visible(request: Request, broadcast_id: str, user: User) -> dict:
        rows = await request.app.state.store.history(user, broadcast_id)
        if not rows:
            raise HTTPException(404, "history_not_found")
        return history_item(rows[0], user)

    async def owned(request: Request, broadcast_id: str, user: User) -> None:
        if not (await visible(request, broadcast_id, user))["mine"]:
            raise HTTPException(403, "broadcaster_only")

    @app.get("/v1/history")
    async def list_history(request: Request, user: CurrentUser) -> list[HistoryItem]:
        return [HistoryItem(**history_item(r, user))
                for r in await request.app.state.store.history(user)]

    @app.get("/v1/history/{broadcast_id}")
    async def history_detail(request: Request, broadcast_id: Id, user: CurrentUser) -> HistoryDetail:
        item = await visible(request, broadcast_id, user)
        store, blobs = request.app.state.store, request.app.state.storage
        recordings = await store.recordings(broadcast_id) if item["has_recording"] else []
        report = await store.report(broadcast_id) if item["has_captions"] else None
        return HistoryDetail(
            **item,
            recordings=[Recording(
                state=r["state"] if r["state"] in ("saved", "failed") else "processing",
                started_at=r["started_at"], seconds=r["seconds"],
                url=blobs.url(r["path"]) if blobs and r["state"] == "saved" else None)
                for r in recordings],
            captions=await store.captions(broadcast_id) if item["has_captions"] else [],
            report=Report(state=report["state"], **(report["content"] or {})) if report else None)

    @app.patch("/v1/history/{broadcast_id}", status_code=204)
    async def change_retention(request: Request, broadcast_id: Id, body: ChangeRetention,
                               user: CurrentUser) -> None:
        await owned(request, broadcast_id, user)
        await request.app.state.store.change_retention(broadcast_id, user, {
            name.removesuffix("_days"): days
            for name, days in body.model_dump(exclude_unset=True).items()})
        await purge(request)

    @app.delete("/v1/history/{broadcast_id}", status_code=204)
    async def delete_history(request: Request, broadcast_id: Id, user: CurrentUser) -> None:
        await owned(request, broadcast_id, user)
        await request.app.state.store.change_retention(
            broadcast_id, user, {"recording": 0, "captions": 0})
        await purge(request)

    async def purge(request: Request) -> None:
        try:
            await request.app.state.recorder.purge()
        except Exception:  # 期限は過ぎているので画面には出ない。削除は次の見回りでやり直す
            log.exception("failed to delete expired records; will retry")

    # ---- 内部からの通知 ----

    def agent_claims(headers: Headers, audience: str) -> dict:
        token = headers.get("authorization", "").removeprefix("Bearer ")
        return jwt.decode(token, config.livekit_api_secret, algorithms=["HS256"],
                          audience=audience, options={"require": ["exp", "sub"]})

    def check_agent(request: Request, subject: str, audience: str) -> None:
        """翻訳エージェントか録画係からの要求かを、LiveKitと共通の秘密の値で確かめる。"""
        try:
            claims = agent_claims(request.headers, audience)
        except jwt.InvalidTokenError:
            raise HTTPException(401, "invalid_token") from None
        if claims["sub"] != subject:
            raise HTTPException(403, "wrong_broadcast")

    @app.get("/v1/internal/broadcasts/{broadcast_id}/context")
    async def context(request: Request, broadcast_id: Id) -> Context:
        check_agent(request, broadcast_id, "context")
        try:
            return Context(**await request.app.state.store.context(broadcast_id))
        except NotFound:
            raise HTTPException(404) from None

    @app.get("/v1/internal/broadcasts/{broadcast_id}/connections")
    async def connections(request: Request, broadcast_id: Id) -> Room:
        """翻訳エージェントが、次の発言のための接続を待たせておいてよいか。"""
        check_agent(request, broadcast_id, "connections")
        return Room(roomy=await request.app.state.store.has_room())

    @app.post("/v1/internal/broadcasts/{broadcast_id}/captions", status_code=204)
    async def save_captions(request: Request, broadcast_id: Id,
                            body: Annotated[list[CaptionToSave], Field(max_length=500)]) -> None:
        check_agent(request, broadcast_id, "captions")
        await request.app.state.store.save_captions(broadcast_id, [c.model_dump() for c in body])

    @app.post("/v1/internal/recordings/claim", response_model=RecordingWork,
              responses={204: {"description": "頼む録画がない"}})
    async def claim_recording(request: Request) -> RecordingWork | Response:
        check_agent(request, "recorder", "recorder")
        store, blobs = request.app.state.store, request.app.state.storage
        if blobs is None or (work := await store.claim_recording()) is None:
            return Response(status_code=204)
        return RecordingWork(
            id=work["id"], broadcaster_id=work["broadcaster_id"], portrait=work["portrait"],
            token=request.app.state.livekit.recorder_token(work["broadcast_id"], work["id"]),
            upload_url=blobs.upload_url(work["path"]))

    @app.post("/v1/internal/recordings/{recording_id}")
    async def report_recording(request: Request, recording_id: Id,
                               body: RecordingReport) -> RecordingOrder:
        check_agent(request, "recorder", "recorder")
        try:
            broadcast_id, go_on = await request.app.state.store.report_recording(
                recording_id, body.state, body.seconds, body.bytes)
        except NotFound:  # 録っている間に、履歴が消された
            raise HTTPException(404) from None
        if body.state != "recording":
            log.log(logging.INFO if body.state == "saved" else logging.ERROR,
                    "recording %s of %s: %s (%.0fs)", recording_id, broadcast_id, body.state,
                    body.seconds)
            request.app.state.recorder.poke(broadcast_id)
        return RecordingOrder(go_on=go_on)

    @app.post("/v1/livekit/webhook")
    async def webhook(request: Request) -> Response:
        body = await request.body()
        try:
            event = request.app.state.livekit.read_webhook(
                body.decode(), request.headers.get("authorization", ""))
        except Exception:
            raise HTTPException(401, "invalid_signature") from None
        store, room, person = request.app.state.store, event.room.name, event.participant
        if event.event == "participant_joined":
            await admit(store, request.app.state.livekit, room, person.identity, person.sid)
            await close_ended(store, request.app.state.livekit, {room})
        elif event.event == "participant_left":
            await store.disconnected(room, person.identity, person.sid)
        elif event.event == "room_finished":
            await store.end(room, "room_finished")
        else:
            return Response(status_code=200)
        request.app.state.recorder.poke(room)
        return Response(status_code=200)

    return app


def app_from_env() -> FastAPI:
    """uvicorn --factory api.main:app_from_env で起動する。"""
    logging.basicConfig(level=logging.INFO)
    for noisy in ("azure", "httpx"):  # 1回の通信ごとに記録が増えるのを防ぐ
        logging.getLogger(noisy).setLevel(logging.WARNING)
    return create_app(Config.from_env())
