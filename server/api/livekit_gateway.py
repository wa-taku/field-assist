"""LiveKitの操作をまとめた部分。"""

import datetime

from livekit import api

from .config import Config

# ボタンは画面を選ぶだけ。実際に送れるものは、ここで決めた権限で制限される
SOURCES = {"broadcaster": ["camera", "microphone"], "supporter": ["microphone"]}


class LiveKitGateway:
    def __init__(self, config: Config) -> None:
        self._config = config
        self._api = api.LiveKitAPI(config.livekit_api_url, config.livekit_api_key,
                                   config.livekit_api_secret)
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
        try:
            await self._api.room.delete_room(api.DeleteRoomRequest(room=room))
        except api.TwirpError as e:
            if e.code != "not_found":
                raise

    async def ensure_translator(self, room: str) -> None:
        """翻訳エージェントがまだいなければ呼ぶ。"""
        name = self._config.agent_name
        for d in await self._api.agent_dispatch.list_dispatch(room):
            if d.agent_name == name and not d.state.deleted_at:
                return
        await self._api.agent_dispatch.create_dispatch(
            api.CreateAgentDispatchRequest(agent_name=name, room=room))

    async def rooms(self) -> set[str]:
        response = await self._api.room.list_rooms(api.ListRoomsRequest())
        return {r.name for r in response.rooms}

    async def participants(self, room: str) -> set[str]:
        response = await self._api.room.list_participants(api.ListParticipantsRequest(room=room))
        return {p.identity for p in response.participants}

    def read_webhook(self, body: str, authorization: str) -> api.WebhookEvent:
        return self._webhook.receive(body, authorization)
