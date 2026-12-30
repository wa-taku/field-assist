# 手元のPCで動かして試す

サーバーをPCで動かし、**同じWi-Fiにつないだ2台**で、通話と翻訳を試す手順です。初めての人は、1章から順に進めてください。

- サインインは開発用の共通コードを使います。映像と音声の中継（LiveKit）もPCの中で動くので、外部サービスの登録は要りません。
- 1章は、Google Cloudがなくても試せます。料金もかかりません。
- 離れた場所どうしで試すときは、サーバーを[Azureに置きます](setup-terraform.md)。

## 用意するもの

- Rancher Desktop か [Docker Desktop](https://www.docker.com/products/docker-desktop/) を入れたPC。WindowsでもMacでも使えます。会社のPCで使うときや、Docker Desktopを使えないときは、[5章](#5-docker-desktopを使えないとき)を先に読んでください
- [Flutter](https://docs.flutter.dev/get-started/install) 3.50以降（アプリを作るため）
- 端末2台。Android、iPhone、PCのブラウザのどれでもかまいません
- イヤホン2つ
- 課金を有効にしたGoogle Cloudのプロジェクト（2章から）

## 1. テスト用の翻訳で、通話を確かめる

### サーバーを起動する

1. GitHubで `main` ブランチを開き、「Code」→「Download ZIP」で保存して展開します。
2. `server/.env.example` をコピーして `server/.env` を作り、次の4つを入れます。ほかは変えません。

   | 項目 | 値 |
   |---|---|
   | `HOST_IP` | PCのIPアドレス。Windowsは `ipconfig` の「IPv4 アドレス」、Macは `ipconfig getifaddr en0` で出る値 |
   | `LIVEKIT_API_SECRET` | 下のコマンドで出る値 |
   | `SESSION_SECRET` | 同じコマンドをもう一度実行して出る、別の値 |
   | `ACCESS_CODE` | サインインに使うコード。自分で決める |

   ```sh
   docker run --rm python:3.13-slim python -c "import secrets; print(secrets.token_hex(32))"
   ```

3. `server` フォルダで起動します。ファイアウォールやローカルネットワークの確認が出たら、許可します（Windowsでは「プライベートネットワーク」）。

   ```sh
   docker compose up --build
   ```

4. 端末のブラウザで `http://（HOST_IP）:8000/healthz` を開きます。`{"ok":true}` と出れば、PCに届いています。出ないときは、同じWi-Fiか、ファイアウォールを確認します。

### アプリを入れる

`app` フォルダで、使う端末に合わせて実行します。

| 端末 | 手順 |
|---|---|
| Android（7以降） | Android Studioを入れたPCで `flutter build apk --release` を実行し、できた `build/app/outputs/flutter-apk/app-release.apk` を端末に送って開く。USBでつないで `flutter run` でもよい |
| iPhone（15以降） | MacとXcodeが必要。[iPhone版の手順](setup-ios.md)に進む |
| PCのブラウザ | `flutter run -d chrome --web-port 8080` |

AndroidでAPKを開くとき、「この提供元のアプリを許可」を求められたら許可します。Play プロテクトの確認が出たら、詳細を開いてインストールを選びます。ストアを通さない試験用のアプリなので出る表示です。試験用の署名なので、このAPKはストアには出せません。

### 通話する

1. アプリを開き、接続先で「ローカル」を選んで、サーバーのURL `http://（HOST_IP）:8000` を入れ、「接続する」を押します。名前と `ACCESS_CODE` を入れてサインインします。
2. 1台で「配信する」、もう1台で「配信を見る」を選びます。**言語は別々にします。** 同じ言語どうしでは翻訳しません。

映像が映り、話すと決まった文と電子音が返れば成功です。画面にも「テスト用の翻訳」と出ます。

## 2. 本物の翻訳に切り替える

1. [Google Cloud CLI](https://cloud.google.com/sdk/docs/install) を入れ、次を実行します。

   ```sh
   gcloud auth login
   gcloud config set project （プロジェクトID）
   gcloud services enable aiplatform.googleapis.com
   gcloud auth application-default login
   gcloud auth application-default set-quota-project （プロジェクトID）
   ```

   ブラウザでのログインは2回あります。1回目はgcloudの操作用、2回目は翻訳エージェントがGeminiにつなぐための認証です。

2. `server/.env` の「翻訳」の部分を、次のように直します。下の2行がないと、認証ファイルが読み込まれず、訳が出ません。

   ```sh
   TRANSLATION_ENGINE=gemini
   GOOGLE_CLOUD_PROJECT=（プロジェクトID）
   COMPOSE_PATH_SEPARATOR=:
   COMPOSE_FILE=compose.yaml:compose.gemini.yaml
   ```

   Windowsでは、次の行も加えます。

   ```sh
   GOOGLE_CREDENTIALS_FILE=C:/Users/（ユーザー名）/AppData/Roaming/gcloud/application_default_credentials.json
   ```

3. 起動し直します。1章と同じコマンドです。

   ```sh
   docker compose up --build
   ```

これまでの `docker compose -f compose.yaml -f compose.gemini.yaml …` というコマンドも、そのまま使えます。

翻訳の料金は、2人が通話している間、最大で1時間あたり約$4.4です（$0.0368/分 × 2方向）。話していなくても、かかる場合があります。使わない間はアプリの「翻訳」ボタンで止め、試し終わったら通話を終えてください。

用語と、配信の前に選べる作業の場面は `server/glossary.json` に登録します。いまの内容は仮のものです。場面を増やしても、アプリの更新は要りません。

## 3. 確かめること

**2人は別の部屋に分かれてください。** 同じ部屋だと、相手の生の声や、もう1台から出た訳をマイクが拾い、正しく確かめられません。

配信の前に「作業の内容」で場面を選ぶと、その場面の用語と説明が翻訳に渡ります。今日の作業も短く書けます。通話の途中では変えられません。書いた内容は翻訳のためGoogleに送られ、通話が終わるとサーバーから消えます。

| 確かめること | 見るところ |
|---|---|
| 訳の正しさ | 数値、単位、「〜しないでください」、専門用語が正しく伝わるか |
| 訳の速さ | 話し終えてから、訳が聞こえるまでの時間が作業に使えるか |
| 訳の聞き取りやすさ | 元の声と訳の音量のバランス |
| スピーカーでの会話 | イヤホンを外したとき、出た訳がもう一度翻訳されないか |
| 現場の騒音 | 機械の音がある場所でも、聞き取られるか |
| 長めの通話 | 30分ほど続けて、途切れや端末の発熱がないか |
| 画面を消したとき（Android） | 配信する側の電源ボタンを押して5分ほど待っても、映像、音声、訳が続くか。ほかのアプリを開いたときも同じか。通話を終えると「通話中です」の通知が消えるか |
| 電話に出たとき | 配信する側が電話に出ると、見る側に「相手は保留中です」と出るか。切ると、消えて音声が戻るか |
| カメラを使うアプリを開いたとき（Android） | 配信する側がカメラのアプリを開くと、見る側に「映像が届いていません」と出るか。閉じると、数秒で映像が戻るか |

端末のメーカーによっては、電池を節約する独自の機能が、画面を消した後のアプリを止めることがあります。止まったときは、端末の設定で、このアプリの電池の使用を「制限なし」にしてください。機種名も控えておくと、対応する機種を決めるときに役立ちます。

うまくいかないときは [うまくいかないとき](troubleshooting.md)、訳の正しさを数字で比べたいときは [翻訳の品質を測る](measure-translation.md) を見てください。

## 4. ほかの機能を試す

### 録画と字幕を残す

`server/.env.example` の「録画の保存先」に従って設定します。保存先は、このPCの中か、Azure Blob Storageです。Azureに置いたサーバーで使うときは [Terraformの手順](setup-terraform.md#6-録画を使う) に進みます。

- 録画には、ストレージのアクセスキーが必要です。ほかのデータと同じアカウントを使わないでください。
- Azureの「BLOBの論理的な削除」が有効だと、アプリで消した録画も、設定した日数だけAzureに残ります。Terraformの手順では無効にして作ります。
- 録画をPCの中に保存するときは、Androidのビルドの前に環境変数 `ORG_GRADLE_PROJECT_allowHttp=true` を設定します。暗号化されていない接続での再生は、通常は止めているためです。
- **前の版のサーバーで録画を試していたとき**：`docker compose up --build --remove-orphans` で起動すると、使わなくなった録画サーバー（egress）とValkeyが消えます。

### 要約と作業報告、AIに聞く

どちらも、費用のかからないテスト用か、手元のPCで動かすAIで試せます。

- [通話後の要約と作業報告](call-reports.md#本物のgeminiで試す)
- [AIに聞く](work-assistant.md#手元のpcで無料で試す)

### LiveKit Cloudにつなぐ

会社でLiveKit Cloudを契約できないときは、[自社のVMで動かしたLiveKit](setup-livekit-vm.md#4-b-用意されたvmに手で入れる)にも同じようにつなげます。

1. [LiveKit Cloud](https://cloud.livekit.io/) でプロジェクトを作ります。
2. プロジェクトの設定で、**エージェントの監視機能（Agent observability）を無効にします。** 有効のままだと、録音や字幕が国外に保存されることがあります（エージェントのコードでも止めています）。
3. `.env` の `COMPOSE_PROFILES`、`HOST_IP`、`LIVEKIT_API_SECRET` を消し、Cloudの `LIVEKIT_URL`、`LIVEKIT_API_KEY`、`LIVEKIT_API_SECRET` を入れて起動し直します。

Cloudからの通知（Webhook）は手元のPCに届きませんが、APIが2秒ごとに様子を見に行くので、そのまま動きます。APIはPCの中にあるので、アプリを使えるのは同じWi-Fiの中だけです。

## 5. Docker Desktopを使えないとき

Docker Desktopは、従業員250人以上、または年間売上1,000万ドル以上の会社で使うには、有料の契約が必要です[^docker]。代わりの方法は2つあります。

| 方法 | 向いている場合 | 必要なもの |
|---|---|---|
| **A. Azureに置く** | 会社のPCに何も入れられない。離れた場所とも試したい | Azureの契約とLiveKit Cloud。手順は [setup-terraform.md](setup-terraform.md)。作業はブラウザのCloud Shellで済む |
| **B. Rancher Desktop** | 会社のPCで動かしたい | Windows 11（WSLを使う）か、macOS 13以降（Apple SiliconでもIntelでもよい）。入れるときの管理者権限[^rancher-install]。メモリ8GB・CPU 4コア以上を推奨 |

Rancher Desktopは無料で、会社でも使えます（Apache License 2.0）[^rancher-license]。Docker Desktopとは同時に動かせないので、先に終了しておきます。入れた後は、この手順書の `docker` と `docker compose` のコマンドをそのまま使えます。

### Macに入れる

1. [Rancher Desktop](https://github.com/rancher-sandbox/rancher-desktop/releases) の**1.25.0以降**のDMGを入れます。Apple Silicon（M1以降）は `aarch64`、Intelは `x86_64` です。
2. 最初の画面で、Container Engineに `dockerd (moby)` を選び、Kubernetesをオフにします。
3. ターミナルを開き直し、`docker compose version` で版が出ることを確かめます。
4. **以前の版から更新したとき**は、次を実行してRancher Desktopを起動し直します。古い設定が残り、映像と音声用の通信（UDP）が届かないためです[^rancher-udp]。新しく入れたときは要りません。

   ```sh
   ~/.rd/bin/rdctl set --experimental.virtual-machine.ssh-port-forwarder=false
   ```

この後は1章に進みます。使う部品は、すべてApple Siliconに対応しています。`.env` のGoogle Cloudの認証ファイルの場所は、Macでは指定しなくて済みます。

- 有線LANなどで `ipconfig getifaddr en0` が何も返さないときは、「システム設定」→「ネットワーク」でIPアドレスを確かめます。
- 端末から届かないときは、「システム設定」→「ネットワーク」→「ファイアウォール」と、「プライバシーとセキュリティ」→「ローカルネットワーク」で、Rancher Desktopが止められていないかを確かめます。

### Windowsに入れる

1. 管理者のPowerShellで `wsl --install` を実行し、再起動します。
2. [Rancher Desktop](https://github.com/rancher-sandbox/rancher-desktop/releases) の**1.25.0以降**を入れます。それより前の版では、スマートフォンから映像と音声用の通信（UDP）が届きません[^rancher-udp]。
3. 入れるときは、**「すべてのユーザー」用（per-machine）を選び**、Privileged Serviceも入れます。自分だけに入れると、サーバーにつなげるのがそのPCだけになり、スマートフォンからつながりません[^rancher-install]。
4. 設定で、Container Engineに `dockerd (moby)` を選び、Kubernetesをオフにします。

### 知っておくこと

> **確認の範囲:** Rancher Desktopそのものでは、MacでもWindowsでも、まだ動かしていません。Macについては、部品がApple Siliconに対応していることと、Rancher Desktopの設定で同じWi-Fiの端末から届くようになっていることを、公開されている情報で確かめました。UDPを閉じた環境では、残りの通信（TCPの7880番と7881番）だけで通話できることを確認しました。

- **社内のWi-Fi**では、端末どうしの通信を止めていることがあります。1章の `healthz` の確認でつながらないときは、Aを使うか、ネットワークの管理者に相談してください。
- **Podman Desktop**は勧めません。Windowsでは、同じWi-Fiのほかの端末から届かないという問題が残っています[^podman]。
- **Colima**（Mac用）も勧めません。最初の設定ではUDPが届かず、同じWi-Fiの端末から届くかも確認できませんでした。

[^docker]: [Docker Desktop license agreement](https://docs.docker.com/subscription/desktop-license/)
[^rancher-install]: [Rancher Desktop: Installation](https://github.com/rancher-sandbox/docs.rancherdesktop.io/blob/main/docs/getting-started/installation.md)
[^rancher-license]: [Rancher Desktop: LICENSE](https://github.com/rancher-sandbox/rancher-desktop/blob/main/LICENSE)
[^rancher-udp]: [Rancher Desktop 1.25.0のリリースノート](https://github.com/rancher-sandbox/rancher-desktop/releases/tag/v1.25.0)
[^podman]: [Podman: Support accessing Podman services from Windows LAN](https://github.com/podman-container-tools/podman/issues/19890)
