# field-assist

作業者がスマートフォンで現場の映像を配信し、離れた支援者がそれを見ながら、互いの言語のまま会話できるサービスです。話した内容は、翻訳された音声と字幕で相手に届きます。通話をせずに、作業者が撮った写真について、文字か声でAIに聞くこともできます。

いまは試作の段階で、**1対1の通話**、**78言語**（Gemini 4 Live Translateの対応言語すべて）から話す言語を選べます。AIに聞く機能は、通話中の支援者用と、1人で使う作業者用があります。答えも、選んだ言語で返します。作業者用は、ボタンを押さずに話すだけでも使えます（[初期設定では使えません](docs/work-assistant.md)）。画面の文言も、選んだ言語で出ます。本物の翻訳で試したのは日本語・英語・中国語だけです。ほかの75言語の画面の訳は、その言語を話す人の確認をまだ受けていません。設計と選定の理由は [docs/architecture-study.md](docs/architecture-study.md) にあります。

| フォルダ | 内容 |
|---|---|
| `app/` | スマートフォンアプリ（Flutter）。配信者と支援者で共通 |
| `server/api/` | 配信、録画と字幕の履歴、サインインを扱うAPI |
| `server/agent/` | 音声を翻訳するエージェント |
| `server/recorder/` | 録画係。通話に見えない参加者として入り、録画を保存先に送る |
| `infra/` | Azure東日本にサーバー一式を作るTerraformのコード。手順は [docs/setup-terraform.md](docs/setup-terraform.md) |
| `ci/`、`.github/workflows/`、`azure-pipelines.yml` | テストとAzureへの反映（CI/CD）。手順は [docs/ci-cd.md](docs/ci-cd.md) |
| `server/livekit/` | LiveKitを、自社のVMで動かすための設定。Terraformが読み込む |
| `docs/` | 検討書と手順書。クラウドへの移行は [docs/cloud-migration.md](docs/cloud-migration.md)、録画・LiveKitの自前構築・監視・障害対応は [docs/production.md](docs/production.md)、壊れた入力や停止を与えた試験の結果は [docs/failure-behavior.md](docs/failure-behavior.md)、圏外のときの動きは [docs/offline.md](docs/offline.md) |
| `poc/translation/` | 翻訳の品質を比べるための道具 |
| `poc/vision/` | 映像を見て答える作業支援AIのモデルを、写真で比べるための道具 |

## サーバーを動かす

初めて試すときは、[通話と翻訳の試し方](docs/trial.md) の順に進めると、必要な準備だけで済みます。

