"""LiveKitの操作をまとめた部分。"""

import datetime
import json
import time

from livekit import api
from livekit.protocol import egress, models

from .config import Config
from .store import RecordingInfo

# 呼んだ翻訳エージェントを待つ時間。引き受け手が見つからなかったときは、早めに呼び直す
ARRIVAL_SECONDS = 20
UNANSWERED_SECONDS = 5

# ボタンは画面を選ぶだけ。実際に送れるものは、ここで決めた権限で制限される
SOURCES = {"broadcaster": ["camera", "microphone"], "supporter": ["microphone"]}

_RECORDING_STATES = {
    egress.EGRESS_STARTING: "recording", egress.EGRESS_ACTIVE: "recording",
    egress.EGRESS_ENDING: "stopping",
    egress.EGRESS_COMPLETE: "saved", egress.EGRESS_LIMIT_REACHED: "saved"}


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

    # ---- 録画 ----

    async def recordings(self, room: str) -> list[RecordingInfo]:
        response = await self._api.egress.list_egress(egress.ListEgressRequest(room_name=room))
        return [_recording(i) for i in response.items]

    async def start_recording(self, room: str, broadcaster_id: str, portrait: bool) -> RecordingInfo:
        """配信者の映像と全員の声を、1つのMP4に録る。左が原音、右が翻訳音声。"""
        if not self._config.can_record:
            raise RuntimeError("このLiveKitでは録画できません")
        width, height = (720, 1280) if portrait else (1280, 720)
        now = datetime.datetime.now(datetime.UTC)
        output = egress.Output(file=egress.FileOutput(
            file_type=egress.EncodedFileType.MP4, filepath=f"{room}/{now:%Y%m%dT%H%M%S}.mp4",
            disable_manifest=True))
        storage = self._config.storage
        if storage.endpoint is None:
            # 毎回、保存先を渡す。エミュレーターのときは、録画サーバー側に設定しておく
            output.storage.azure.CopyFrom(egress.AzureBlobUpload(
                account_name=storage.account, account_key=storage.key,
                container_name=storage.container))
        info = await self._api.egress.start_egress(egress.StartEgressRequest(
            room_name=room,
            media=egress.MediaSource(
                participant_video=egress.ParticipantVideo(identity=broadcaster_id),
                audio=egress.AudioConfig(routes=[
                    egress.AudioRoute(participant_kind=models.ParticipantInfo.Kind.STANDARD,
                                      channel=egress.AUDIO_CHANNEL_LEFT),
                    egress.AudioRoute(participant_kind=models.ParticipantInfo.Kind.AGENT,
                                      channel=egress.AUDIO_CHANNEL_RIGHT)])),
            advanced=egress.EncodingOptions(
                width=width, height=height, framerate=30, video_codec=models.VideoCodec.H264_MAIN,
                video_bitrate=2500, audio_codec=models.AudioCodec.AAC, audio_bitrate=128,
                audio_frequency=48000),
            outputs=[output]))
        return _recording(info)

    async def stop_recording(self, id: str) -> None:
        try:
            await self._api.egress.stop_egress(egress.StopEgressRequest(egress_id=id))
        except api.TwirpError as e:
            if e.code not in ("failed_precondition", "not_found"):  # すでに終わっている
                raise

    def read_webhook(self, body: str, authorization: str) -> api.WebhookEvent:
        return self._webhook.receive(body, authorization)


def _recording(info: egress.EgressInfo) -> RecordingInfo:
    state, error = _RECORDING_STATES.get(info.status, "failed"), info.error
    file = info.file_results[0] if info.file_results else egress.FileInfo()
    if info.backup_storage_used:
        # 決めた保存先に届いていないため、保存できたものとして扱わない
        state, error = "failed", "the file went to the backup storage; delete it there"
    outputs = info.egress.outputs
    return RecordingInfo(
        id=info.egress_id, state=state, error=error,
        path=outputs[0].file.filepath if outputs else file.filename,
        seconds=file.duration / 1e9 or None, bytes=file.size or None)
