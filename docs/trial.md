# 通話と翻訳の試し方

録画を使わず、**同じWi-Fiにつないだ2台**で、通話と翻訳を試す手順です。サインインは開発用の共通コードを使い、LiveKitもPCの中で動かすので、External IDとLiveKit Cloudの準備は要りません。

## 用意するもの

- Rancher Desktop か [Docker Desktop](https://www.docker.com/products/docker-desktop/) を入れたPC。WindowsでもMacでも使えます。会社のPCで使うときや、Docker Desktopを使えないときは、[5章](#5-docker-desktopを使えないとき)を先に読んでください
- Android端末2台。1台しかないときは、PCのブラウザをもう1台の代わりにできます（[Flutter](https://docs.flutter.dev/get-started/install) が必要）
- イヤホン2つ
- 課金を有効にしたGoogle Cloudのプロジェクト（手順2から）

## 1. テスト用の翻訳で、通話を確かめる

1. GitHubでこのブランチを開き、「Code」→「Download ZIP」で保存して展開します。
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
5. 端末にAPKを入れます。APKのファイルを端末に送り（USBケーブルやGoogleドライブなど）、「Files」などのアプリで開きます。「この提供元のアプリを許可」を求められたら許可します。Play プロテクトの確認が出たら、詳細を開いてインストールを選びます。ストアを通さない試験用のアプリなので出る表示です。Android 7以降で動きます。
6. アプリを開き、接続先で「ローカル」を選んで、サーバーのURL `http://（HOST_IP）:8000` を入れ、「接続する」を押します。名前と `ACCESS_CODE` を入れてサインインします。
7. 1台で「配信する」、もう1台で「配信を見る」を選びます。**言語は別々にします。** 同じ言語どうしでは翻訳しません。

PCのブラウザを使うときは、`app` フォルダで `flutter run -d chrome --web-port 8080` を実行します。

映像が映り、話すと決まった文と電子音が返れば成功です。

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

翻訳の料金は、2人が通話している間、最大で1時間あたり約$4.4です（$0.0368/分 × 2方向）。試し終わったら、アプリで通話を終えてください。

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

### 訳が出ないとき

通話画面の上に出る表示で、見る場所が変わります。

| 表示 | 考えられる原因 |
|---|---|
| 翻訳が止まっています。再接続中（一瞬「翻訳中」に変わることがある） | Geminiにつながっていない。2章の1のコマンド、`.env` の `COMPOSE_FILE`、`GOOGLE_CREDENTIALS_FILE` の場所を確認する |
| 翻訳を準備中 | 翻訳エージェントが動いていない。`GOOGLE_CLOUD_PROJECT` が空でないかを確認する |
| 翻訳中のまま、訳が出ない | つながってはいる。マイクの権限と、下のログを確認する |

通話を試した後、`server` フォルダで次を実行すると、つながらなかった理由が出ます。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "(caused by|RuntimeError:).{0,200}" | tail -3
```

```powershell
# Windows（PowerShell）
docker compose logs agent | Select-String "(caused by|RuntimeError:).{0,200}" | ForEach-Object { $_.Matches[0].Value } | Select-Object -Last 3
```

### 最新版で動いているか確かめるとき

新しいコードを取り込んだ後は、`--build` を付けて起動し直します。通話を始めた後、翻訳エージェントの版がログに出ます。測定（`agent.check`）では、最初の行に出ます。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "translator version [0-9.-]*" | tail -1
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs agent | Select-String "translator version [0-9.-]*" | ForEach-Object { $_.Matches[0].Value } | Select-Object -Last 1
```

手元の版は、`server/agent/__init__.py` に書いてあります。

### 一部の発言だけ訳されないとき

画面の下の表示で、いま話して伝わるかが分かります。

| 表示 | 意味 |
|---|---|
| 話すと翻訳されます | マイクが入っていて、翻訳も動いている。準備中や、翻訳をオフにしている間は出ない |
| 声が届いています | 声がサーバーまで届いている。話しているのに出なければ、マイクの選択と権限を確認する |
| 訳を再生中。話すにはマイクを押してください | 訳の音をマイクが拾わないように、マイクを止めている。**この間の声は届かない。** 押すと訳の音が消え、話せる |
| 伝わりませんでした。もう一度話してください | 声は届いたが、Geminiから文字か訳が返らなかった |

### 話していない言葉が出るとき

マイクが拾った小さな音を、Geminiが別の言葉として文字にすることがあります。次のものは、訳も字幕も出しません。

- スピーカーから出た訳を拾ったもの（流した訳と音を比べて見分ける）
- 相手の言語で聞こえた言葉のうち、ほかの人の声や訳と時刻が重なるもの

相手の生の声を拾い、それが話した人自身の言語の言葉になった場合は、本人の声と区別できないので残ります。**同じ部屋で試すときは、2人ともイヤホンを使い、離れて座ってください。**

捨てた理由と回数は、次のコマンドで分かります（話した内容は残りません）。`showing words already in` は、相手の言語で聞こえた言葉を、本人のものとみなして字幕に出した記録です。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "(ignored a sound|showing words already)[^\"]*"
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs agent | Select-String '(ignored a sound|showing words already)[^"]*' | ForEach-Object { $_.Matches[0].Value }
```

### 言葉ではない音が聞こえるとき

物音や「うーん」という声にも、Geminiが声を返すことがあります。原文の文字が届かない発言は、訳の声を流しません。それでも聞こえるときは、すぐに次のコマンドを実行し、最後の数行を控えてください。いつ、何秒の声が流れたかが分かります（話した内容は残りません）。

```sh
# Mac / Linux
docker compose logs -t agent | grep -E "utterance: |without words" | tail -5
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs -t agent | Select-String "utterance: |without words" | Select-Object -Last 5
```

### 最初の言葉が抜けたり、違う言葉になったりするとき

「Would」が抜けたり「What」になったりするのは、Geminiの聞き取りの問題と見ています。合成した声の弱い出だしの8文を、声の大きさと雑音を変えて40回流すと、すべてで話し始める0.2秒以上前からの音声をGeminiに送れていました。マイクや端末の雑音除去で消えている可能性は残ります。字幕の原文が違っていたら、もう一度話してください。

### 名前が違って聞き取られるとき

「Ken」が「Kang」になるように、短い名前は聞き取り違いが起きやすい言葉です。配信の前に「今日の作業」へ、「参加者はKen、Sato」のように書くと、翻訳に渡ります。効果はまだ確かめていません。

### 前の発言の訳が出るとき

似た文を続けて話すと、Geminiが前の発言の訳を繰り返したり、名前を前のものに置き換えたりすることがあります。同じ接続の中で、前の発言を覚えているためです。いまは発言ごとに新しい接続を使い、前の発言が影響しないようにしています。0.7秒ほど黙ると、1つの発言が終わったとみなします。

依頼が「〜しました」と訳されることが多いときは、`.env` に `TRANSLATION_SPLIT=whole` と書いて起動し直すと、話し終えてから訳し始めます。訳は1〜2秒遅くなります。

### 訳が抜け、ログに `RESOURCE_EXHAUSTED` と出るとき

Geminiに同時に開ける接続の数を超えています。上限は、Google Cloudのプロジェクトごとに決まっています。1つの通話で、話していない間は2本、2人が続けて話すと6本ほど使います。上限が20本なら、同時に3組までが目安です。断られた発言は自動でやり直しますが、混雑が続くと抜けます。

上限は、Google Cloudの画面の「IAMと管理」→「割り当てとシステム上限」で確かめます。見るのは、サービスが **Agent Platform API**、名前が「Bidi generate content concurrent requests …」、対象が `gemini-4-live-translate` の行です。足りなければ、その行から引き上げを申請してください。「Gemini API」の行は別の窓口のもので、関係しません。

### 雑音や自分の声が聞こえるとき

| 聞こえ方 | 考えられる原因 | 試すこと |
|---|---|---|
| 話した少し後に、自分の言葉がそのままの言語で返ってくる | 相手側のマイクが、こちらの声を拾っている | サーバーを最新版にする（復唱を止め、訳す必要のない言葉の声も流さないようにした）。それでも続くときは、2人が別の部屋に分かれる |
| 自分の話が、少し違う言い方で返ってくる | 相手のスピーカーから出た訳を、相手のマイクが拾い、もう一度訳している | 相手がイヤホンを使う。または、相手の設定の「訳の再生中はマイクを止める」をオンにする |
| 訳の声にザラザラした音が混ざる | Geminiが作る声に混ざっている可能性がある | `.env` に `TRANSLATION_VOICE=Kore` と書いて起動し直し、決まった声と比べる |
| 訳の声が、発言のたびに少し変わる | 発言ごとに、話した人に似せた声を作り直している | 同じく `TRANSLATION_VOICE=Kore` を試す。決まった声になる |
| 訳の声が、ぶつぶつ途切れる | Geminiからの音声の届き方が乱れている | 下の「場面の効果を測る」で、「音の途切れ」の回数を見る |

PCのブラウザは、初めの設定では再生中もマイクを止めません。相手の話が二重に訳されて返るときは、イヤホンを使うか、設定の「訳の再生中はマイクを止める」をオンにしてください。

Geminiが返さなかった発言は、ログにも残ります（話した内容は残りません）。通話の後、`server` フォルダで実行してください。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "(speech was not transcribed|no translation): [^\"]*"
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs agent | Select-String '(speech was not transcribed|no translation): [^"]*' | ForEach-Object { $_.Matches[0].Value }
```

`speech was not transcribed` は聞き取られなかった発言、`no translation` は聞き取られたのに訳が出なかった発言です。文の一部だけが抜けたときは、どちらにも出ません。

どれくらい抜けるかは、次の「[聞き落としを測る](#聞き落としを測る)」で調べられます。

それ以外の不具合では、`docker compose logs --tail 100 api agent livekit` の内容が手がかりになります。ログにはプロジェクトIDが含まれることがあります。`.env` と認証ファイルの中身は、チャットやメールで送らないでください。

### 聞き落としを測る

Geminiが発言をどれだけ聞き落とすかを、決まった文で測れます。間の長さ、短い返事、似た出だし、数値、否定を混ぜた11の文を、日本語→英語、英語→日本語、中国語→日本語で2回ずつ流します。**合成した声だけを使い、マイクは使いません。** 2章の準備が済んでいれば、`server` フォルダで次を実行するだけです。

```sh
docker compose run --rm --build --no-deps agent python -m agent.check
```

4分ほどかかり、Google Cloudの料金は翻訳と声の合成を合わせて1ドル未満の見込みです。

| 印 | 意味 |
|---|---|
| ○ | 聞き取れた |
| △ | 出だしが抜けた |
| × | 半分以上が抜けた |

「3番」が「三番」になるなど、書き方の違いでも割合は下がります（中国語の繁体字と簡体字の違いは揃えています）。印だけで決めず、下に出る字幕と見比べてください。

### 場面の効果を測る

場面を選ぶと訳がどう変わるかを、現場の言葉を使った15の文で比べます。日本語→英語で、「指定なし」「場面だけ」「場面と用語」の3通りを同時に流します。

```sh
docker compose run --rm --build --no-deps agent python -m agent.check scene
```

5分ほどで終わります。○は、必要な言葉がそろい、依頼が報告に変わっていない訳です。最後に、次の3つも出ます。

- **条件の言葉**：「まだ」「〜まで」「〜だけ」が、英語→日本語の訳に残るか
- **復唱しないか**：日本語へ訳す側に日本語を流す。返ってきた声が0秒なら正しい
- **音の途切れ、訳の合間の雑音**：Geminiから届いた時点の音声の様子。ここで問題がなければ、雑音は通信か端末の側で混ざっている

### 騒音と用語集の効果を測る

現場の騒音を重ねた声で、聞き落としと、用語集の有無による違いを測れます。手順と評価表は [現場の騒音と用語で、翻訳の品質を確かめる](field-quality.md) にあります。

### 訳し方を比べる

話している途中から訳すか、話し終えてから訳すかで、訳の正しさと速さがどう変わるかを比べます。「Please call me Ken.」「Please call me Sato.」のように似た文を続けて流し、字幕の訳と、実際に流れた声の両方を確かめます。

```sh
docker compose run --rm --build --no-deps agent python -m agent.check split
```

5分ほどで終わります。最後の行に、Geminiに同時に開いた接続の数と、混雑で断られた回数が出ます。断られた回数が0でなければ、「訳なし」には、混雑のせいで測れなかったものが含まれます。測っている間は、ほかの通話をしないでください。

### ほかの言語を試す

アプリでは、「あなたが話す言語」を押すと78言語から選べます。画面の文言も、その言語に変わります。日本語・英語・中国語以外は、本物の翻訳でまだ試しておらず、[画面の訳](architecture-study.md#画面の文言)もその言語を話す人の確認を受けていません。**提供する前に、言語ごとに確かめてください。**

次の測定では、日本語の5つの文をその言語へ訳し、その訳の声をもう一度日本語へ訳し戻します。その言語が分からなくても、おおよその正しさが分かります。

```sh
docker compose run --rm --build --no-deps agent python -m agent.check lang
```

ベトナム語、タイ語、インドネシア語、フィリピン語、ミャンマー語、クメール語を調べます。4分ほどかかり、料金は1ドル未満の見込みです。ほかの言語は、`lang ms lo` のように記号を並べます。記号は `server/agent/languages.py` にあります。`lang all` ですべてを調べると、40分ほど、10ドル未満の見込みです。

○×は、別のGeminiのモデルが付けた目安です。訳し戻した日本語が正しくても、訳が不自然なことがあります。最後は、その言語が分かる人に確かめてもらってください。

## 4. 離れた場所で試す

この構成は、PCと同じWi-Fiの中でだけ使えます。モバイル回線や別の拠点から試すには、LiveKit Cloudを使い、APIと翻訳エージェントもAzure東日本に置きます。手順は [setup-terraform.md](setup-terraform.md) にあります。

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
3. 入れるときは、**「すべてのユーザー」用（per-machine）**を選び、Privileged Serviceも入れます。自分だけに入れると、サーバーにつなげるのがそのPCだけになり、スマートフォンからつながりません[^rancher-install]。
4. 設定で、Container Engineに `dockerd (moby)` を選び、Kubernetesをオフにします。

### 知っておくこと

> **確認の範囲:** Rancher Desktopそのものでは、MacでもWindowsでも、まだ動かしていません。Macについては、部品がApple Siliconに対応していることと、Rancher Desktopの設定で同じWi-Fiの端末から届くようになっていることを、公開されている情報で確かめました。UDPを閉じた環境では、残りの通信（TCPの7880番と7881番）だけで通話できることを確認しました。

- **社内のWi-Fi**では、端末どうしの通信を止めていることがあります。1章の4の確認でつながらないときは、Aを使うか、ネットワークの管理者に相談してください。
- **Podman Desktop**は勧めません。Windowsでは、同じWi-Fiのほかの端末から届かないという問題が残っています[^podman]。
- **Colima**（Mac用）も勧めません。最初の設定ではUDPが届かず、同じWi-Fiの端末から届くかも確認できませんでした。

[^docker]: [Docker Desktop license agreement](https://docs.docker.com/subscription/desktop-license/)
[^rancher-install]: [Rancher Desktop: Installation](https://github.com/rancher-sandbox/docs.rancherdesktop.io/blob/main/docs/getting-started/installation.md)
[^rancher-license]: [Rancher Desktop: LICENSE](https://github.com/rancher-sandbox/rancher-desktop/blob/main/LICENSE)
[^rancher-udp]: [Rancher Desktop 1.25.0のリリースノート](https://github.com/rancher-sandbox/rancher-desktop/releases/tag/v1.25.0)
[^podman]: [Podman: Support accessing Podman services from Windows LAN](https://github.com/podman-container-tools/podman/issues/19890)
