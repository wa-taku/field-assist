"""配信の作成・一覧・入室・終了を扱うAPI。"""

import asyncio
import contextlib
import datetime
import logging
from typing import Annotated, Literal

from fastapi import Depends, FastAPI, HTTPException, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, StringConstraints

from . import auth
from .auth import User
from .config import Config
from .livekit_gateway import LiveKitGateway
from .store import Full, NotFound, Store

log = logging.getLogger("api")

Language = Literal["ja", "en", "zh"]
CurrentUser = Annotated[User, Depends(auth.current_user)]
SWEEP_SECONDS = 10


class SignIn(BaseModel):
    access_code: str
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=40)]


class Session(BaseModel):
    user_id: str
    name: str
    token: str


class Enter(BaseModel):
    language: Language


class Connection(BaseModel):
    broadcast_id: str
    role: Literal["broadcaster", "supporter"]
    livekit_url: str
    token: str


class Broadcast(BaseModel):
    id: str
    broadcaster_name: str
    language: Language
    started_at: datetime.datetime
    available: bool  # falseなら「対応中」


async def call_translator(store: Store, livekit: LiveKitGateway, broadcast_id: str) -> None:
    async with store.exclusive(broadcast_id):
        await livekit.ensure_translator(broadcast_id)


async def sweep(store: Store, livekit: LiveKitGateway) -> None:
    """通知が届かなかった場合も含めて、終わった配信を片付け、いなくなった翻訳を呼び直す。"""
    rooms = await livekit.rooms()
    for broadcast_id, users in (await store.joined_since(SWEEP_SECONDS)).items():
        present = await livekit.participants(broadcast_id) if broadcast_id in rooms else set()
        for user_id in users - present:
            await store.leave(broadcast_id, user_id)
        if len(users & present) > 1:
            try:
                await call_translator(store, livekit, broadcast_id)
            except Exception:
                log.exception("failed to dispatch the translator")
    for broadcast_id in await store.abandoned():
        if await store.end(broadcast_id, "abandoned"):
            await livekit.delete_room(broadcast_id)


def create_app(config: Config, livekit: LiveKitGateway | None = None) -> FastAPI:
    @contextlib.asynccontextmanager
    async def lifespan(app: FastAPI):
        app.state.config = config
        app.state.store = store = Store(config)
        app.state.livekit = gateway = livekit or LiveKitGateway(config)
        await store.open()

        async def sweeper() -> None:
            while True:
                await asyncio.sleep(SWEEP_SECONDS)
                try:
                    await sweep(store, gateway)
                except Exception:
                    log.exception("sweep failed")

        task = asyncio.create_task(sweeper())
        try:
            yield
        finally:
            task.cancel()
            await gateway.aclose()
            await store.close()

    app = FastAPI(title="Remote Assist API", lifespan=lifespan)
    app.add_middleware(CORSMiddleware, allow_origins=list(config.allowed_origins),
                       allow_methods=["GET", "POST"], allow_headers=["authorization", "content-type"])

    def connection(request: Request, broadcast_id: str, user: User, role: str,
                   language: str) -> Connection:
        return Connection(
            broadcast_id=broadcast_id, role=role, livekit_url=config.livekit_url,
            token=request.app.state.livekit.token(broadcast_id, user.id, user.name, role, language))

    @app.get("/healthz")
    async def healthz() -> dict:
        return {"ok": True}

    @app.post("/v1/sessions")
    async def sign_in(body: SignIn) -> Session:
        user, token = auth.sign_in(body.access_code, body.name, expected=config.access_code,
                                   secret=config.session_secret)
        return Session(user_id=user.id, name=user.name, token=token)

    @app.get("/v1/broadcasts")
    async def list_broadcasts(request: Request, user: CurrentUser) -> list[Broadcast]:
        return [Broadcast(id=r["id"], broadcaster_name=r["broadcaster_name"],
                          language=r["language"], started_at=r["created_at"],
                          available=r["available"])
                for r in await request.app.state.store.live(user)]

    @app.post("/v1/broadcasts", status_code=201)
    async def start_broadcast(request: Request, body: Enter, user: CurrentUser) -> Connection:
        store, gateway = request.app.state.store, request.app.state.livekit
        broadcast_id, replaced = await store.create(user, body.language)
        try:
            for old in replaced:
                await gateway.delete_room(old)
            await gateway.create_room(broadcast_id)
        except Exception:
            await store.end(broadcast_id, "failed")
            raise
        return connection(request, broadcast_id, user, "broadcaster", body.language)

    @app.post("/v1/broadcasts/{broadcast_id}/join")
    async def join(request: Request, broadcast_id: str, body: Enter, user: CurrentUser) -> Connection:
        store, gateway = request.app.state.store, request.app.state.livekit
        try:
            role = await store.join(broadcast_id, user, body.language)
        except NotFound:
            raise HTTPException(404, "broadcast_ended") from None
        except Full:
            raise HTTPException(409, "broadcast_busy") from None
        if role == "supporter":
            try:
                await call_translator(store, gateway, broadcast_id)
            except Exception:
                # 翻訳がなくても映像と音声はつなぐ。アプリは翻訳なしと表示する
                log.exception("failed to dispatch the translator")
        return connection(request, broadcast_id, user, role, body.language)

    @app.post("/v1/broadcasts/{broadcast_id}/leave", status_code=204)
    async def leave(request: Request, broadcast_id: str, user: CurrentUser) -> None:
        await request.app.state.store.leave(broadcast_id, user.id)

    @app.post("/v1/broadcasts/{broadcast_id}/end", status_code=204)
    async def end(request: Request, broadcast_id: str, user: CurrentUser) -> None:
        if await request.app.state.store.end(broadcast_id, "ended", by=user.id):
            await request.app.state.livekit.delete_room(broadcast_id)

    @app.post("/v1/livekit/webhook")
    async def webhook(request: Request) -> Response:
        try:
            event = request.app.state.livekit.read_webhook(
                (await request.body()).decode(), request.headers.get("authorization", ""))
        except Exception:
            raise HTTPException(401, "invalid_signature") from None
        store, room, person = request.app.state.store, event.room.name, event.participant
        if event.event == "participant_joined":
            await store.connected(room, person.identity, person.sid)
        elif event.event == "participant_left":
            await store.disconnected(room, person.identity, person.sid)
        elif event.event == "room_finished":
            await store.end(room, "room_finished")
        return Response(status_code=200)

    return app


def app_from_env() -> FastAPI:
    """uvicorn --factory api.main:app_from_env で起動する。"""
    logging.basicConfig(level=logging.INFO)
    return create_app(Config.from_env())