サーバーは、手元のPC（WindowsかMac）でも、Azureでも動きます。同じプログラムで、設定だけが違います（[違いと移し方](docs/cloud-migration.md#2-クラウドとローカルの切り替え)）。ここでは手元のPCで動かします。[Rancher Desktop](docs/trial.md#5-docker-desktopを使えないとき) か [Docker Desktop](https://www.docker.com/products/docker-desktop/) が必要です。

1. `server/.env.example` をコピーして `server/.env` を作り、コメントに従って値を入れます。スマートフォンから試すときは、`HOST_IP` をPCのIPアドレスにします。
2. `server` フォルダで起動します。

   ```sh
   docker compose up --build
   ```

最初は**テスト用の翻訳**で動きます。何を話しても決まった文と電子音が返るので、Google Cloudの設定なしで、通話と画面の動きを確認できます。アプリにも「テスト用の翻訳」と表示されます。

### 本物の翻訳に切り替える

1. [Google Cloud CLI](https://cloud.google.com/sdk/docs/install) を入れ、[試し方の手順書](docs/trial.md#2-本物の翻訳に切り替える)の2章の1にあるコマンドを順に実行します。
2. `.env` の「翻訳」のコメントに従って、`TRANSLATION_ENGINE`、`GOOGLE_CLOUD_PROJECT`、`COMPOSE_FILE` などを直します。
3. 同じ `docker compose up --build` で起動し直します。

翻訳の料金は、支援者が入室している間、話していなくてもかかる場合があります。使わない間は、アプリの「翻訳」ボタンで止められます。

用語と、配信の前に選べる作業の場面は `server/glossary.json` に登録します。いまの内容は仮のものです。場面を増やしても、アプリの更新は要りません。

### LiveKit Cloudにつなぐ

最初の設定では、LiveKitもPCの中で動きます。Cloudを使うときは次のようにします。

1. [LiveKit Cloud](https://cloud.livekit.io/) でプロジェクトを作ります。
2. プロジェクトの設定で、**エージェントの監視機能（Agent observability）を無効にします。** 有効のままだと、録音や字幕が国外に保存されることがあります（エージェントのコードでも止めています）。
3. `.env` の `COMPOSE_PROFILES`、`HOST_IP`、`LIVEKIT_API_SECRET` を消し、Cloudの `LIVEKIT_URL`、`LIVEKIT_API_KEY`、`LIVEKIT_API_SECRET` を入れて起動し直します。

Cloudからの通知（Webhook）は手元のPCに届きませんが、APIが2秒ごとに様子を見に行くので、そのまま動きます。ただし、APIはPCの中にあるので、アプリを使えるのは同じWi-Fiの中だけです。離れた場所から使うには、[APIと翻訳エージェントをAzureに置きます](docs/setup-terraform.md)。

### 録画を使う

通話に参加する**録画係**が録り、保存先に直接送ります。LiveKitの録画機能は使わないので、LiveKit Cloudにつないでいても、録画がLiveKitの側に残ることはありません。

| サーバーを動かす場所 | 録画の保存先 | 設定 |
|---|---|---|
| Azure東日本 | Azure Blob Storage（東日本） | [Terraformの手順](docs/setup-terraform.md#6-録画を使う) |
| このPC（試用） | このPCの中か、Azure Blob Storage | `.env.example` の「録画の保存先」に従う |

- 録画には、ストレージのアクセスキーが必要です。ほかのデータと同じアカウントを使わないでください。
- Azureの「BLOBの論理的な削除」が有効だと、アプリで消した録画も、設定した日数だけAzureに残ります。上の手順では無効にして作ります。
- **前の版のサーバーで録画を試していたとき**：`docker compose up --build --remove-orphans` で起動すると、使わなくなった録画サーバー（egress）とValkeyが消えます。

## アプリを動かす

[Flutter](https://docs.flutter.dev/get-started/install) 3.50以降が必要です。`app` フォルダで実行します。

```sh
flutter pub get
flutter run
```

- **Android**：Android Studioを入れ、USBデバッグを有効にした端末をつなぎます。ほかの端末に配るAPKは、`flutter build apk --release` で作れます（試験用の署名のため、ストアには出せません）。
- **iPhone**：MacとXcodeが必要です。手順は [docs/setup-ios.md](docs/setup-ios.md) にあります。ビルドできることと、シミュレーターで通話できることは、GitHub Actionsで確かめています。実機ではまだ動かしていません。
- **ブラウザ**：`flutter run -d chrome --web-port 8080`

最初に開いたとき、接続先の「クラウド」か「ローカル」を選びます。手元のPCのサーバーなら「ローカル」を選び、URL（`http://` + `HOST_IP` + `:8000`）を入れて「接続する」を押し、名前と `.env` の `ACCESS_CODE` でサインインします。2台でサインインし、片方で「配信する」、もう片方で「配信を見る」を選びます。接続先は、後から設定の画面で切り替えられます。

録画をPCの中に保存して試すときは、Androidのビルドの前に環境変数 `ORG_GRADLE_PROJECT_allowHttp=true` を設定します。暗号化されていない接続での再生は、通常は止めているためです。

### 画面を消したとき

| 端末 | 音声と訳 | カメラの映像 |
|---|---|---|
| Android | 続く | 続く |
| iPhone | 続く作り（実機では未確認） | 止まる（iPhoneの決まり）。相手には「映像が届いていません」と出て、画面を開くと戻る |

- ほかのアプリを開いたときも同じです。アプリを一覧から消すと、通話は終わります。
- 通信が途切れても、60秒以内なら通話に戻れます。配信する側がそれより長く途切れると、配信は終わります。見る側が途切れている間に、ほかの支援者が入ることもあります。
- Androidでは、通話の間だけ「通話中です」という通知を出します。カメラやマイクを使っていることを示すための、Androidの決まりです。

### 電話やほかのアプリを使ったとき

電話に出ると、OSがこのアプリのマイクを使えなくします。相手が無言の理由に困らないように、両方の画面に「保留中」と出し、訳の音は止めます。終わると元に戻ります。

| 配信する側がしたこと | 見る側の画面 | 終わったとき |
|---|---|---|
| 電話に出る（Android） | 「相手は保留中です」。映像は続く | 音声と訳が戻る |
| 電話に出る（iPhone） | 「相手は保留中です」。映像は止まる | 1分以内なら通話に戻る。長いと、配信は終わる |
| ほかの通話アプリやカメラのアプリを使う（Android） | カメラを使われている間は「映像が届いていません」。マイクも使われると「相手は保留中です」 | 音声が戻り、カメラも自動で開き直す（Android 10以降） |

- 見る側が電話に出たときも、配信する側に「相手は保留中です」と出ます。
- PCのブラウザでは、電話に出たことを調べられないので、保留中とは出ません。
- PCのブラウザは、日本語や中国語の字をGoogleの `fonts.gstatic.com` から読み込みます。初めて開く画面では、字が一瞬「□」になります。この先を止めているネットワークでは「□」のままになるおそれがあります。

### 録画と字幕の履歴

- 残すかどうかと保存期間（7日〜3年、または自動で消さない）は、アプリの設定で**録画と字幕を別々に**決めます。最初はどちらも残しません。配信を始める前の画面で、その回だけ変えることもできます。
- 録画する配信は、入る前の一覧と通話中の画面で、相手にも分かります。
- 録画は配信者の映像です。音声は、左が元の声、右が翻訳です。
- 履歴は、その通話に参加した人だけが見られます。保存期間の変更と削除は、配信者だけができます。
- 字幕を残した通話では、終わった後に、AIが要約と作業報告を作って履歴に加えます（サーバーの設定 `SUMMARY_ENGINE` で選びます）。仕組みと見本は [docs/call-reports.md](docs/call-reports.md) にあります。
- 開発用のサインインでは、サインアウトすると前の履歴を開けなくなります。Entraを使うと、同じ人として続けて見られます。

## テスト

```sh
# アプリ
cd app && flutter analyze && flutter test

# サーバー（空にしてよいPostgreSQLのデータベースを指定する）
cd server && pip install -r requirements-dev.txt
TEST_DATABASE_URL=postgresql://... python -m pytest
```

サーバー一式をテスト用の翻訳で動かしているときは、実際に音声を流す通話のテストも実行できます。手順は `server/tests/test_call.py` の先頭にあります。Linuxなら、`ci/test-server.sh` だけで、一式の起動からテストまで行えます。

## 公開する前に必要なこと

PCで動かす構成は、手元で試すためのものです。離れた場所から試すときは、[Terraformの手順](docs/setup-terraform.md)でAzure東日本に置きます。社外の人に使ってもらう前に、少なくとも次が必要です。

- **OSSのライセンス**：特許料の確認など、残りの対応を [docs/commercial-use.md](docs/commercial-use.md) にまとめています。
- **サインイン**：開発用の共通コードから、Microsoft Entra External IDに切り替えます。手順は [docs/setup-entra.md](docs/setup-entra.md) にあります。
- **LiveKitの通知**：Webhookの送り先を、APIの `/v1/livekit/webhook` にします。なくても動きますが、入退室がすぐに伝わるようになります。
- **アプリのID**：仮の `com.example.remote_assist`（iPhoneは `com.example.remoteAssist`）を、正式なものに変えます。
- **Google Playへの申告**：画面を消しても通話を続けるため、カメラとマイクの「フォアグラウンド サービス」を使っています。Play Consoleの「アプリのコンテンツ」で、使う理由（ビデオ通話）を申告します[^fgs]。
- **アカウントの削除**：App StoreとGoogle Playは、アカウントを作れるアプリに、アプリ内での削除の機能を求めます。まだありません。
- **利用者への説明**：録画も字幕も残さない場合でも、「誰が、いつ、どの配信に参加したか」はデータベースに残ります。

[^fgs]: [Android Developers: Foreground service types](https://developer.android.com/develop/background-work/services/fgs/service-types)（2026-12-28確認）
