"""LiveKitの操作をまとめた部分。"""

import contextlib
import datetime
import json
import time

import aiohttp
from livekit import api

from .config import Config

# 呼んだ翻訳エージェントを待つ時間。引き受け手が見つからなかったときは、早めに呼び直す
ARRIVAL_SECONDS = 20
UNANSWERED_SECONDS = 5

WAIT_SECONDS = 5  # LiveKitの返事を待つ時間。アプリは15秒で諦めるので、その前に断る

# ボタンは画面を選ぶだけ。実際に送れるものは、ここで決めた権限で制限される
SOURCES = {"broadcaster": ["camera", "microphone"], "supporter": ["microphone"]}


@contextlib.contextmanager
def _already_gone():
    """相手がもういなければ、それでよい。"""
    try:
        yield
    except api.TwirpError as e:
        if e.code != "not_found":
            raise


class LiveKitGateway:
    def __init__(self, config: Config) -> None:
        self._config = config
        self._api = api.LiveKitAPI(config.livekit_api_url, config.livekit_api_key,
                                   config.livekit_api_secret,
                                   timeout=aiohttp.ClientTimeout(total=WAIT_SECONDS))
        self._webhook = api.WebhookReceiver(
            api.TokenVerifier(config.livekit_api_key, config.livekit_api_secret))

    async def aclose(self) -> None:
        await self._api.aclose()

    def token(self, room: str, user_id: str, name: str, role: str, language: str) -> str:
        return (
            api.AccessToken(self._config.livekit_api_key, self._config.livekit_api_secret)
            .with_identity(user_id).with_name(name)
            .with_attributes({"role": role, "language": language})
            .with_ttl(datetime.timedelta(minutes=10))
            .with_grants(api.VideoGrants(
                room_join=True, room=room, can_subscribe=True, can_publish=True,
                can_publish_data=True, can_publish_sources=SOURCES[role],
                can_update_own_metadata=False))
            .to_jwt())

    async def create_room(self, room: str) -> None:
        await self._api.room.create_room(api.CreateRoomRequest(
            name=room, empty_timeout=120, departure_timeout=self._config.reconnect_seconds))

    async def delete_room(self, room: str) -> None:
        with _already_gone():
            await self._api.room.delete_room(api.DeleteRoomRequest(room=room))

    async def remove(self, room: str, user_id: str) -> None:
        with _already_gone():
            await self._api.room.remove_participant(
                api.RoomParticipantIdentity(room=room, identity=user_id))

    async def tell(self, room: str, user_id: str, topic: str) -> None:
        """参加している1人のアプリに知らせる。参加者どうしの通知と違い、送り主のIDが付かない。"""
        await self._api.room.send_data(api.SendDataRequest(
            room=room, data=b"{}", kind=api.DataPacket.Kind.RELIABLE,
            destination_identities=[user_id], topic=topic))

    async def ensure_translator(self, room: str, keep_captions: bool) -> None:
        """翻訳エージェントがいなければ呼ぶ。同時に2つ呼ばないよう、排他して使うこと。"""
        name = self._config.agent_name
        response = await self._api.room.list_participants(api.ListParticipantsRequest(room=room))
        if any(p.kind == api.ParticipantInfo.Kind.AGENT for p in response.participants):
            return
        for d in await self._api.agent_dispatch.list_dispatch(room):
            if d.agent_name != name or d.state.deleted_at:
                continue
            patience = ARRIVAL_SECONDS if d.state.jobs else UNANSWERED_SECONDS
            if time.time() - d.state.created_at / 1e9 < patience:
                return
            # エージェントが途中で落ちると、呼び出しの記録だけが残る。消して呼び直す
            await self._api.agent_dispatch.delete_dispatch(d.id, room)
        await self._api.agent_dispatch.create_dispatch(
            api.CreateAgentDispatchRequest(
                agent_name=name, room=room, metadata=json.dumps({"keep_captions": keep_captions})))

    async def rooms(self) -> set[str]:
        response = await self._api.room.list_rooms(api.ListRoomsRequest())
        return {r.name for r in response.rooms}

    async def participants(self, room: str) -> dict[str, str]:
        """ルームにいる人のIDと、接続ごとに変わるID。"""
        response = await self._api.room.list_participants(api.ListParticipantsRequest(room=room))
        return {p.identity: p.sid for p in response.participants}

    def recorder_token(self, room: str, recording_id: str) -> str:
        """録画係が通話に入るためのもの。ほかの人には見えず、送ることもできない。"""
        return (
            api.AccessToken(self._config.livekit_api_key, self._config.livekit_api_secret)
            .with_identity(recording_id)
            .with_ttl(datetime.timedelta(minutes=10))
            .with_grants(api.VideoGrants(
                room_join=True, room=room, can_subscribe=True, can_publish=False,
                can_publish_data=False, can_update_own_metadata=False, hidden=True,
                recorder=True))  # アプリに「録画中」と出る
            .to_jwt())

    def read_webhook(self, body: str, authorization: str) -> api.WebhookEvent:
        return self._webhook.receive(body, authorization)
