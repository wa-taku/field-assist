import os
from collections.abc import Mapping
from dataclasses import dataclass, field


@dataclass(frozen=True)
class EntraConfig:
    """Microsoft Entra External ID の外部テナントと、登録した2つのアプリ。"""

    subdomain: str       # xxxx.ciamlogin.com の xxxx
    tenant_id: str
    api_client_id: str   # このAPIのアプリ登録
    app_client_id: str   # スマートフォンアプリのアプリ登録

    @property
    def discovery_url(self) -> str:
        return (f"https://{self.subdomain}.ciamlogin.com/{self.tenant_id}"
                "/v2.0/.well-known/openid-configuration")


@dataclass(frozen=True)
class StorageConfig:
    """録画を置くAzure Blob Storage。"""

    account: str
    key: str
    container: str = "recordings"
    endpoint: str | None = None         # エミュレーター（Azurite）を使うときだけ指定する
    public_endpoint: str | None = None  # 同上。アプリから見えるURL


@dataclass(frozen=True)
class SummaryConfig:
    """通話の要約と作業報告を作るモデル。"""

    engine: str = "fake"            # fake、gemini、local のどれか
    project: str = ""               # Google Cloudのプロジェクト
    model: str = "gemini-helium"
    location: str = "global"
    url: str = ""                   # local のときの、OpenAI互換の窓口（http://localhost:11434/v1 など）


def summary_config(env: Mapping[str, str]) -> SummaryConfig | None:
    get = lambda name: env.get(name, "").strip()
    engine = get("SUMMARY_ENGINE") or "off"
    if engine not in ("off", "fake", "gemini", "local"):
        raise RuntimeError("SUMMARY_ENGINE には off、fake、gemini、local のどれかを設定してください")
    if engine == "off":
        return None
    if engine == "gemini" and not get("GOOGLE_CLOUD_PROJECT"):
        raise RuntimeError("Geminiを使うには GOOGLE_CLOUD_PROJECT が必要です")
    if engine == "local" and not (get("SUMMARY_URL") and get("SUMMARY_MODEL")):
        raise RuntimeError("ローカルLLMを使うには SUMMARY_URL と SUMMARY_MODEL が必要です")
    return SummaryConfig(engine=engine, url=get("SUMMARY_URL").rstrip("/"), project=get("GOOGLE_CLOUD_PROJECT"),
                         model=get("SUMMARY_MODEL") or SummaryConfig.model,
                         location=get("SUMMARY_LOCATION") or SummaryConfig.location)


AZURE_MODEL = "gpt-6-luna"  # infra/setup/azure_ai.tf が置くモデルの名前


@dataclass(frozen=True)
class AssistConfig:
    """映像の1枚についての質問に答えるモデル。"""

    engine: str = "fake"            # fake、azure、gemini、local のどれか
    project: str = ""               # Google Cloudのプロジェクト
    model: str = "gemini-4-hydrogen"
    location: str = "global"
    url: str = ""                   # azure と local のときの、OpenAI互換の窓口
    client_id: str = ""             # azure につなぐ、サーバーのID
    token: str = field(default="", repr=False)  # 手元のPCからazureを試すときの、一時的なトークン
    questions_per_call: int = 30    # 1回の通話で聞ける回数
    questions_per_day: int = 100    # 通話をせずに、1人が1日に聞ける回数


