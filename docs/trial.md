# 通話と翻訳の試し方

録画を使わず、**同じWi-Fiにつないだ2台**で、通話と翻訳を試す手順です。サインインは開発用の共通コードを使い、LiveKitもPCの中で動かすので、External IDとLiveKit Cloudの準備は要りません。

## 用意するもの

- [Docker Desktop](https://www.docker.com/products/docker-desktop/) を入れたPC
- Android端末2台。1台しかないときは、PCのブラウザをもう1台の代わりにできます（[Flutter](https://docs.flutter.dev/get-started/install) が必要）
- イヤホン2つ
- 課金を有効にしたGoogle Cloudのプロジェクト（手順2から）

## 1. テスト用の翻訳で、通話を確かめる

1. GitHubでこのブランチを開き、「Code」→「Download ZIP」で保存して展開します。
2. `server/.env.example` をコピーして `server/.env` を作り、次の4つを入れます。ほかは変えません。

   | 項目 | 値 |
   |---|---|
   | `HOST_IP` | PCのIPアドレス。Windowsは `ipconfig` の「IPv4 アドレス」 |
   | `LIVEKIT_API_SECRET` | 下のコマンドで出る値 |
   | `SESSION_SECRET` | 同じコマンドをもう一度実行して出る、別の値 |
   | `ACCESS_CODE` | サインインに使うコード。自分で決める |

   ```sh
   docker run --rm python:3.13-slim python -c "import secrets; print(secrets.token_hex(32))"
   ```

3. `server` フォルダで起動します。Windowsのファイアウォールの確認が出たら、プライベートネットワークでの通信を許可します。

   ```sh
   docker compose up --build
   ```

4. 端末のブラウザで `http://（HOST_IP）:8000/healthz` を開きます。`{"ok":true}` と出れば、PCに届いています。出ないときは、同じWi-Fiか、ファイアウォールを確認します。
5. 端末にAPKを入れます。APKのファイルを端末に送り（USBケーブルやGoogleドライブなど）、「Files」などのアプリで開きます。「この提供元のアプリを許可」を求められたら許可します。Play プロテクトの確認が出たら、詳細を開いてインストールを選びます。ストアを通さない試験用のアプリなので出る表示です。Android 7以降で動きます。
6. アプリを開き、サーバーのURL `http://（HOST_IP）:8000`、名前、`ACCESS_CODE` でサインインします。
7. 1台で「配信する」、もう1台で「配信を見る」を選びます。**言語は別々にします。** 同じ言語どうしでは翻訳しません。

PCのブラウザを使うときは、`app` フォルダで `flutter run -d chrome --web-port 8080` を実行します。

映像が映り、話すと決まった文と電子音が返れば成功です。

## 2. 本物の翻訳に切り替える

1. [Google Cloud CLI](https://cloud.google.com/sdk/docs/install) を入れ、次を実行します。

   ```sh
   gcloud auth application-default login
   gcloud services enable aiplatform.googleapis.com --project （プロジェクトID）
   ```

2. `server/.env` の `TRANSLATION_ENGINE` を `gemini` に、`GOOGLE_CLOUD_PROJECT` をプロジェクトIDにします。Windowsでは次の行も加えます。

   ```sh
   GOOGLE_CREDENTIALS_FILE=C:/Users/（ユーザー名）/AppData/Roaming/gcloud/application_default_credentials.json
   ```

3. 起動し直します。

   ```sh
   docker compose -f compose.yaml -f compose.gemini.yaml up --build
   ```

翻訳の料金は、2人が通話している間、最大で1時間あたり約$4.4です（$0.0368/分 × 2方向）。試し終わったら、アプリで通話を終えてください。

## 3. 確かめること

**2人は別の部屋に分かれてください。** 同じ部屋だと、相手の生の声や、もう1台から出た訳をマイクが拾い、正しく確かめられません。

| 確かめること | 見るところ |
|---|---|
| 訳の正しさ | 数値、単位、「〜しないでください」、専門用語が正しく伝わるか |
| 訳の速さ | 話し終えてから、訳が聞こえるまでの時間が作業に使えるか |
| 訳の聞き取りやすさ | 元の声と訳の音量のバランス |
| スピーカーでの会話 | イヤホンを外したとき、出た訳がもう一度翻訳されないか |
| 現場の騒音 | 機械の音がある場所でも、聞き取られるか |
| 長めの通話 | 30分ほど続けて、途切れや端末の発熱がないか |

うまくいかないときは、`docker compose logs --tail 100 api agent livekit` の内容が手がかりになります。`.env` の中身は、チャットやメールで送らないでください。

## 4. 離れた場所で試す

この構成は、PCと同じWi-Fiの中でだけ使えます。モバイル回線や別の拠点から試すには、LiveKit Cloudを使い、APIと翻訳エージェントもAzure東日本に置きます。手順は [setup-azure-api.md](setup-azure-api.md) にあります。
