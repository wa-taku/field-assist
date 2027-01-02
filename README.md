# field-assist

作業者がスマートフォンで現場の映像を配信し、離れた支援者がそれを見ながら、**互いの言語のまま会話できる**サービスです。話した内容は、翻訳された音声と字幕で相手に届きます。

- **通話と翻訳**：1対1の映像つき通話。話す言語は78言語から選べます（Gemini 4 Live Translateの対応言語すべて）
- **録画と字幕の履歴**：残すかどうかと保存期間を、録画と字幕で別々に決められます。最初はどちらも残しません
- **要約と作業報告**：通話の後に、AIが字幕から作ります
- **AIに聞く**：撮った写真について、文字か声でAIに聞けます。通話をしなくても使えます（先に[AIの準備](docs/work-assistant.md)が要ります）

アプリはiPhone、Android、PCのブラウザで動きます。配信する人と見る人は、同じアプリを使います。

## いまの状況

**試作の段階です。** 実際のAzureと本物の翻訳で、AndroidとPCのブラウザの通話を確かめました。iPhoneは、シミュレーターでの確認までです。

- 本物の翻訳で試したのは、日本語・英語・中国語だけです。
- ほかの75言語の画面の訳は、その言語を話す人の確認を受けていません。

何が動き、次に何をするかは [いまの状況と、残りの作業](docs/status.md) にまとめています。

## まず試す

[Rancher Desktop](docs/trial.md#5-docker-desktopを使えないとき) か [Docker Desktop](https://www.docker.com/products/docker-desktop/) と、[Flutter](https://docs.flutter.dev/get-started/install) 3.50以降を使います。WindowsでもMacでも動きます。

1. `server/.env.example` をコピーして `server/.env` を作り、コメントに従って値を入れます。
2. `server` フォルダでサーバーを起動します。

   ```sh
   docker compose up --build
   ```

3. `app` フォルダでアプリを起動します。

   ```sh
   flutter pub get
   flutter run
   ```

4. 接続先で「ローカル」を選んでサインインします。2台で、片方は「配信する」、もう片方は「配信を見る」を押します。

最初は**テスト用の翻訳**で動きます。何を話しても決まった文と電子音が返るので、Google Cloudの設定なしで、通話と画面の動きを確かめられます。端末への入れ方と、本物の翻訳への切り替えは [手元のPCで動かして試す](docs/trial.md) に、順に書いてあります。

## 資料の案内

**使う、試す**

| 知りたいこと | 資料 |
|---|---|
| アプリの使い方。画面を消したときや電話に出たときの動き | [アプリの使い方](docs/using-the-app.md) |
| PCでサーバーを動かして、通話と翻訳を試す | [手元のPCで動かして試す](docs/trial.md) |
| 訳が出ない、雑音がするなど、困ったとき | [うまくいかないとき](docs/troubleshooting.md) |
| iPhoneに入れる | [iPhone版の手順](docs/setup-ios.md) |

**クラウドに置く、運用する**

| 知りたいこと | 資料 |
|---|---|
| Azureにサーバーを作る。費用、止め方、消し方 | [Terraformの手順](docs/setup-terraform.md) |
| LiveKit Cloudを契約せず、映像と音声の中継を自社のVMで動かす | [LiveKitを自社のVMで動かす手順](docs/setup-livekit-vm.md) |
| 契約も証明書もなしに、まずデモをする（デモ専用） | [証明書なしでデモをする手順](docs/setup-livekit-demo.md) |
| `main` に入れた変更を、自動でAzureに反映する | [CI/CDの手順](docs/ci-cd.md) |
| 社外の人もサインインできるようにする | [Entra External IDの設定](docs/setup-entra.md) |
| 何組まで通話できるか、いくらかかるか | [サーバーの置き場所と規模](docs/hosting.md) |
| 録画の方式、監視、障害対応、LiveKitの自社運用 | [商用に向けた構成と運用](docs/production.md) |
| OSSのライセンスと、商用化の注意 | [OSSの確認](docs/commercial-use.md) |

**仕組みを知る**

| 知りたいこと | 資料 |
|---|---|
| 全体の構成と、決めたこと | [全体の設計](docs/architecture.md) |
| なぜLiveKitとGeminiを選んだか | [サービスの選定](docs/service-selection.md) |
| 声、映像、写真がどこで処理され、どこに残るか | [データの扱い](docs/data-handling.md) |
| 訳し方、対応言語、専門用語 | [翻訳のしくみ](docs/translation.md) |
| AIに聞く機能の動き、設定、Azureの使い方 | [AIに聞く](docs/work-assistant.md)、[選んだ理由と試した結果](docs/work-assistant-study.md) |
| 通話後の要約と作業報告 | [要約と作業報告](docs/call-reports.md)、[見本](docs/samples/call-report.md) |

**確かめる、測る**

| 知りたいこと | 資料 |
|---|---|
| 翻訳の正しさと速さを測る | [翻訳の品質を測る](docs/measure-translation.md) |
| 騒音の中での聞き取りと、用語集の効果を測る | [騒音と用語の測り方](docs/field-quality.md) |
| 翻訳の方式やAIのモデルを、録音や写真で比べる | [翻訳の比較](poc/translation/README.md)、[写真で答えるAIの比較](poc/vision/README.md) |
| 圏外のときの動き | [圏外のときの動き](docs/offline.md) |
| サーバーの停止や壊れた入力を与えた試験 | [停止と壊れた入力の試験](docs/failure-behavior.md) |
| iPhoneのシミュレーターで確かめたこと | [iPhoneの試験の結果](docs/ios-simulator-results.md) |

## フォルダ

| フォルダ | 内容 |
|---|---|
| `app/` | スマートフォンアプリ（Flutter）。配信する人と見る人で共通 |
| `server/api/` | 配信、履歴、サインイン、AIへの質問を扱うAPI |
| `server/agent/` | 音声を翻訳するエージェント |
| `server/recorder/` | 録画係。通話に見えない参加者として入り、録画を保存先に送る |
| `server/livekit/` | LiveKitを、自社のVMで動かすための設定 |
| `infra/` | Azure東日本にサーバー一式を作るTerraformのコード |
| `ci/`、`.github/workflows/`、`azure-pipelines.yml` | テストと、Azureへの反映 |
| `docs/` | 上の資料 |
| `poc/` | 翻訳と、写真で答えるAIを比べる道具 |

## テスト

```sh
# アプリ
cd app && flutter analyze && flutter test

# サーバー（空にしてよいPostgreSQLのデータベースを指定する）
cd server && pip install -r requirements-dev.txt
TEST_DATABASE_URL=postgresql://... python -m pytest
```

サーバー一式をテスト用の翻訳で動かしているときは、実際に音声を流す通話のテストも実行できます。手順は `server/tests/test_call.py` の先頭にあります。Linuxなら、`ci/test-server.sh` だけで、一式の起動からテストまで行えます。

GitHubでも、変えた場所に応じて自動でテストします（[何が動くか](docs/ci-cd.md#何が動くか)）。
