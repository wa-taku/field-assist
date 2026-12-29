# 映像を見て答える作業支援AI

写真や映像の1枚について、AIに質問できます。型番や計器の値を読む、外国語の注意書きを訳す、といった使い方です。使い方は2つあります。

| 使う人 | 入口 | 画像 |
|---|---|---|
| 通話中の支援者 | 通話の画面の「AIに聞く」 | 相手から届いている映像の1枚 |
| 1人で作業する人（通話は不要） | 最初の画面の「AIに聞く」 | その場で撮る写真 |

**初期設定では使えません。** 本物のAIは、[画像を国外に保存しないもの](#画像をどこで処理するか)を選んでからつなぎます。それまでは、テスト用の答えか、[手元のPCで動かすAI](#手元のpcで無料で試す)で試せます。モデルの正しさは、まだ写真で確かめていません（[確かめる道具](../poc/vision/README.md)）。

## 動き

### 通話中に支援者が聞く

1. 支援者の画面だけに「AIに聞く」が出ます。使えないサーバーや会社では出ません。
2. 押すと映像の1枚が止まって表示されます。指で広げると、**枠に見えている範囲だけ**を送ります。
   映像が粗く届いているときは、読み違えやすいことを知らせます。近くで写してもらってから、右上のカメラのボタンで撮り直します。
3. 用意した質問を選ぶか、300字までの質問を書いて送ります。
4. 配信者の画面に「支援者がAIに画像を送りました」と10秒出ます。配信者に知らせられなかったときは、AIに送りません。
   配信者か支援者が電話などで保留中の間は、使えません。配信者が知らせを見られず、iPhoneでは映像も止まるためです。先に届いた答えは、そのまま読めます。
5. 答えは「AIの参考回答」として、支援者の画面だけに、できた分から出ます。送った画像も並びます。

### 作業者が1人で聞く

1. 最初の画面の「AIに聞く」を押すとカメラが開きます。作業の場面（工事現場など）も選べます。
2. 知りたいものを大きく写して撮ります。撮った後と、アプリを離れている間は、カメラを止めます。
3. 質問の選び方、送る範囲、答えの出方は、通話中と同じです。撮り直しても、前の答えは残ります。
4. 画面を閉じると、写真も答えも消えます。

いまはスマートフォンのカメラだけを使います。[スマートグラスのカメラに替える口](architecture-study.md#7-スマートグラスなど外部デバイスへの備え)は用意しました。声での質問と、答えの読み上げは、まだありません。

### 共通の決まり

| 項目 | 決まり |
|---|---|
| 答えの言語 | 聞いた人の話す言語が日本語、英語、中国語ならその言語。ほかは英語 |
| 安全の判断 | 触ってよいか、電源を入れてよいかには答えず、現場の責任者に確かめるよう促すよう、AIに指示している |
| 回数 | 通話中は1回の通話で30回まで。1人で使うときは1人1日100回まで（日本時間の0時に戻る） |
| 待つ時間 | 答え始めるまで15秒、そこから15秒。手元のPCのAIだけは、それぞれ5分 |
| 残すもの | 通話ごと、または人と日ごとの質問の回数、かかった時間、モデルの名前。**画像、質問、答えは、データベースにもログにも残さない** |

録画を残す通話でも、質問と答えは録画に入りません。Google側には、不正利用の監視のために一時的に残ることがあります（[検討書の6章](architecture-study.md#6-保存は国内のみを守る方法)）。

## 設定

`server/.env` の `ASSIST_ENGINE` で切り替えます。

| 値 | 答えるもの | 画像の行き先 |
|---|---|---|
| `off`（初期設定） | 使わない | − |
| `fake` | テスト用の決まった答え | どこにも送らない |
| `local` | 手元のPCで動かすAI | PCの中だけ |
| `gemini` | Gemini Hydrogen | Google Cloud（国外） |

### 会社ごとに有効にする

External IDでサインインするサーバーでは、`ASSIST_ENGINE` に加えて、了承を得た会社を1社ずつ有効にします。**どの会社も、最初は無効です。**

```sh
docker compose exec api python -m api.admin list                  # 会社のIDを調べる
docker compose exec api python -m api.admin assist-on <組織ID>    # 戻すときは assist-off
```

通話中の「AIに聞く」は次に通話に入ったときから、最初の画面の入口は、アプリを開き直したときに変わります。使えるようになった支援者には、文字を読めるよう、いつも細かい映像（1280×720）が届くので、画面の小さい端末では通信量が増えます。開発用の共通コードでサインインするサーバーには会社の区別がないので、`ASSIST_ENGINE` だけで決まります。

## 画像をどこで処理するか

方針は、**処理はできれば国内、難しければ国外でもよい。保存は国外にしない**、です。公式の資料で比べた結果です（2026-12-29時点）。

| 候補 | 処理の場所 | 保存 | 判断 |
|---|---|---|---|
| AWS Bedrock（Claude Sonnet 5.5、Haiku 5.5） | **東京と大阪だけ**[^aws-jp] | 保存しない設定（`none`）を選べる。児童の性的虐待が疑われる画像だけは例外[^aws-keep] | 方針に最も合う。AWSとの契約が増える |
| Azure東日本（GPT-5.4 miniなど、Data Zone） | アジア太平洋の国のどこか[^az-region] | 不正利用の疑いで抜き出された分だけ。資源を置いた地域に保存[^az-privacy] | いまの契約で使える。**地域が日本だけを指すか、Microsoftに確認が要る** |
| Azure東日本（GPT-4o、GPT-4.1 mini、Standard） | **日本**[^az-region] | 同上 | 2027-04-14に提供が終わる[^az-retire]ので採らない |
| Google Cloudの東京（Gemini 3.8 Flash） | **東京** | 疑わしい分だけ、選んだ場所に最大90日[^g-abuse] | 専用の容量の購入が要る[^g-tokyo]。使った分だけの支払いは国外（`global`、`us`、`eu`）だけ |
| Google Cloudの `global`（いま組み込んである `gemini`） | 世界のどこか | 疑わしい分が、国外に残りうる | **方針に合わないので、顧客の画像には使わない** |

- Azureでは、GPT-5.5以降は、送った内容から作ったキャッシュが、処理した国に最大24時間置かれることがあります。GPT-5.4以前は、初期設定ならメモリの中だけです[^az-cache]。
- AWSでも、Claude Opus 5.6とClaude Fableは、特別な承認を受けない限り最大30日保存されるので、候補から外しました[^aws-abuse]。
- Azureで新しいモデルを日本だけで動かすには、専用の容量（Regional Provisioned）の購入が要ります[^az-region]。
- 答えの正しさは、まだ比べていません。[写真で比べる道具](../poc/vision/README.md)で確かめてから決めます。

[^aws-jp]: [Claude Sonnet 5.5（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-anthropic-claude-sonnet-5-5.html)、[Claude Haiku 5.5（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-anthropic-claude-haiku-5-5.html)。`jp.` で始まる名前で呼ぶ。画像の入力に対応
[^aws-keep]: [Data retention（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/data-retention.html)
[^aws-abuse]: [Amazon Bedrock abuse detection（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/abuse-detection.html)
[^az-region]: [Region availability for Foundry Models（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability)
[^az-privacy]: [Data, privacy, and security（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/openai/data-privacy)。上の提供地域のページは、地域を「アジア太平洋」のような広い区分で書いている
[^az-retire]: [Model retirement schedule（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/model-retirement-schedule)
[^az-cache]: [Prompt caching（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/how-to/prompt-caching)
[^g-abuse]: [Abuse monitoring（Google Cloud）](https://docs.cloud.google.com/gemini/platform/models/safety/abuse-monitoring)
[^g-tokyo]: [Gemini 3.8 Flash（Google Cloud）](https://docs.cloud.google.com/gemini/platform/models/gemini/3-8-flash)、[Data residency（Google Cloud）](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/data-residency)

## 手元のPCで無料で試す

[Ollama](https://ollama.com/download) を入れ、画像を読めるモデルを取り寄せます（約10GB）。

```sh
ollama pull gemma4:e4b
```

`server/.env` を次のように直し、`docker compose up --build` で起動し直します。

```sh
ASSIST_ENGINE=local
ASSIST_URL=http://host.docker.internal:11434/v1
ASSIST_MODEL=gemma4:e4b
```

- つながらないときは、Ollamaがほかからの接続を受けるよう、環境変数 `OLLAMA_HOST=0.0.0.0` を設定してOllamaを起動し直します。同じネットワークのほかの機器からも使えるようになるので、試し終えたら戻します。
- **手元のAIの答えの正しさは、本番で使うモデルの正しさを示しません。** 画面の動きを確かめるために使います。

## Azureのサーバーで使う

いま組み込んである `gemini` の手順です。画像が国外に残りうるので、**顧客の画像には使わず、試すときだけにします。**

1. [本物の翻訳に切り替える手順](setup-terraform.md#4-本物の翻訳に切り替える)で、`google_project` の設定を済ませます。翻訳と同じGoogle Cloudの契約と権限を使うので、鍵の追加は要りません。
2. `infra/app/settings.auto.tfvars` の `assist_engine` を `"gemini"` にして `main` に入れます。
3. 了承を得た会社を有効にします。

   ```sh
   az containerapp exec --resource-group remote-assist --name api --command bash
   python -m api.admin assist-on <組織ID>   # 開いた画面の中で実行する
   ```

止めるときは `assist_engine` を `"off"` に戻します。1社だけ止めるなら `assist-off` を使います。