def assist_config(env: Mapping[str, str]) -> AssistConfig | None:
    get = lambda name: env.get(name, "").strip()
    engine = get("ASSIST_ENGINE") or "off"
    if engine not in ("off", "fake", "azure", "gemini", "local"):
        raise RuntimeError(
            "ASSIST_ENGINE には off、fake、azure、gemini、local のどれかを設定してください")
    if engine == "off":
        return None
    if engine == "gemini" and not get("GOOGLE_CLOUD_PROJECT"):
        raise RuntimeError("Geminiを使うには GOOGLE_CLOUD_PROJECT が必要です")
    if engine == "azure":
        if not get("ASSIST_URL").startswith("https://"):
            raise RuntimeError("AzureのAIを使うには、https:// で始まる ASSIST_URL が必要です")
        if not (get("AZURE_CLIENT_ID") or get("ASSIST_TOKEN")):
            raise RuntimeError("AzureのAIを使うには AZURE_CLIENT_ID か ASSIST_TOKEN が必要です")
    if engine == "local" and not (get("ASSIST_URL") and get("ASSIST_MODEL")):
        raise RuntimeError("ローカルLLMを使うには ASSIST_URL と ASSIST_MODEL が必要です")
    return AssistConfig(engine=engine, project=get("GOOGLE_CLOUD_PROJECT"),
                        model=get("ASSIST_MODEL") or (
                            AZURE_MODEL if engine == "azure" else AssistConfig.model),
                        location=get("ASSIST_LOCATION") or AssistConfig.location,
                        url=get("ASSIST_URL").rstrip("/"), client_id=get("AZURE_CLIENT_ID"),
                        token=get("ASSIST_TOKEN"))


@dataclass(frozen=True)
class VoiceConfig:
    """「1人で聞く」の、声での質問と答えの読み上げ。"""

    engine: str = "fake"  # fake か azure
    url: str = ""         # azure の窓口。https://（名前）.cognitiveservices.azure.com
    resource_id: str = ""  # azure の資源のID。読み上げの窓口が求める
    client_id: str = ""   # azure につなぐ、サーバーのID
    token: str = field(default="", repr=False)  # 手元のPCからazureを試すときの、一時的なトークン


def voice_config(env: Mapping[str, str]) -> VoiceConfig | None:
    get = lambda name: env.get(name, "").strip()
    engine = get("ASSIST_VOICE") or "off"
    if engine not in ("off", "fake", "azure"):
        raise RuntimeError("ASSIST_VOICE には off、fake、azure のどれかを設定してください")
    if engine == "off" or assist_config(env) is None:
        return None
    if engine == "azure":
        if not get("SPEECH_URL").startswith("https://") or not get("SPEECH_RESOURCE_ID"):
            raise RuntimeError("Azureの声を使うには、https:// で始まる SPEECH_URL と "
                               "SPEECH_RESOURCE_ID が必要です")
        if not (get("AZURE_CLIENT_ID") or get("SPEECH_TOKEN")):
            raise RuntimeError("Azureの声を使うには AZURE_CLIENT_ID か SPEECH_TOKEN が必要です")
    return VoiceConfig(engine=engine, url=get("SPEECH_URL").rstrip("/"),
                       resource_id=get("SPEECH_RESOURCE_ID"), client_id=get("AZURE_CLIENT_ID"),
                       token=get("SPEECH_TOKEN"))


