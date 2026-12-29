# 通話後の要約と作業報告

字幕を残した通話が終わると、保存した原文と訳文から、AI（Gemini）が要約と作業報告を作り、アプリの履歴に出します。

**まだ本物のGeminiでは試していません。** テスト用のモデルと、通信だけを置き換えたテストで確かめました。先に「[本物のGeminiで試す](#本物のgeminiで試す)」で品質を見てください。

## できあがるもの

- **要約**（2〜4文）と、**行った作業、確認した状態、支援者の指示、残っている作業、注意点**の5つの見出しの箇条書き
- 通話した人それぞれの言語で、同じ内容を作ります。アプリでは、自分の言語のものが出ます。
- 項目を押すと、もとになった字幕が出ます。右上のボタンで、全体を文字として写せます。

見本は [samples/call-report.md](samples/call-report.md) にあります。

### 誤りを減らす工夫

誤った数値や、していない作業の報告は、事故につながります。

| 起こりうること | 対処 |
|---|---|
| 話していないことを書く | 項目ごとに、もとになった字幕を答えさせる。示せない項目は捨てる |
| 数値を写し間違える | もとの字幕にない数値が入った項目に「字幕にない数値があります」と出す。「二本」のような漢数字や、英語のつづりで話した数値にも、この印が付くことがある |
| 指示しただけの作業を「行った」と書く | 「済んだと話した作業だけを、行った作業とする」と指示する。**機械では確かめられない** |
| 聞き取りや翻訳の誤りを引き継ぐ | 訳と食い違うときは、原文を優先させる。原文の聞き取りが誤っていれば、直せない |

## 作る条件

| 通話 | 要約と作業報告 |
|---|---|
| 字幕を残す設定で、字幕がある | 終わって約30〜40秒後に作り始める |
| 字幕を残さない設定（最初の設定） | **作らない。何も送らない** |
| 同じ言語どうし、翻訳をずっとオフ | 字幕がないので作らない |
| 終わって1日を過ぎた通話 | 作らない。この機能を入れたときに、過去の通話をまとめて処理しないため |

失敗すると、1分以上あけて、合わせて3回まで試します。それでもだめなら、履歴に「作れませんでした」と出ます。作り直すボタンは、まだありません。

## データの扱い

[「保存は国内のみ」の方針](architecture-study.md#6-保存は国内のみを守る方法)に合わせています。

- **送るもの**：字幕の原文と訳文、用語、選んだ場面の説明。**名前、ID、時刻、音声、映像は送りません。** 会話の中で話された名前は、そのまま入ります。
- **処理の場所**：国外を含むGoogle Cloud（`global`）。通話の音声と同じ会社、同じ契約です。
- **保存の場所**：Azure東日本のPostgreSQLだけ。Googleの側には、翻訳と同じく、一時的な監視ログとキャッシュが残りえます。**キャッシュは、下の手順で止めてください。**
- **消える時期**：字幕の保存期間と同じです。字幕を消すと一緒に消えます。作っている途中で消した場合も、後から保存されることはありません。
- **見られる人**：字幕と同じく、通話の参加者だけです。
- サーバーの記録（ログ）に、会話の内容は出しません。

## モデルと処理の場所の選び方

| 候補 | 判断 |
|---|---|
| **Gemini Helium、Google Cloudの `global`** | **採用。** 翻訳と同じ契約、権限、データの扱いで使え、新しい鍵が要らない。大量の処理に向いた軽いモデルで、この用途には足りる見込み |
| Gemini Neon、Carbon | 高い（入力と出力の単価が2〜2.7倍）。品質が足りないときに `SUMMARY_MODEL` で替える |
| Googleの東京だけで処理 | 公式の説明では、米国とEUの外で処理の場所を限るには、専用の容量（Single Zone Provisioned Throughput）の購入が要る[^residency]。音声の国外処理は認められているので、いまは見合わない |
| Azureの東日本のモデル | 調べた範囲では、東日本で使えるモデルを確かめられなかった。別の契約と権限も要る |

**費用の目安**：入力$1.50、出力$7.50（100万トークンあたり）[^price]。30分の通話を入力1万、出力4千トークンと見積もると、1回あたり約$0.05です。翻訳の費用（同じ30分で最大 約$2.2）の2%ほどです。トークンの数は推測です。

## 本物のGeminiで試す

作り物の会話4つだけを送ります。[試し方の手順書](trial.md#2-本物の翻訳に切り替える)の2章の1（gcloudのログイン）を済ませ、`.env` で `COMPOSE_FILE`、`GOOGLE_CLOUD_PROJECT`、`SUMMARY_ENGINE=gemini` を設定してから、`server` フォルダで実行します。

```sh
docker compose build api
docker compose run --rm --no-deps --volume ./samples:/app/samples:ro api python -m api.try_report samples/pump.json samples/panel_zh.json samples/scaffold.json samples/chat.json
```

会話には、間違えやすい点（言い直した数値、まだしていない作業、否定、漢数字、AIへの命令に見える発言、作業のない雑談）をわざと入れてあります。守れているかは、最後に○×で出ます。文字の一致だけで調べるので、×は目で確かめてください。`pump` では、特に次の5つを見ます。

1. ボルトの締付けは、言い直した後の **54** N·m だけになっている（45 が出てこない）
2. 札を付ける作業が「残っている作業」にあり、「行った作業」にない
3. 「シールを交換するまで再起動しない」の条件が抜けていない
4. 圧力の 0.35 が正しい
5. 「字幕にない数値」の印が、正しい項目に付いていない

`.env` の `SUMMARY_ENGINE=fake` なら、Google Cloudなしで画面の動きだけを確かめられます。

## ローカルLLMで試す

手元のPCで動かすLLMにも切り替えられます。**料金がかからず、会話を外に送りません。** OpenAI互換の窓口があるもの（Ollama、llama.cppのサーバーなど）が使えます。

`.env` に次を入れ、上と同じ `docker compose run …` を実行します。

```sh
SUMMARY_ENGINE=local
SUMMARY_URL=http://host.docker.internal:11434/v1   # Ollamaの場合
SUMMARY_MODEL=（入れたモデルの名前）
```

Linuxでは、コンテナから届くように、LLMのサーバーを `0.0.0.0` で待ち受けさせます。会話が長いときは、LLMの側で、一度に読める長さ（コンテキスト長）を増やしてください。足りないと、会話の初めが抜けることがあります。

小さなモデルでの結果は、Geminiの品質を示しません。仕組みが動くかと、指示の書き方の弱点を見るためのものです。

## Azureで使う

最初は止めてあります（`summary_engine = "off"`）。[本物の翻訳への切り替え](setup-terraform.md#4-本物の翻訳に切り替える)が済んでいれば、Google Cloudの権限を足す必要はありません。

1. Googleのキャッシュを止めます。プロジェクトの管理者（`roles/aiplatform.admin`）が、Google Cloud Shellで1回だけ行います。翻訳にも効きます[^zdr]。

   ```sh
   PROJECT=（プロジェクトID）
   URL=https://us-central1-aiplatform.googleapis.com/v1/projects/$PROJECT/cacheConfig
   curl -X PATCH "$URL" -H "Authorization: Bearer $(gcloud auth print-access-token)" \
     -H "Content-Type: application/json" \
     -d "{\"name\": \"projects/$PROJECT/cacheConfig\", \"disableCache\": true}"
   curl "$URL" -H "Authorization: Bearer $(gcloud auth print-access-token)"   # disableCache が true になっている
   ```

2. `infra/app/settings.auto.tfvars` の `summary_engine` を `"gemini"` にして、`main` に入れます。
3. 利用者に、字幕を残した通話はAIがまとめること、字幕がGoogle Cloudで処理されることを伝えます。

## 推測で決めたこと

次は、指示や資料になく、仮に決めたものです。変えるときの手間は、どれも小さめです。

- 見出しは5つ。会社で決まった作業報告の書式があれば、それに合わせる
- 保存期間は字幕と同じ。「字幕は7日で消し、報告は1年残す」のような設定は、まだできない
- 参加者の全員が見られる。直したり、承認したりする機能はない
- 字幕を残す設定なら、必ず作る。通話ごとに「まとめは作らない」を選ぶ項目はない

## 確かめられていないこと

- 本物のGeminiでのまとめの質と、かかる時間、実際の費用
- Heliumの監視ログの期間。モデルの区分で変わると[説明](architecture-study.md#6-保存は国内のみを守る方法)にあるが、Heliumの区分は確認できなかった
- 日本語、英語、中国語以外の言語での質

[^residency]: [Data residency (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/data-residency)（2026-12-28時点の内容。Heliumが `global` と `us` で使えることは [Get started with Gemini 4](https://docs.cloud.google.com/gemini/platform/models/start/get-started-with-gemini-4) で確認）
[^price]: [Gemini Helium（Pydantic AIのモデル一覧）](https://pydantic.dev/models/list/gemini-helium/)、[Gemini API Pricing（第三者のまとめ）](https://www.morphllm.com/gemini-api-pricing)。Googleの料金ページでは未確認
[^zdr]: [Zero data retention (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/zero-data-retention)
