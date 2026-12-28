# Azureで動かすときの設定。書き換えてmainに入れると、CI/CDが反映する
# 秘密の値は書かない。Key Vaultに入れる（docs/setup-terraform.md）

# ---- LiveKit Cloud（Settings → API keys の値。シークレットはKey Vaultへ） ----
livekit_cloud = {
  url     = "wss://remote-assist-test-cvcsnnc9.livekit.cloud"
  api_key = "APIPtd7wUKQAGpQ"
}

# ---- 翻訳 ----
# fake = テスト用の決まった文を返す / gemini = 本物の翻訳
translation_engine = "gemini"

# ---- 台数 ----
running        = true # falseにすると止まる
api_replicas   = 1    # 2にすると、1つが落ちても使える
agent_replicas = 1    # 1つで同時に5組まで。Geminiの同時接続の上限も引き上げる（1組につき6本）

# ---- ブラウザ版 ----
# PCのブラウザ（flutter run -d chrome --web-port 8080）から試す間だけ許可する。本番では消す
allowed_origins = ["http://localhost:8080"]

# ---- 録画を使うとき（LiveKit Cloudの代わりに、自社のVMで動かす） ----
# livekit_server = {
#   dns_label        = "example-livekit"
#   storage_account  = "examplerecordings"
#   admin_public_key = "ssh-rsa ..."
#   domain           = "livekit.example.co.jp"
# }

# ---- Microsoft Entra External ID（docs/setup-entra.md） ----
# entra = {
#   tenant_id        = ""
#   tenant_subdomain = ""
#   api_client_id    = ""
#   app_client_id    = ""
# }