@dataclass(frozen=True)
class Config:
    database_url: str
    livekit_url: str       # アプリが接続するURL (wss://...)
    livekit_api_url: str   # サーバーからLiveKitを操作するURL
    livekit_api_key: str
    livekit_api_secret: str
    # ログインの方式。どちらか一方だけを設定する
    entra: EntraConfig | None = None
    access_code: str | None = None  # 開発用
    session_secret: str = ""        # 開発用のログインで使う
    storage: StorageConfig | None = None  # 録画の保存先
    # 録画係を動かすContainer AppsのジョブのIDと、それを起動するためのID（マネージドID）。
    # なければ、常に動いている録画係に任せる
    recorder_job: str | None = None
    identity_client_id: str = ""
    summary: SummaryConfig | None = None  # なければ、要約と作業報告を作らない
    assist: AssistConfig | None = None  # なければ、「AIに聞く」を使えない
    voice: VoiceConfig | None = None    # なければ、「1人で聞く」で声を使えない
    max_supporters: int = 1        # 1配信あたりの支援者の上限。複数対応のときに上げる
    # 同時に翻訳できる通話の数。Geminiの同時接続の上限を超えると、通話中の全員の訳が抜けるため。0なら制限しない
    max_translated_calls: int = 0
    # Geminiに同時に開ける接続の数。余裕がなくなると、翻訳エージェントが次の発言のための接続を待たせなくなる。
    # 0なら、いつも待たせる
    gemini_connections: int = 0
    allowed_origins: tuple[str, ...] = ()
    agent_name: str = "translator"
    reserve_seconds: int = 60      # 入室トークンを渡してから接続するまで席を確保する時間
    reconnect_seconds: int = 60    # 通信が切れてから、配信や録画を終えるまでの猶予
    sweep_seconds: float = 10      # 通知の漏れを補う見回りの間隔
    settle_seconds: float = 10     # 状態が変わった直後は、通知の行き違いを避けるため見回りで触らない
    purge_seconds: float = 300     # 期限の過ぎた録画と字幕を消す間隔
    report_seconds: float = 10     # まとめる通話がないかを見る間隔
    report_wait_seconds: float = 30  # 通話が終わってから、残りの字幕が届くのを待つ時間

    @property
    def can_record(self) -> bool:
        return self.storage is not None

    @classmethod
    def from_env(cls) -> "Config":
        def get(name: str) -> str:
            return os.environ.get(name, "").strip()

        def need(name: str) -> str:
            if not (value := get(name)):
                raise RuntimeError(f"環境変数 {name} が設定されていません")
            return value

        livekit_url = need("LIVEKIT_URL")
        return cls(
            database_url=need("DATABASE_URL"),
            livekit_url=livekit_url,
            livekit_api_url=get("LIVEKIT_API_URL") or livekit_url,
            livekit_api_key=need("LIVEKIT_API_KEY"),
            livekit_api_secret=need("LIVEKIT_API_SECRET"),
            storage=StorageConfig(
                account=get("AZURE_STORAGE_ACCOUNT"), key=need("AZURE_STORAGE_KEY"),
                container=get("RECORDING_CONTAINER") or "recordings",
                endpoint=get("AZURE_BLOB_ENDPOINT") or None,
                public_endpoint=get("AZURE_BLOB_PUBLIC_ENDPOINT") or None,
            ) if get("AZURE_STORAGE_ACCOUNT") else None,
            recorder_job=get("RECORDER_JOB") or None,
            identity_client_id=need("AZURE_CLIENT_ID") if get("RECORDER_JOB") else "",
            summary=summary_config(os.environ),
            assist=assist_config(os.environ),
            voice=voice_config(os.environ),
            max_supporters=int(get("MAX_SUPPORTERS") or 1),
            max_translated_calls=int(get("MAX_TRANSLATED_CALLS") or 0),
            gemini_connections=int(get("GEMINI_CONNECTIONS") or 0),
            allowed_origins=tuple(
                o.strip() for o in get("ALLOWED_ORIGINS").split(",") if o.strip()),
            sweep_seconds=float(get("SWEEP_SECONDS") or 10),
            **cls._login(get, need),
        )

    @staticmethod
    def _login(get, need) -> dict:
        if get("ENTRA_TENANT_ID"):
            if get("ACCESS_CODE"):
                # 共通のコードが残っていると、Entraを通らずに入れてしまう
                raise RuntimeError("ENTRA_TENANT_ID と ACCESS_CODE は、どちらか一方だけを設定してください")
            return {"entra": EntraConfig(
                subdomain=need("ENTRA_TENANT_SUBDOMAIN"), tenant_id=need("ENTRA_TENANT_ID"),
                api_client_id=need("ENTRA_API_CLIENT_ID"),
                app_client_id=need("ENTRA_APP_CLIENT_ID"))}
        secret = need("SESSION_SECRET")
        if len(secret) < 32:
            raise RuntimeError("SESSION_SECRET は32文字以上にしてください")
        return {"access_code": need("ACCESS_CODE"), "session_secret": secret}
