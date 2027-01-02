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

# ---- 通話後の要約と作業報告（先に docs/call-reports.md の「Azureで使う」を行う） ----
# off = 作らない / fake = テスト用 / gemini = 本物
summary_engine = "off"

# ---- AIに聞く（docs/work-assistant.md）。azure は、先に infra/setup の terraform apply で、AIを置いておく ----
# off = 使わない / fake = テスト用 / azure = 本物 / gemini = 本物。画像が国外に残りうるので、顧客の画像には使わない
assist_engine = "azure"
# その質問を声でして、答えを声で聞く。上が off なら使えない。off = 使わない / fake = テスト用 / azure = 本物
assist_voice = "azure"

# ---- 台数 ----
running        = true # falseにすると止まる
api_replicas   = 1    # 2にすると、1つが落ちても使える
agent_replicas = 1    # 1つで同時に5組まで。Geminiの同時接続の上限も合わせて引き上げる（1組につき2本）

# Geminiの同時接続の上限。Google Cloudで引き上げが認められたら、その数に直す
# 20本なら同時に10組まで（翻訳エージェントが1つなら5組）。超える通話は「混み合っています」と断る
# 6で割った数の組までは、次の発言のための接続を待たせておき、訳を早く出す
gemini_connections = 20

# ---- ブラウザ版 ----
# PCのブラウザ（flutter run -d chrome --web-port 8080）から試す間だけ許可する。本番では消す
allowed_origins = ["http://localhost:8080"]

# ---- 録画（docs/setup-terraform.md の6章。先に infra/setup の terraform apply が必要） ----
# recording = {
#   storage_account = "examplerecordings" # 小文字と数字。Azure全体で重複できない
# }

# ---- LiveKit Cloudの代わりに、LiveKitを自社のVMで動かすとき（docs/setup-livekit-vm.md） ----
# livekit_server = {
#   dns_label        = "example-livekit"
#   admin_public_key = "ssh-rsa ..."
#   domain           = "livekit.example.co.jp"
#   certificate      = "livekit" # domain のために購入したApp Service証明書の名前
# }

# ---- デモのときだけ：LiveKitもContainer Appsで動かす。ドメインも証明書も要らない（docs/setup-livekit-demo.md） ----
# 録画と、443番しか通さないネットワークからの通話はできない
# livekit_demo = true

# ---- Microsoft Entra External ID（docs/setup-entra.md） ----
# entra = {
#   tenant_id        = ""
#   tenant_subdomain = ""
#   api_client_id    = ""
#   app_client_id    = ""
# }
