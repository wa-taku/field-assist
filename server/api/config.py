import os
from dataclasses import dataclass


@dataclass(frozen=True)
class Config:
    database_url: str
    livekit_url: str       # アプリが接続するURL (wss://...)
    livekit_api_url: str   # サーバーからLiveKitを操作するURL
    livekit_api_key: str
    livekit_api_secret: str
    session_secret: str
    access_code: str
    max_supporters: int = 1        # 1配信あたりの支援者の上限。複数対応のときに上げる
    allowed_origins: tuple[str, ...] = ()
    agent_name: str = "translator"
    reserve_seconds: int = 60      # 入室トークンを渡してから接続するまで席を確保する時間
    reconnect_seconds: int = 60    # 配信者の通信が切れてから配信を終えるまでの猶予

    @classmethod
    def from_env(cls) -> "Config":
        def need(name: str) -> str:
            value = os.environ.get(name, "").strip()
            if not value:
                raise RuntimeError(f"環境変数 {name} が設定されていません")
            return value

        session_secret = need("SESSION_SECRET")
        if len(session_secret) < 32:
            raise RuntimeError("SESSION_SECRET は32文字以上にしてください")
        livekit_url = need("LIVEKIT_URL")
        return cls(
            database_url=need("DATABASE_URL"),
            livekit_url=livekit_url,
            livekit_api_url=os.environ.get("LIVEKIT_API_URL") or livekit_url,
            livekit_api_key=need("LIVEKIT_API_KEY"),
            livekit_api_secret=need("LIVEKIT_API_SECRET"),
            session_secret=session_secret,
            access_code=need("ACCESS_CODE"),
            max_supporters=int(os.environ.get("MAX_SUPPORTERS", "1")),
            allowed_origins=tuple(
                o.strip() for o in os.environ.get("ALLOWED_ORIGINS", "").split(",") if o.strip()),
        )
