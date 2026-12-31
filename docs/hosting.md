# サーバーの置き場所と規模

サーバーをどこで動かすか、何組まで通話できるか、いくらかかるかをまとめます。作る手順は[Terraformの手順](setup-terraform.md)、商用の運用は[商用に向けた構成と運用](production.md)にあります。

## 1. 要点

- **同じプログラムが、クラウド（Azure東日本）でも手元のPCでも動きます。** 違うのは設定だけです。
- **APIと翻訳エージェントは、Azure Container Appsに置きます。**
- **映像と音声の中継は、当面LiveKit Cloudを使います。**
- **規模を決めるのは、Geminiの同時接続の上限です。** いまの20本では、同時に3組までです。サーバーを増やすより先に、引き上げを申請します。
- **費用の大半は翻訳です。** 1組の通話で、1時間 最大 約$4.4かかります。

## 2. クラウドとローカルの切り替え

| | クラウド（Azure） | ローカル（WindowsかMac） |
|---|---|---|
| 使う場面 | 離れた場所どうしの通話、本番 | 開発、同じWi-Fiでの試験 |
| サーバーの設定 | `infra/app/settings.auto.tfvars` | `server/.env` |
| 動かし方 | [Terraform](setup-terraform.md)と[CI/CD](ci-cd.md) | `docker compose up --build`（[試し方](trial.md)） |
| 必要なソフト | なし。ブラウザのCloud ShellとGitHubで作業する | Rancher Desktop（[Docker Desktopは不要](trial.md#5-docker-desktopを使えないとき)） |
| 映像と音声の中継 | LiveKit Cloud、または自社のAzure | PCの中のLiveKit。LiveKit Cloudも選べる |
| Geminiの認証 | 鍵ファイルなし | gcloudでログインした人の認証ファイル |
| データの置き場所 | Azure東日本 | そのPCの中 |

**アプリ**では、サインインの画面か「設定」→「接続先」で、クラウドとローカルを選びます。URLは別々に覚えるので、入れ直しは要りません。履歴と会社の登録はサーバーごとに分かれ、引き継がれません。クラウドには、暗号化しない接続（`http://`）ではつながりません。

配るアプリには、ビルドのときにクラウドのURLを入れておけます。

```sh
flutter build apk --release --dart-define=CLOUD_API_URL=https://（APIのURL）
```

## 3. 置き場所の比較

### APIと翻訳エージェント

| | Container Apps（推奨） | 仮想マシン | AKS（Kubernetes） |
|---|---|---|---|
| OSの更新 | 不要 | 自分で行う | 一部を自分で行う |
| 台数を増やす | 設定の数字を変える | 1台ずつ作る | 設定の数字を変える |
| 通話中の更新 | 最大10分、通話の終わりを待つ | 自分で作り込む | 待つ時間を長くできる |
| 向いている規模 | 試験から本番まで | − | 専任の運用担当がいて、LiveKitも同じ場所で多数動かすとき |

10分を超える通話の途中で更新すると、翻訳エージェントが入れ替わり、その間は訳が途切れます。通話そのものは続きます。更新は、通話の少ない時間に行います。

### 映像と音声の中継

| | LiveKit Cloud | 自社のAzure（1台） | 自社のAzure（複数台） |
|---|---|---|---|
| 録画 | [自作の録画係](production.md#2-録画)が録る。LiveKitの録画機能は使わない（国外に一時保存されうるため） | 同じ録画係 | 同じ録画係 |
| 443番だけの社内ネットワーク | つながる見込み（[許可する宛先](production.md#4-決めたことと替える時期)） | つながる（手元で確認。[しくみ](setup-livekit-vm.md#443番だけで通話できるしくみ)） | 同じ作りで、つながる見込み |
| 経路を日本に限る | Scaleプラン（約$500/月[^lk-price]）で、日本に固定する申請ができる[^lk-region] | 東日本だけ | 東日本だけ |
| 1台が落ちたとき | 自動で別のサーバーに替わる | **すべての通話が切れる** | そのサーバーの通話だけが切れ、つなぎ直せる |
| 準備 | 登録だけ | [手順書](setup-livekit-vm.md)あり（試験用） | 未作成。[VM 2台にすると決めた](production.md#4-決めたことと替える時期) |

自社のAzureを本番で使うなら、複数台にする作業が要ります。1つの通話は1台の中に収まるので、台数を増やすと、同時に行える通話の数が増えます[^lk-multi]。

LiveKit Cloudは月$50からで、運用の手間がほとんどありません。ただし、映像と音声が国外の中継サーバーを通る可能性があります（保存はしません）。自社で動かすと、仮想マシン2台、入り口、Redisで約$260/月に加えて、更新、監視、夜間と休日の対応も自社で担います。どの構成にするか、いつ替えるかは[商用に向けた構成と運用](production.md#3-livekitを自社のazureで動かす)で決めました。アプリはどちらでも同じものを使えます。

### データベース

いまはPostgreSQLの一番小さい構成で、故障に備えた予備はありません。本番では、予備を別の建物に置く構成（稼働率 約99.99%の保証）にします。一番小さい価格帯では選べないので、General Purpose以上に上げます[^pg-ha]。東日本で選べることは、作る前にAzureの画面で確かめます。

## 4. 規模と台数

### Geminiに同時に開ける接続

**いまの上限は20本です。1つの通話で最大6本ほど使うので、同時に通話できるのは3組までの計算です。** 試験には足りますが、商用化の前に引き上げの申請が必要です。

- 効くのは、Google Cloudの「割り当てとシステム上限」にある、**Agent Platform API** の「Bidi generate content concurrent requests per project per base model for global endpoint」です。対象が `gemini-4-live-translate` の行で、値は20でした（2026年12月に画面で確認）。
- 同じ画面の「Gemini API」の行は、AI StudioのAPIキーで使う別の窓口のものです。「無制限」は1分や1日あたりの要求の回数で、同時に開ける数ではありません。このサーバーはAgent Platform API（Vertex AI）につなぐので、どちらも関係しません。
- 数えられるのは同時に開いている数で、開いた回数ではないと見ています。4分ほどで約90本を順に開いた測定（同時には最大12本）では、1回も断られませんでした。同時に最大37本ほど（計算上）開いた前の測定では、断られました。
- 1つの通話で使うのは、話していない間は2本、2人が続けて話すと6本ほどです。必要な数は「同時に行う通話の数 × 6」で見積もります。10組なら60本です。
- 断られた発言は、音声を取っておき、新しい接続で1回だけやり直します。次の発言のための接続が断られても、いまの訳は止めません。上限を7本にした擬似サーバーでも、話しながら訳す方式は33の文をすべて訳せました。

### 翻訳エージェント1台で受けられる数

翻訳エージェント1台（1コア、メモリ2GiB）で、2人が交互に話し続ける通話を増やして測りました。Geminiの代わりのテスト用サーバーを使っています。

| 同時の通話 | CPU | メモリ | CPUの上限で待たされた区間 | 字幕が出るまで |
|---|---|---|---|---|
| 3組 | 0.45コア | 1.0GB | 0% | 3.0秒 |
| 5組 | 0.68コア | 1.2GB | 1% | 2.9秒 |
| 7組 | 0.96コア | 1.3GB | 58% | 3.0秒 |

- **1台で5組までにしました。** 7組でも字幕は遅れませんでしたが、余裕がありません。
- 「字幕が出るまで」には、テスト用サーバーが返事を待たせる時間が入っています。本物の速さではなく、増やしても変わらないことを見る数字です。
- AzureのCPUの速さは、測ったPCと違います。Azureに置いた後、Azureの画面でCPUの使用率を見て直します。

| 段階 | 同時の通話 | Geminiの接続 | 翻訳エージェント | 翻訳エージェントの費用 | 翻訳費（最大） |
|---|---|---|---|---|---|
| **1. 試験** | 3組まで | 20本（いまのまま） | 1台 | 約$74/月 | 1時間 約$13 |
| **2. 試験運用** | 20組 | 120本 | 4台 | 約$300/月 | 1時間 約$88 |
| **3. 本番**（1日1,000通話、各30分） | 混む時間に約125組 | 750本 | 25台 | 約$1,900/月 | 1日 約$2,200 |
| 参考：同時に1,000組 | 1,000組 | 6,000本 | 200台 | 約$15,000/月 | 1時間 約$4,400 |

翻訳エージェントの費用は、[手順書の費用](setup-terraform.md#費用)と同じ単価で、つけたままにした場合です。1台が落ちても足りるように、実際には1〜2割多く用意します。費用の大半は翻訳です。

**上限を超える通話は、サーバーが受け付けません。** 1組でも超えると、新しい接続が断られ、すでに通話している人の訳まで抜けるためです。

- 入れなかった支援者には「翻訳が混み合っています」と表示し、一覧にも「混み合っています」と出します。ほかの通話が終わると入れます。
- 同じ言語どうしの通話は、翻訳を使わないので数えません。
- 電波が切れた人の分は、戻ってくるまで60秒間取っておきます。
- 数は、`gemini_connections`（Google Cloudで認められた本数）を6で割った数と、翻訳エージェントで受けられる数（`agent_replicas` × 5）の、少ない方です。いまは3組です。

**台数を増やす動きは、手元で確かめました**（テスト用の翻訳）。

- APIを2つ同時に動かし、接続を交互に振り分けても、通話のテストに通りました（録画のテストは除く）。1つの通話に翻訳エージェントが余分に呼ばれることもありませんでした。
- 翻訳エージェント2台で、通話を分け合えました。どちらも満員のときに始めた通話は、「翻訳を準備中」のまま待ち、1組が終わると約3秒で翻訳が始まりました。その間も、映像と音声の通話はできます。

台数は `infra/app/settings.auto.tfvars` の `agent_replicas` と `api_replicas` で変えます。100台を超えるときは、設定ファイルと、Azureの1か所あたりの上限を見直します。

**APIは3つまでです。** 1つで最大10本の接続をデータベースに開き、いまのデータベース（B1ms）で使えるのは35本までのためです[^pg-limit]。増やすときは、`infra/app/main.tf` のデータベースも大きくします（B2sなら414本）。

**台数は自動では増減させません。** 自動で減らすと、通話の途中の翻訳エージェントが止まることがあるためです。混む時間が決まってきたら、時間を決めて増やす方法を加えます。

### 1,000通話の規模にするとき

**Agent Platform APIのまま、上限の引き上げを申請します。** 20本は新しいモデルの初めの値と見ています。同じ名前の上限が、2.5世代のLiveモデルでは5,000本だったという報告があります[^gem-quota]。

Gemini APIに替えても、無制限にはなりません（Gemini APIの値は、2026年12月の画面と検索結果の抜粋による）。

| | Agent Platform API（いま） | Gemini API |
|---|---|---|
| 同時に開ける接続 | 20本。引き上げを申請できる | Live Translateの値は見つからない。別のモデル（Gemini Live 1）では、有料の段階ごとに100・250・1,000本[^gem-rate] |
| 1分あたりの入力 | 未確認 | 10万・100万・500万トークン（段階ごと）。音声は1秒25トークンなので、10万なら約66本分で尽きる計算 |
| 不正利用の監視ログ | 期間は30日とも90日とも記載がある。対象外にする申請ができる[^gem-abuse] | 55日。対象外にする手続きは見つからない[^gem-dev-log] |
| 認証 | 鍵ファイルなし（Workload Identity連携） | APIキーの管理が必要 |

- **必要な数は、1日の通話数ではなく、同時に行う通話の数で決まります。** 1日1,000通話でも、1回30分で8時間に散らばれば、同時には平均63組です。混む時間をその2倍と見ると約125組で、6倍して750本です。同時に1,000組なら、最大で6,000本です。
- **1通話あたりの本数は減らせる見込みです。** いまは、誰も話していないときも2本を開いたまま待っています。黙っている間は閉じ、話し始めてからつなぐ方法がありますが、最初の訳が遅れるので、測ってから決めます。
- **プロジェクトを分けて上限を増やす方法は使いません。** Googleの規約は、上限を回避することを禁じています[^gem-circumvent]。
- **引き上げが認められないときの備え：** 同じモデルなので、設定を替えればGemini APIにもつなげます。改修は小さく済みますが、監視ログの条件を顧客に説明し直す必要があります。
- **ほかの上限と費用：** 同時に1,000組なら、LiveKitの参加者は約3,000人（1通話に2人と翻訳エージェント）、翻訳エージェントは約200台（1台で5通話）です。翻訳費は最大で1時間 約$4,400、1日1,000通話（各30分）なら最大で1日 約$2,200です。

## 5. 費用の目安

作業者1名 + 支援者1名、月100時間の通話を想定。

| 項目 | 計算 | 月額 |
|---|---|---|
| 翻訳（Gemini） | $0.0368 × 2方向 × 6,000分 | 最大 約$440 |
| LiveKit Cloud（Shipプラン） | 基本$50。エージェントもCloudに置く場合は +$70 | $50〜120 |
| 録画（録画係） | Container Appsで、録画1時間 約$0.10。100時間分 | 約$10 + 保存料 |
| 用語の認識強化（任意。[用語カード](translation.md#6-専門用語への対応)用） | $0.0064 × 2方向 × 6,000分 | 約$77 |
| APIと翻訳エージェント（Azure） | Container Apps、PostgreSQLなど。内訳は[手順書](setup-terraform.md#費用)[^az-price] | 最大 約$150（止めている間は約$36） |

[用語優先モード](translation.md#6-専門用語への対応)を使う通話では、Geminiの翻訳費の代わりに、音声認識$0.0064 + 音声合成 最大$0.027（2027年1月以降の単価）/分がかかります。
2方向・6,000分で最大 約$400で、これにLLMの翻訳費が加わります。

**費用の大半は翻訳です。** 「翻訳オン/オフ」ボタンや、無音が続いたときの自動停止が最も効きます。

料金、LiveKit Cloudの地域、PostgreSQLの保証は、検索結果と公式ページの抜粋で確かめたものです。契約の前に、各社の公式ページで確かめ直してください。

[^lk-price]: [LiveKit: Pricing](https://livekit.com/pricing)、[LiveKit Pricing Explained](https://www.dograh.com/hub/blogs/livekit-pricing)
[^lk-region]: [LiveKit Pricing](https://livekit.com/pricing)、[Regions and endpoints](https://docs.livekit.io/deploy/admin/regions/endpoints/)
[^lk-multi]: [LiveKit: Distributed multi-region](https://docs.livekit.io/transport/self-hosting/distributed.md)
[^pg-ha]: [Azure Database for PostgreSQL: High availability](https://learn.microsoft.com/en-us/azure/postgresql/high-availability/concepts-high-availability)
[^gem-quota]: [Live APIの同時接続の上限に関する質問（開発者フォーラム）](https://discuss.ai.google.dev/t/official-concurrent-session-rps-limits-for-gemini-live-api-where-are-they-documented/174664)、[ADK: Run configuration（引き上げの申請方法）](https://google.github.io/adk-docs/streaming/dev-guide/part4/)（検索結果の抜粋で確認）
[^gem-rate]: [Rate limits (Gemini API)](https://ai.google.dev/gemini-api/docs/rate-limits)
[^gem-abuse]: [Abuse monitoring (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/abuse-monitoring)、[Data residency (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/data-residency)
[^gem-dev-log]: [Does the Gemini API store your API prompts?（第三者のまとめ）](https://www.developersdigest.tech/models/data-retention/google)、[Gemini Developer API, paid tier: terms and exceptions（第三者のまとめ）](https://zdr.dev/e/gemini-api-paid)（検索結果の抜粋で確認。Googleの公式ページでは未確認）
[^gem-circumvent]: Google APIs利用規約 2(d)。[開発者フォーラムでの引用](https://discuss.ai.google.dev/t/clarification-on-tos-section-2d-multi-account-free-tier-api-key-failover-vs-byok/205827)で確認し、規約の本文は未確認
[^az-price]: [Azure Retail Prices API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices) で2026-12-27に確認した単価から計算
[^pg-limit]: [Microsoft: Limits in Azure Database for PostgreSQL](https://learn.microsoft.com/en-us/azure/postgresql/configure-maintain/concepts-limits)
