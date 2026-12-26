# remote-assist-translator

作業者がスマートフォンで現場の映像を配信し、離れた支援者がそれを見ながら、互いの言語のまま会話できるサービスです。話した内容は、翻訳された音声と字幕で相手に届きます。

いまは試作の段階で、**1対1の通話**、**日本語・英語・中国語**に対応しています。設計と選定の理由は [docs/architecture-study.md](docs/architecture-study.md) にあります。

| フォルダ | 内容 |
|---|---|
| `app/` | スマートフォンアプリ（Flutter）。配信者と支援者で共通 |
| `server/api/` | 配信の作成・一覧・入室・終了を扱うAPI |
| `server/agent/` | 音声を翻訳するエージェント |
| `poc/translation/` | 翻訳の品質を比べるための道具 |

## サーバーを動かす

[Docker Desktop](https://www.docker.com/products/docker-desktop/) を入れたPCで実行します。

1. `server/.env.example` をコピーして `server/.env` を作り、コメントに従って値を入れます。スマートフォンから試すときは、`HOST_IP` をPCのIPアドレスにします。
2. `server` フォルダで起動します。

   ```sh
   docker compose up --build
   ```

最初は**テスト用の翻訳**で動きます。何を話しても決まった文と電子音が返るので、Google Cloudの設定なしで、通話と画面の動きを確認できます。アプリにも「テスト用の翻訳」と表示されます。

### 本物の翻訳に切り替える

1. [Google Cloud CLI](https://cloud.google.com/sdk/docs/install) を入れ、`gcloud auth application-default login` でログインします。
2. `.env` の `TRANSLATION_ENGINE` を `gemini` に、`GOOGLE_CLOUD_PROJECT` をプロジェクトIDにします。
3. 設定を重ねて起動します。

   ```sh
   docker compose -f compose.yaml -f compose.gemini.yaml up --build
   ```

   Windowsでは、`.env` に `GOOGLE_CREDENTIALS_FILE=C:/Users/（ユーザー名）/AppData/Roaming/gcloud/application_default_credentials.json` も加えます。

翻訳の料金は、支援者が入室している間、話していなくてもかかる場合があります。使わない間は、アプリの「翻訳」ボタンで止められます。

用語は `server/glossary.json` に登録します。いまの内容は仮のものです。

## アプリを動かす

[Flutter](https://docs.flutter.dev/get-started/install) 3.50以降が必要です。`app` フォルダで実行します。

```sh
flutter pub get
flutter run
```

- **Android**：Android Studioを入れ、USBデバッグを有効にした端末をつなぎます。ほかの端末に配るAPKは、`flutter build apk --release` で作れます（試験用の署名のため、ストアには出せません）。
- **iPhone**：MacとXcodeが必要です。`ios/Runner.xcworkspace` を開き、Signing & Capabilitiesで自分のチームを選びます。
- **ブラウザ**：`flutter run -d chrome --web-port 8080`

サインイン画面には、名前、`.env` の `ACCESS_CODE`、サーバーのURL（`http://` + `HOST_IP` + `:8000`）を入れます。2台でサインインし、片方で「配信する」、もう片方で「配信を見る」を選びます。

## テスト

```sh
# アプリ
cd app && flutter analyze && flutter test

# サーバー（空にしてよいPostgreSQLのデータベースを指定する）
cd server && pip install -r requirements-dev.txt
TEST_DATABASE_URL=postgresql://... python -m pytest
```

サーバー一式をテスト用の翻訳で動かしているときは、実際に音声を流す通話のテストも実行できます。手順は `server/tests/test_call.py` の先頭にあります。

## 公開する前に必要なこと

この構成は、手元で試すためのものです。インターネットに公開するには、少なくとも次が必要です。

- **ログイン**：いまは共通のアクセスコードだけです。Microsoft Entraなどに置き換えます。
- **通信の暗号化**：HTTPSとWSSで接続できるようにします。
- **LiveKit Cloudを使う場合**：プロジェクトの設定で、エージェントの監視機能（Agent observability）を無効にします。有効のままだと、録音や字幕が国外に保存されることがあります。Webhookの送り先は、APIの `/v1/livekit/webhook` にします。
- **アプリのID**：仮の `com.example.remote_assist` を、正式なものに変えます。
