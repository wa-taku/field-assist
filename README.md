# remote-assist-translator

作業者がスマートフォンで現場の映像を配信し、離れた支援者がそれを見ながら、互いの言語のまま会話できるサービスです。話した内容は、翻訳された音声と字幕で相手に届きます。

いまは試作の段階で、**1対1の通話**、**日本語・英語・中国語**に対応しています。設計と選定の理由は [docs/architecture-study.md](docs/architecture-study.md) にあります。

| フォルダ | 内容 |
|---|---|
| `app/` | スマートフォンアプリ（Flutter）。配信者と支援者で共通 |
| `server/api/` | 配信、録画と字幕の履歴、サインインを扱うAPI |
| `server/agent/` | 音声を翻訳するエージェント |
| `infra/` | Azure東日本に一式を作るTerraformのコード。手順は [docs/setup-terraform.md](docs/setup-terraform.md) |
| `ci/`、`.github/workflows/`、`azure-pipelines.yml` | テストとAzureへの反映（CI/CD）。手順は [docs/ci-cd.md](docs/ci-cd.md) |
| `server/azure/` | Terraformを使わずに、APIと翻訳エージェントをAzure東日本に作るための設定（Bicep） |
| `server/livekit/` | LiveKitと録画サーバーを、Azure東日本で動かすための設定。Terraformからも使う |
| `docs/` | 検討書と手順書。クラウドへの移行は [docs/cloud-migration.md](docs/cloud-migration.md) |
| `poc/translation/` | 翻訳の品質を比べるための道具 |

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

最初の設定では、LiveKitもPCの中で動きます。Cloudを使うときは次のようにします。**Cloudでは録画できません**（字幕の履歴は使えます）。

1. [LiveKit Cloud](https://cloud.livekit.io/) でプロジェクトを作ります。
2. プロジェクトの設定で、**エージェントの監視機能（Agent observability）を無効にします。** 有効のままだと、録音や字幕が国外に保存されることがあります（エージェントのコードでも止めています）。
3. `.env` の `COMPOSE_PROFILES`、`HOST_IP`、`LIVEKIT_API_SECRET` を消し、Cloudの `LIVEKIT_URL`、`LIVEKIT_API_KEY`、`LIVEKIT_API_SECRET` を入れて起動し直します。

Cloudからの通知（Webhook）は手元のPCに届きませんが、APIが2秒ごとに様子を見に行くので、そのまま動きます。ただし、APIはPCの中にあるので、アプリを使えるのは同じWi-Fiの中だけです。離れた場所から使うには、[APIと翻訳エージェントをAzureに置きます](docs/setup-azure-api.md)。

### 録画を使う

録画と、録画中の一時ファイルを国外に置かないため、録画できるのは**LiveKitを自分で動かしているときだけ**です。LiveKit Cloudにつないでいる間は、保存先を設定しても録画しません。

| LiveKitを動かす場所 | 録画の保存先 | 設定 |
|---|---|---|
| Azure東日本（本番） | Azure Blob Storage（東日本） | [docs/setup-azure-livekit.md](docs/setup-azure-livekit.md) の手順で、まとめて作る |
| このPC（試用） | このPCの中 | `.env.example` の「録画の保存先」のBに従う。録画サーバーのイメージは約4GB |
| LiveKit Cloud | − | 録画できない |

- LiveKitが録画を書き込むには、ストレージのアクセスキーが必要です。ほかのデータと同じアカウントを使わないでください。
- Azureの「BLOBの論理的な削除」が有効だと、アプリで消した録画も、設定した日数だけAzureに残ります。上の手順では無効にして作ります。

## アプリを動かす

[Flutter](https://docs.flutter.dev/get-started/install) 3.50以降が必要です。`app` フォルダで実行します。

```sh
flutter pub get
flutter run
```

- **Android**：Android Studioを入れ、USBデバッグを有効にした端末をつなぎます。ほかの端末に配るAPKは、`flutter build apk --release` で作れます（試験用の署名のため、ストアには出せません）。
- **iPhone**：MacとXcodeが必要です。手順は [docs/setup-ios.md](docs/setup-ios.md) にあります。ビルドできることは、GitHub Actionsで確かめています。
- **ブラウザ**：`flutter run -d chrome --web-port 8080`

最初に開いたとき、接続先の「クラウド」か「ローカル」を選びます。手元のPCのサーバーなら「ローカル」を選び、URL（`http://` + `HOST_IP` + `:8000`）を入れて「接続する」を押し、名前と `.env` の `ACCESS_CODE` でサインインします。2台でサインインし、片方で「配信する」、もう片方で「配信を見る」を選びます。接続先は、後から設定の画面で切り替えられます。

録画をPCの中に保存して試すときは、Androidのビルドの前に環境変数 `ORG_GRADLE_PROJECT_allowHttp=true` を設定します。暗号化されていない接続での再生は、通常は止めているためです。

### 録画と字幕の履歴

- 残すかどうかと保存期間（7日〜3年、または自動で消さない）は、アプリの設定で**録画と字幕を別々に**決めます。最初はどちらも残しません。配信を始める前の画面で、その回だけ変えることもできます。
- 録画する配信は、入る前の一覧と通話中の画面で、相手にも分かります。
- 録画は配信者の映像です。音声は、左が元の声、右が翻訳です。
- 履歴は、その通話に参加した人だけが見られます。保存期間の変更と削除は、配信者だけができます。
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

PCで動かす構成は、手元で試すためのものです。離れた場所から試すときは、Azure東日本に置きます。続けて使うなら[Terraformの手順](docs/setup-terraform.md)、一度試すだけなら[Bicepの手順](docs/setup-azure-api.md)が簡単です。社外の人に使ってもらう前に、少なくとも次が必要です。

- **OSSのライセンス**：特許料の確認など、残りの対応を [docs/commercial-use.md](docs/commercial-use.md) にまとめています。
- **サインイン**：開発用の共通コードから、Microsoft Entra External IDに切り替えます。手順は [docs/setup-entra.md](docs/setup-entra.md) にあります。
- **LiveKitの通知**：Webhookの送り先を、APIの `/v1/livekit/webhook` にします。なくても動きますが、入退室がすぐに伝わるようになります。
- **アプリのID**：仮の `com.example.remote_assist`（iPhoneは `com.example.remoteAssist`）を、正式なものに変えます。
- **アカウントの削除**：App StoreとGoogle Playは、アカウントを作れるアプリに、アプリ内での削除の機能を求めます。まだありません。
- **利用者への説明**：録画も字幕も残さない場合でも、「誰が、いつ、どの配信に参加したか」はデータベースに残ります。
