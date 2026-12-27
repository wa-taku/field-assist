# 遠隔作業支援 + リアルタイム双方向翻訳アプリ 構成検討書

調査日: 2026-12-26（第10版: 2026-12-27） / 状態: 1対1の試作アプリとサーバーを作成済み。録画・字幕の履歴とログインも実装した。翻訳PoC、実機、本物のEntra・LiveKit Cloud・Azureでの確認はこれから

## 1. 結論

| 領域 | 採用 | 理由 |
|---|---|---|
| アプリ | Flutter（iOS / Android。将来はWebも同じコードから） | 公式SDKが3環境に対応 |
| 映像・音声の配信 | **LiveKit**（WebRTC） | 公式Flutter SDKと、Gemini対応の翻訳用部品が揃っている。AWS等との比較は4章 |
| 翻訳 | **Gemini 4 Live Translate**（Google Cloud経由で契約） | 東南アジアの言語に対応し、用語集も渡せる |
| 業務バックエンドと**保存** | **Azure 東日本リージョン** | 録画・字幕・履歴はすべてここに置く |
| ログイン | **Microsoft Entra External ID** | 顧客企業の人も使える → 3章 |

### 決定事項

| 項目 | 決定 |
|---|---|
| 対象言語 | Gemini 4 Live Translateの対応言語（70以上）の範囲。**最初に試すのは日本語・英語・中国語** |
| 音声の国外処理 | 可 |
| 音声の国外保存 | 不可。**LiveKitの録画サーバーに置かれる一時ファイルも不可**。Googleの一時的な監視ログだけは許容 → 6章 |
| 専門用語 | 標準の用語集機能に加え、代替の仕組みを並行して用意 → 5章。現場の用語は未定のため、PoCは仮の用語集で行う |
| アプリの構成 | **配信者（作業者）と支援者は同じアプリを使う**。「配信する」「配信を見る」をボタンで選ぶ → 3章 |
| 配信あたりの人数 | **初期は配信者1人と支援者1人**。後から複数の支援者に対応する → 3章 |
| LiveKitの運用 | **初期はLiveKit Cloud（録画なし）。録画を使うときは、Azure東日本に自前で構築** → 6章 |
| 録画と字幕の履歴 | **残すかと保存期間を、録画と字幕で別々に設定できる** → 6章 |
| 試す順番 | **先に通話と翻訳を試し、録画はその後**。手順は [trial.md](trial.md) |
| ログイン | **Entra External ID**。外部の顧客も使う可能性がある → 3章 |
| iPhone版 | Macとアカウントが用意できてから。当面はAndroidで進める |
| 支援者の端末 | 初期はスマートフォンアプリ。将来はPCブラウザ |
| 作業者の端末 | アプリは**スマートフォンで動かす**。初期はスマートフォンのカメラ・マイク・スピーカーを使う |
| スマートグラスなど | 将来、スマートフォンにつなぐ周辺機器として使う（文字表示、マイク、スピーカーなど）。**製品は固定しない**。文字はグラスのファームウェアに内蔵されたものを使う → 7章 |

Azure Communication Servicesは、単体サービスとしては2028-09-30に終了するため候補から外しています[^acs]。

## 2. 前提の整理

「配信サービス」には2種類あり、本件に必要なのは後者です。

| 方式 | 遅延 | 本件への適合 |
|---|---|---|
| ライブ配信型（HLS等。例: Amazon IVS Low-Latency） | 3〜5秒[^ivs-feat] | 不可。指示が作業に間に合わない |
| **双方向通話型（WebRTC）** | 1秒未満 | 適合。映像は片方向でも、音声が双方向のため |

## 3. 全体構成

```mermaid
flowchart LR
  W["アプリ:「配信する」<br/>作業者"]
  S["同じアプリ:「配信を見る」<br/>支援者（将来: PCブラウザも）"]
  subgraph LK["LiveKit（映像・音声の中継）"]
    R["ルーム"]
  end
  subgraph AZ["Azure 東日本"]
    API["API<br/>Container Apps"]
    AG["翻訳エージェント<br/>作業者 → 支援者の言語<br/>支援者 → 作業者の言語"]
    DB[("PostgreSQL<br/>履歴・字幕")]
    BL[("Blob<br/>録画")]
  end
  M["Gemini 4<br/>Live Translate"]
  G["外部デバイス（将来）<br/>スマートグラスなど"]
  G <-. "表示・音声・映像" .-> W
  W -- "映像 + 音声" --> R
  S -- "音声" --> R
  R -- "映像 + 翻訳音声 + 字幕" --> S
  R -- "翻訳音声 + 字幕" --> W
  R <--> AG
  AG <-- "方向ごとに1接続" --> M
  W -. "認証・入室トークン" .-> API
  S -. "認証・入室トークン" .-> API
  API --> DB
  R -- "録画" --> BL
```

APIと翻訳エージェントは、Container Appsで別々に動かします。データベースは仮想ネットワークの中に置き、インターネットからはつなげません。
Geminiへの接続には鍵ファイルを使わず、AzureのIDを示して短い間だけ使える権限を受け取ります（Workload Identity連携）。

### 処理の流れ

1. 作業者が「配信する」を押すと、APIがルームを作り、短命の入室トークンを発行する。
2. 支援者が「配信を見る」を押し、一覧から配信を選んで入室する。映像は翻訳を通さず直接届くので遅れない。
3. 支援者が入室した時点で翻訳を始める。翻訳エージェントが話者の音声を受け取り、モデルに流し、翻訳音声と字幕をルームに返す。
4. 各端末は「相手の映像」「自分の言語の翻訳音声」「字幕（原文と訳文）」を受信する。相手の原音は消音か小音量にする。

### 1つのアプリで役割を選ぶ

ホーム画面に2つのボタンを置きます。役割はアカウントに固定せず、**配信のたびに選びます**。

| | 「配信する」 | 「配信を見る」 |
|---|---|---|
| 次の画面 | カメラの確認 → 配信開始 | 配信中の一覧 → 選んで入室 |
| 送るもの | 映像 + 音声 | 音声のみ |
| 受け取るもの | 翻訳音声 + 字幕 | 映像 + 翻訳音声 + 字幕 |
| 端末に求める許可 | カメラ、マイク | マイクのみ |
| 入室トークンの権限 | カメラとマイクを送信できる | **マイクだけ**送信できる |

- **権限はサーバーで決める。** ボタンは画面を選ぶだけで、送信できるものはAPIが発行する入室トークンで制限する。
  LiveKitのトークンは、送信元をカメラとマイクの単位で指定できる[^lk-token]。
- **一覧には、自分が見てよい配信だけを出す。** 配信の開始と終了はLiveKitからの通知でAPIが記録し、アプリの強制終了や通信切断で終わった配信も一覧から消す。
- **1つの配信に配信者は1人。** 1台の端末で配信と視聴は同時に行わない。役割を変えるときは、退出してホーム画面から選び直す。
- **通話、翻訳、字幕の処理は共通にする。** 分けるのは画面と、送る映像・音声の設定だけにする。7章の4つの部品も両方の役割で使う。
- **支援者がいない間は翻訳を動かさない。** 相手の言語が決まらず、費用もかかるため。

### 1対1から複数の支援者へ広げる

初期版は1対1に限定します。ただし、後で作り直さずに済むよう、次の点は最初から複数人を前提に作ります。

| 項目 | 初期版（1対1） | 複数対応で変えること | 最初から守ること |
|---|---|---|---|
| 人数の上限 | 支援者1人。2人目には一覧で「対応中」と表示し、入室させない | 上限を上げる | 上限はアプリに書かず、**APIの設定値**にする |
| 参加者の記録 | 2人 | 3人以上 | 1つの配信に参加者を何人でも登録できるデータ構造にする |
| 翻訳 | 2セッション | 人数と言語に応じて増減 | 「誰の声を、何語に」の組で起動する。同じ言語の支援者は1つの訳を共有する |
| 字幕 | 相手の発言だけ | 発言者の名前を表示 | 字幕データに、発言者と言語を必ず含める |
| 話す順番 | 制御しない | 同時に話したときの扱いを決める（例: 「押して話す」、発言者を1人に限る） | マイクのオン/オフを、サーバーからも制御できるようにする |

人数の確認はAPIが入室トークンを発行するときに行い、2人が同時に押しても1人だけが入れるようにします。
通信が切れた支援者は、同じ人として入り直せるようにします。

### ログインと会社の区切り

社外の顧客も使うため、社員向けのEntra IDではなく、**Entra External ID**を使います[^entra]。

| | Entra ID（社員向け） | **Entra External ID** |
|---|---|---|
| 想定する利用者 | 自社の社員と、招待したゲスト | **顧客や取引先** |
| Microsoftアカウントのない作業者 | ゲストとして1人ずつ招待 | **メールに届くコードで自分で登録できる** |
| 顧客企業の自社アカウント | ゲストとして招待 | 企業のEntra IDと連携できる |
| 料金 | 利用者ごとのライセンス | 月間5万人まで無料[^entra-price] |

- サインインしただけでは何も見えません。会社ごとの**招待コード**を入力して参加します。配信と履歴は、同じ会社の人だけに見えます。
- テナントの国/地域は**作成後に変更できない**ため、日本を選びます。利用者情報を日本国内だけに置く「Go-Local」は有料の追加機能で、単価は未確認です。
- 設定手順は [setup-entra.md](setup-entra.md) にあります。

### 設計上の要点

- **翻訳は1方向につき1セッション。** 1セッションに設定できる出力言語は1つだけなので、双方向には2つ必要になる[^sdk]。
- **エージェントは1つの配信に1つ。その中で、翻訳を「誰の声を、何語に」の組ごとに動かす。** 第7版までは方向ごとに
  エージェントを分ける案だったが、組ごとに音声トラックを分け、字幕に発言者と言語を入れれば、1つでも混ざらない。
  人数が増えても、エージェントの数は変わらない。
- **翻訳が止まっても会話は続ける。** エージェントが落ちたら相手の原音に戻し、APIが別のエージェントを呼び直す。
  通信の復旧で2つになったときは、片方だけが残る。
- **エージェント1台が受け持つ数は、通話数で決める**（現在は10。負荷試験で見直す）。CPU使用率で決めると、一時的な負荷で新しい通話を断ることがある。
- **翻訳はサーバー側で行う。** 端末から直接モデルに接続する方式も可能だが、APIキー管理、履歴の国内保存、端末の電池消費の点で不利。
- **複数の支援者に対応すると、翻訳のセッションが増える。** 必要な数は、話す人ごとに「その声を何語に訳すか」を足したもので、
  1つ増えるごとに月100時間で最大 約$220が加わる。1対1なら2つ。支援者が2人で同じ言語なら3つ、3人とも違う言語なら4つ
  （支援者どうしの会話も訳す場合は6つ）になる。

## 4. 配信基盤の比較（AWSなど）

**結論: LiveKitを推奨します。次点はAmazon IVS Real-Timeです。** 差がつくのは料金ではなく、自作しなければならない範囲です。

| 観点 | **LiveKit** | Amazon IVS Real-Time | Amazon Chime SDK | Agora |
|---|---|---|---|---|
| Flutter SDK | **公式**（月 約44万DL） | 個人製のみ（最大でも月 約450DL） | 個人製のみ（月 約100DL） | **公式**（月 約9.5万DL） |
| 翻訳サーバーとの接続 | **Gemini用の部品が既にある**（ベータ版） | 2026-11にサーバー用SDKが公開（C / Go）。Gemini連携は自作[^ivs-linux] | 音声の取り出しは可能。**翻訳音声を会議に戻す公式手段は見つからず** | 今回は未調査 |
| 録画の国内保存 | Azure Blob（東日本）へ直接出力 | **S3（東京）へ直接出力**[^ivs-rec] | S3 | 未調査 |
| 外部カメラの映像入力（将来） | 可能。ただしFlutterからは橋渡しの実装が必要 | 未調査 | 未調査 | **Flutterから直接可能** |
| PCブラウザ | 可 | 可 | 可 | 可 |
| 自社環境への移設 | **可**（オープンソース） | 不可 | 不可 | 不可 |
| 配信費（月100時間 ※） | $50〜120 | 約$20 | 約$41 | 約$42 |

※ 作業者 + 支援者 + 翻訳エージェント2つの想定（第7版までの構成。エージェントは1つになったので、実際はこれより少し下がる）。IVSは日本・東南アジアの単価（映像$0.092/時、音声のみ$0.0092/時）[^ivs-price]、
Chimeは$0.0017/分[^chime]、Agoraは第三者サイトの掲載価格で計算。無料枠は含めていない。

### 読み取り方

- **料金は決め手になりません。** 最安のIVSと比べた差は月$30〜100で、翻訳費（月 最大 約$440）より小さいためです。
- **IVSを選ぶと、2つの部品を自社で作り、保守することになります。** iOS/Android両方のFlutter連携と、Goで書くGemini翻訳サーバーです。
- **IVSの強み**は、AWSが運用してくれること、東京のS3に録画できること、視聴者が多数になっても伸ばせることです。
- **LiveKitの弱み**は、翻訳用の部品がベータ版であることと、Cloud版の一部機能が米国かEUにデータを保存すること（6章で対処）です。

### IVSに切り替えるべき条件

- 1つの配信を数百人以上が視聴する用途が主になった
- 会社の方針でAWSへの統一が必須になった
- LiveKitがPoCで接続品質の基準を満たさなかった

## 5. 翻訳モデル: Gemini 4 Live Translate

| 項目 | 内容 |
|---|---|
| 状態 | GA（2026-12-02公開）[^gem-doc] |
| 確認できた対応言語 | 日本語、英語、中国語（簡体字・繁体字。広東語は未確認）、ベトナム語、タイ語、インドネシア語、フィリピン語、ミャンマー語、クメール語（ほか計70以上）[^gem-doc] |
| 料金（1方向・1分） | 最大 約$0.037（入力$0.0053 + 出力$0.0315）[^gem-price] |
| 話し始めから訳が出るまで | 平均1.83秒（Google自社評価）[^gem-eval] |
| 用語集・指示文 | **可**。接続開始時のみ設定でき、途中では変更不可[^gem-doc] |
| 1接続の長さ | 最大60分。以降は再接続が必要[^gem-guide] |
| 処理場所 | globalのみ。東京リージョンの指定は不可[^gem-doc] |

比較したgpt-realtime-translateは出力が13言語のみで、東南アジアではベトナム語とインドネシア語にしか対応していません[^oai-cook]。

**品質は未知数です。** Googleの評価は12言語ペアの平均で、東南アジアの言語は「インドネシア語→英語」だけ、日本語は「英語→日本語」だけです[^gem-eval]。
まず日本語・英語・中国語で方式を比べます。**日本語とタイ語・ミャンマー語などの組み合わせは評価されていない**ため、提供する前に言語ごとに確かめます。

### 発言が抜ける問題

試験で、支援者（PC）の発言が配信者側に訳されないことがありました。原因になりうるものは、アプリとGeminiの両方にあります。

| 原因 | どちらの問題か | 対応 |
|---|---|---|
| 訳をスピーカーで再生している間と、その後の約0.5秒、マイクを止めていた。すぐ返した返事の出だしが消える | アプリ | 再生後に止める時間を0.1〜0.3秒に短縮。PCのブラウザでは初めから止めない。再生中もボタンで割り込める |
| 話している途中で相手の訳が流れ始めると、そこから先が消える | アプリ | 話している間は止めない |
| 原文と訳を1文ずつ対応させていたため、区切りの数が違うと、訳が別の原文に付く | アプリ | 訳が追いつくまでに話した分を、1つの字幕にまとめる |
| 1〜2秒の間を置いた後の、最初の言葉が抜ける・聞き違えられる、という報告がある[^gem-drop] | Gemini（開発者の報告。Googleの回答は見つからず） | 直せない。文字か訳がまったく返らなければ、話した人に「もう一度」と知らせる |
| 同じ出だしの文を続けると、音声だけが前の訳になる、という報告がある[^gem-replay] | Gemini（同上） | 直せない。字幕の訳は正しいとされる |

Geminiの抜けが実際の作業で目立つ場合は、発言の区切りをこちらで決めて1つずつ送る方法を試します。非公式の実装例はありますが[^gem-segment]、訳が出るのは遅くなります。

### 専門用語への対応

> **第2版からの訂正:** 「用語集を渡せない」と書いていましたが、誤りでした。Gemini 4 Live Translateは、接続開始時の指示文で
> 用語集を渡せます[^gem-doc]。旧版の3.5では、指示文が無視されるという報告があります[^gem-forum]。

3つの層で備えます。層1と2は初期版から入れ、層3は切り替えられる予備として並行して検証します。

| 層 | 仕組み | 音声の訳 | 画面の訳 | 遅延 | 追加費用（月100時間） |
|---|---|---|---|---|---|
| **1. 用語集つき同時翻訳** | 用語集をGeminiに渡す | 改善が見込める | 改善が見込める | 変わらない見込み | ほぼなし |
| **2. 用語カード** | 原文の字幕から用語を検出し、登録済みの正しい訳と写真を画面に出す | 変わらない | **登録どおりに表示** | 変わらない | なし。認識を強化する場合 約$77 |
| **3. 用語優先モード** | 音声認識 → 用語集つきLLM翻訳 → 音声合成 | **用語集を適用しやすい** | **用語集を適用しやすい** | 増える（文の区切りを待つ） | 翻訳費が層1の代わりに 約$400 + LLM費 |

- **層2が安全網です。** 音声の訳が誤っても、原文から用語を検出できれば、画面には登録済みの正しい訳が出ます。
  原文の聞き取り自体が外れると出ないため、その場合は専門用語を登録した音声認識を併用します（表の「認識を強化する場合」）。
- **層3の部品はLiveKitに揃っています。** 音声認識（Gemini Transcribe Live）には専門用語を最大1,000語登録できます。
  ただし効果が高いのは100語程度までとされています[^gem-stt]。音声合成もタイ語・ベトナム語・ミャンマー語・クメール語に対応しています[^gem-tts]。
- **切り替えてもアプリの改修は不要です。** どの層でも、アプリが受け取るのは「翻訳音声と字幕」で同じだからです。言語や現場ごとに使い分けられます。

**用語集の作り方**（3層で共通のデータを使う）

- 用語、読み・言い換え、言語別の訳、「訳さない」指定、分類（現場・設備）、写真を、Azureのデータベースで管理する
- 通話の開始時に、現場や設備に関係する用語だけを選んで渡す（目安は100語以内）
- 誤訳した字幕をタップして報告できるようにし、用語集の候補に追加する

**実装上の注意:** LiveKitの翻訳部品（1.9.7）には用語集を渡す項目がなく、小さな拡張が必要です。設定に正しく組み込めることはコードで確認しましたが、
実際のGeminiには未接続です。また、部品の初期値は旧版の3.5なので、`gemini-4-live-translate` を明示します[^lk-src]。

## 6. 「保存は国内のみ」を守る方法

処理は国外でも、音声・字幕が国外に残らないようにします。Googleの監視ログだけは例外として許容します。

| 残りうる場所 | 初期設定での動作 | 対処 |
|---|---|---|
| Gemini: 不正利用監視ログ | 入出力が一時的に保存されうる。期間は30日とも90日とも記載があり、モデルの区分による[^gem-abuse] | **許容**。期間は契約時に確認し、顧客への説明に含める |
| Gemini: キャッシュ | 最大24時間。一部はディスクに保存[^gem-zdr] | プロジェクト設定で無効化 |
| Gemini: セッション再開機能 | オフ。有効にすると最大24時間保存[^gem-zdr] | 使わない。LiveKitの部品も使っていないことを確認済み[^lk-src] |
| **LiveKit Cloud: エージェント監視機能** | 録音・字幕・ログを**米国かEU**に30日保存[^lk-obs] | プロジェクト設定で無効化。エージェントのコードでも常に止める |
| LiveKit Cloud: 録画中の一時ファイルと予備保存 | 一時ファイルは、録画が終わるまで録画サーバーに置かれる。場所は日本とは限らない。予備保存は、有効だと失敗時に7日残る[^lk-backup] | **Cloudでは録画しない。** 接続先がCloudなら、録画を始められないようにサーバーで止める |
| 自前構築のLiveKit: 録画中の一時ファイル | 録画サーバーのディスクに置かれ、保存先に送ると消える | Azure東日本に置く。予備の保存先は設定しない |
| 録画・字幕・履歴・用語集 | − | Azure Blob / PostgreSQL（東日本）。複製先も西日本に限定 |
| アプリのログ | 字幕が混入しうる | 本文をログに出さない。ログ基盤も東日本に置く |

契約は、個人開発者向けのGemini API（AI Studio）ではなくGoogle Cloud経由にします。無料枠は入力が製品改善に使われるため、テストでも実際の現場音声を流さないでください。

### 録画と字幕の履歴

残すかどうかと保存期間を、録画と字幕で別々に、配信ごとに決めます。**既定はどちらも残しません。**

| | 録画 | 字幕 |
|---|---|---|
| 内容 | 配信者の映像。音声は左が原音、右が翻訳 | 原文、訳文、用語 |
| 保存先 | Azure Blob Storage | PostgreSQL |
| 始まり | 支援者が入ったとき | 翻訳が動いている間 |
| 期限が来たら | 自動で削除 | 自動で削除 |

- 期限を過ぎたものは、削除の処理が動く前でも画面には出しません。
- 録画する配信は、入る前の一覧と通話中の画面で、支援者にも分かるようにしました。
- 見られるのは通話の参加者だけ、期間の変更と削除は配信者だけです。
- 翻訳をオフにしている間と、同じ言語どうしの会話は、字幕が作られないため残りません。
- **録画できるのは、LiveKitを自前で動かしているときだけです。** Cloudにつないでいる間は、アプリで録画を選べず、保存先を設定してもサーバーが録画を始めません。
- 録画の開始には数秒かかることがあり、その前に終わったごく短い通話は、録画が残りません。
- 参加の記録（誰が、いつ）は、録画と字幕を残さない場合もデータベースに残ります。
- データベースのバックアップにも、削除した字幕が保持期間の間だけ残ります。

### LiveKitはCloudか自前構築か

| | LiveKit Cloud | Azure東日本に自前構築 |
|---|---|---|
| 録画 | **使わない**（一時ファイルが国外に置かれうるため） | 使える。一時ファイルも東日本 |
| 映像・音声の経路 | 国外の中継サーバーを通る可能性がある | 東日本の自社サーバー |
| 運用負荷 | ほぼなし | 更新、監視、障害対応が必要 |
| 回線の制限への強さ | 443番だけを通すネットワークにも対応 | 初期の構成では未対応。必要ならTURNを加える |
| 固定費 | $50/月 | 仮想マシン 約$181/月[^az-vm]。使わない間は止められる |
| 使う時期 | 通話と翻訳の試験 | 録画を使い始めるとき |

自前構築の設定と手順は [setup-azure-livekit.md](setup-azure-livekit.md) にあります。仮想マシン1台に、LiveKit、録画サーバー（4コア・4GB以上が推奨[^lk-egress]）、
両者の連絡に使うValkey（Redisと同じ使い方ができるOSS）、証明書を自動取得するCaddyを置きます。リージョンは日本以外を選べません。

アプリはどちらでも同じものを使え、サーバーの設定を変えるだけで移れます。録画サーバーだけを自前にしてLiveKit Cloudと組み合わせる方法は、
公式の構成にないため採りません。

## 7. スマートグラスなど外部デバイスへの備え

初期版はスマートフォンだけで動かします。将来どの製品をつないでも、**通話・翻訳の処理を変えずに済む**構造にしておきます。

### 設計: 入出力を4つの部品に分ける

```mermaid
flowchart LR
  CORE["通話・翻訳の処理<br/>（デバイスを意識しない）"]
  V["映像入力"] --> CORE
  A["音声入力"] --> CORE
  CORE --> O["音声出力"]
  CORE --> T["文字表示"]
```

| 部品 | 初期版で作るもの | 将来の差し替え先 | 追加の難しさ |
|---|---|---|---|
| **音声入力・音声出力** | スマートフォンのマイクとスピーカー | Bluetoothのマイク・スピーカー | **低い。** 標準のBluetoothヘッドセットとして動くデバイスなら、LiveKitのSDKが自動で切り替える[^lk-audio] |
| **文字表示** | スマートフォンの画面 | グラスのディスプレイ | 中。製品ごとの接続部分を追加する |
| **映像入力** | スマートフォンのカメラ | グラスや外付けのカメラ | 高い。LiveKitのFlutter SDKには外部映像を渡す公開機能が見当たらず、iOS/Androidそれぞれにネイティブの実装が必要 |

4つは**別々に選べる**ようにします。たとえば「映像はスマートフォン、文字と音声はグラス」という組み合わせもできます。

### 初期版から守る設計ルール

1. **通話・翻訳の処理は、カメラや画面を直接呼ばない。** 必ず上の4つの部品を通す
2. **デバイスの能力を問い合わせてから使う。** カメラの有無、表示できる文字数、表示できる言語などを部品が答える
3. **接続が切れたらスマートフォンに自動で戻す。** 通話は切らない
4. **字幕は表示方法から切り離す。** 原文・訳文・言語・用語をデータとして持ち、画面の大きさに合わせて整形する。スマートフォンには常に全文を出す
5. **グラスには文字データ（テキスト）を送る。** 表示にはファームウェア内蔵の文字を使い、アプリで画像に変換しない
6. **内蔵されていない言語はグラスに送らない。** 文字が抜けたまま表示される製品があるため[^glyph]、表示できる言語を部品に持たせ、
   対象外の言語は翻訳音声とスマートフォンの画面で伝える
7. **スマートフォンをポケットに入れても音声と翻訳が続くようにする。** グラス利用時は画面を見ないため
8. **回り込み対策を、マイクとスピーカーの組み合わせごとに変えられるようにする**

### 初期版ではやらないこと

- 特定の製品のSDKの組み込みや、製品名を前提にしたコード
- 外部カメラの実装。差し替え口だけを用意する

### 備えができているかの確かめ方

- **音声:** 市販のBluetoothヘッドセットを通話中に抜き差しし、切り替わりとスマートフォンへの復帰を確認する
- **文字表示:** 数行だけ表示する「仮想の小型ディスプレイ」を作り、通話処理を変えずに字幕を出せるか確認する

どちらもグラスの実機なしで検証できます。製品を選ぶ段階では、iOS/Android両対応の開発キットの有無、対象言語の文字がファームウェアに内蔵されているか（日本語、簡体字、将来の東南アジアの言語）、通話用のマイクとして使えるか、の3点を先に確認します。

## 8. 主なリスクと対策

| リスク | 内容 | 対策 |
|---|---|---|
| **東南アジア言語の品質** | 公開された評価がほとんどない | 言語ごとにPoCし、合格した言語から提供 |
| **専門用語の誤訳** | 用語集を渡せるが、守られる度合いは不明 | 5章の3層で備える |
| **翻訳音声の回り込み** | スマートフォンやグラスの**スピーカー**から出た翻訳音声をマイクが拾い、再び翻訳されてループする | エコー除去に加え、**翻訳音声の再生中はマイク入力を翻訳に送らない**。「押して話す」モードも用意。イヤホンが最も確実 |
| **現場騒音** | 認識精度が落ちる | ノイズ抑制。実際の騒音環境で試験 |
| **誤訳による事故** | 数値、単位、否定の誤訳が危険につながる。旧版の3.5では、長文で肯定と否定が逆になる報告がある[^gem-forum] | 原文と訳文を併記。重要指示は確認ボタンを必須にする |
| **数秒の遅延** | 訳は同時には届かない | 「止まれ」等の緊急指示は、翻訳を通さない定型ボタン（警告音 + 多言語表示）にする |
| **iOSの背景動作** | アプリを背景に回すと、原則カメラが止まる | 配信中は前面表示を維持し、中断を支援者に表示 |
| **60分の接続上限** | 長時間の作業では途中で再接続が必要 | LiveKitの部品が自動で再接続する。切替時の訳の欠落をPoCで確認 |
| **自前構築のLiveKitの停止** | 仮想マシンが1台のため、故障や更新の間は通話できない | 試験運用まではこの構成とし、本格運用の前に複数台にするかを決める |
| **部品がベータ版** | LiveKitの翻訳部品は仕様が変わりうる | バージョン固定。自社コードから直接触る範囲を薄く保つ |

## 9. 費用の目安

作業者1名 + 支援者1名、月100時間の通話を想定。

| 項目 | 計算 | 月額 |
|---|---|---|
| 翻訳（Gemini） | $0.0368 × 2方向 × 6,000分 | 最大 約$440 |
| LiveKit Cloud（Shipプラン） | 基本$50。エージェントもCloudに置く場合は +$70 | $50〜120 |
| 録画を使う場合: Azureの仮想マシン | $0.248/時 × 730時間[^az-vm]。LiveKit Cloudの代わりになる | 約$181 + ディスク、通信量、録画の保存料 |
| 用語の認識強化（任意、層2） | $0.0064 × 2方向 × 6,000分 | 約$77 |
| APIと翻訳エージェント（Azure） | Container Apps、PostgreSQLなど。内訳は[手順書](setup-azure-api.md#費用)[^az-price] | 最大 約$150（止めている間は約$36） |

用語優先モード（層3）を使う通話では、Geminiの翻訳費の代わりに、音声認識$0.0064 + 音声合成 最大$0.027（2027年1月以降の単価）/分がかかります。
2方向・6,000分で最大 約$400で、これにLLMの翻訳費が加わります。

**費用の大半は翻訳です。** 「翻訳オン/オフ」ボタンや、無音が続いたときの自動停止が最も効きます。

料金は検索結果と公式ページの抜粋に基づきます。契約前に各社の料金ページで再確認してください。

## 10. 進め方

| 段階 | 内容 | 次に進む条件 |
|---|---|---|
| **1. 翻訳PoC** | 専門用語、数値、否定を含む模擬会話を録音し、下の3条件で比べる。アプリは作らない | 言語ごとに、使う方式が決まる |
| **2. 通話PoC** | Flutter最小アプリ（ホーム画面で「配信する」「配信を見る」を選ぶ） + LiveKit + 翻訳エージェント。入出力は7章の4部品に分ける | 実機のスピーカーとモバイル回線で、回り込みなく会話が成立する。Bluetoothヘッドセットへの切替と復帰ができる |
| **3. 初期リリース** | 認証、配信の一覧と閲覧権限、呼び出し通知、字幕履歴、用語集の管理、用語カード、録画（東日本に保存） | 限定した現場で試験運用できる |
| **4. 複数の支援者** | 人数の上限を上げ、発言者の表示と話す順番の制御を追加 | − |
| **5. PCブラウザ** | 支援者画面をFlutter Webで提供 | − |
| **6. 外部デバイス** | その時点で製品を選び、7章の差し替え口に接続部分を追加 | − |

**現在の状況:**

- **段階1:** 比較プログラムを [`poc/translation`](../poc/translation/README.md) に用意済み。Geminiへの実接続は未実施。
- **APIと翻訳エージェントのAzureへの配置:** 定義ファイルと[手順](setup-azure-api.md)を用意済み。同じCPU・メモリの上限のコンテナで通話を確認した。Azureへの作成は未実施。
- **LiveKitの自前構築:** Azureの定義ファイルと手順を用意済み。同じ設定をPCの中で動かし、通話、録画、保存、再生、削除を確認した。Azureへの作成は未実施。
- **段階2:** 試作のアプリとサーバーを作成済み（動かし方は [README](../README.md)）。テスト用の翻訳を使い、ブラウザ2台での通話、
  再接続、エージェント停止からの復帰、録画と字幕の保存・再生・削除を確認した。Android版はビルドでき、エミュレーターで配信した映像がブラウザの支援者に届き、録画にも残った。
  **iPhone版のビルド（Macが必要）、実機での動作、回り込み、Bluetooth、背景動作は未確認。**

**翻訳PoCの比較条件:** A. 用語集なし / B. 用語集つき同時翻訳（層1） / C. 用語優先モード（層3）

**測る項目:** 用語の正答率、数値・否定の正答率、訳が出るまでの時間。Bで業務に足りる言語はBを使い、足りない言語だけCを使います。

## 11. 決めていただきたいこと

1. アプリの正式な名前とID（現在は仮の「遠隔支援」と `com.example.remote_assist`。IDはストア公開後に変更できない）
2. 録画するかどうかを、配信者ではなく会社の管理者が決める必要があるか（現在は配信者が決める）
3. 同時通話数と月間利用時間
4. 配信できる人、見られる人を制限するか（現在は、同じ会社の全員が両方できる）
5. 現場の用語（決まり次第。30〜50語程度）

## 12. 未確認の事項

この環境からは各社の公式ドキュメントを直接開けず、料金・リージョン・対応言語・データ保存の条件は検索結果の抜粋で確認しました。次の点は確認できていません。

- 実際のGeminiの応答で、字幕の原文と訳文が正しく対応するか（擬似サーバーでは確認済み。翻訳が動くことは、本物のGeminiで確認済み）
- 発言が抜ける割合と、その原因の内訳。Geminiの抜けは、本物でしか確かめられない
- 端末のスピーカーで話しながら訳を聞いたとき、訳の音がマイクに入らないか（特にPCのブラウザ）
- Gemini 4 Live Translateが用語集をどの程度守るか。効果を示す情報は、第三者による小規模な試験1件のみ
- 本物のEntra External IDでのサインインと、LiveKit Cloudへの実接続（同じ条件の模擬環境では確認済み）
- Azure Container Appsでの動作。特に、翻訳エージェントとLiveKitの間のUDP通信の安定性と、鍵ファイルを使わないGeminiへの接続（擬似的なやり取りでは確認済み）
- 自前構築の構成の、Azure上での動作。1台で同時に通話・録画できる数、長時間の録画
- 監視ログの正確な保存期間と保存場所
- Geminiの出力料金が無音中にもかかるか
- Azure上で動かすエージェントに、LiveKit Cloudのエージェント料金がかからないこと
- LiveKit Cloudで日本だけに経路を限定できるか（固定はScaleプラン以上で、公開されている区分は「日本 + シンガポール」）[^lk-region]
- 外部カメラの映像をFlutterアプリからLiveKitへ渡す具体的な実装方法（ネイティブのAndroid SDKに受け口があることは確認済み）

## 出典

[^acs]: [ACS Retirement and breaking changes guide (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/communication-services/acs-retirement-and-breaking-changes-guide)
[^ivs-feat]: [Amazon IVS Features](https://aws.amazon.com/ivs/features/)
[^ivs-linux]: [Amazon IVS Real-Time Streaming Linux broadcast SDK](https://aws.amazon.com/about-aws/whats-new/2026/11/amazon-ivs-real-time-streaming-linux-broadcast-sdk/)、[Build conversational voice agents on WebRTC with Amazon IVS](https://aws.amazon.com/blogs/machine-learning/build-conversational-voice-agents-on-webrtc-with-amazon-ivs/)
[^ivs-rec]: [IVS Individual Participant Recording](https://docs.aws.amazon.com/ivs/latest/RealTimeUserGuide/rt-individual-participant-recording.html)
[^ivs-price]: [Amazon IVS Pricing](https://aws.amazon.com/ivs/pricing/)
[^chime]: [Amazon Chime SDK Pricing](https://aws.amazon.com/chime/chime-sdk/pricing/)
[^sdk]: 公式SDKの型定義で確認: [openai 3.76.1](https://pypi.org/project/openai/3.76.1/) の `RealtimeTranslationSession`、[google-genai 3.12.0](https://pypi.org/project/google-genai/3.12.0/) の `TranslationConfig`
[^lk-src]: ソースコードで確認: [livekit-agents 1.9.7](https://pypi.org/project/livekit-agents/1.9.7/) の `beta/translation`、[livekit-plugins-google 1.9.7](https://pypi.org/project/livekit-plugins-google/1.9.7/)。Flutter SDKの利用状況は pub.dev（[livekit_client](https://pub.dev/packages/livekit_client)、[agora_rtc_engine](https://pub.dev/packages/agora_rtc_engine)、[ivs_broadcaster](https://pub.dev/packages/ivs_broadcaster)、[aws_ivs_realtime](https://pub.dev/packages/aws_ivs_realtime)、[flutter_amazon_chime](https://pub.dev/packages/flutter_amazon_chime)）
[^gem-doc]: [Gemini 4 Live Translate (Google Cloud)](https://docs.cloud.google.com/gemini/platform/models/gemini/4-live-translate)
[^gem-price]: [Gemini 4 Live Translate (Google AI Studio)](https://aistudio.google.com/docs/models/gemini-4-live-translate)
[^gem-eval]: [Gemini 4 Live Translate Model evaluation (PDF)](https://storage.googleapis.com/deepmind-media/gemini/gemini-4-live-translate-model-evaluation.pdf)
[^gem-abuse]: [Abuse monitoring (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/abuse-monitoring)、[Data residency (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/data-residency)
[^gem-zdr]: [Gemini platform and zero data retention (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/zero-data-retention)
[^oai-cook]: [Build Live Translation Apps with gpt-realtime-translate (OpenAI Cookbook)](https://developers.openai.com/cookbook/examples/voice_solutions/realtime_translation_guide)
[^lk-obs]: [Agent insights (LiveKit)](https://docs.livekit.io/testing/observability/insights/)、[Checklist for regional deployments (LiveKit)](https://livekit.com/blog/checklist-for-regional-deployments)
[^lk-backup]: [Backup Egress Recordings (LiveKit)](https://kb.livekit.io/articles/6816370598-backup-egress-recordings)
[^lk-egress]: [Self-hosting Egress (LiveKit)](https://docs.livekit.io/transport/self-hosting/egress/)
[^az-vm]: 東日本のStandard_D4s_v5（Linux、従量課金）。[Azure Retail Prices API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices) で2026-12-27に確認
[^az-price]: [Azure Retail Prices API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices) で2026-12-27に確認した単価から計算
[^entra]: [Workforce and external tenant configurations](https://learn.microsoft.com/en-us/entra/external-id/tenant-configurations)、[Identity providers for external tenants](https://learn.microsoft.com/en-us/entra/external-id/customers/concept-authentication-methods-customers)
[^entra-price]: [External ID pricing](https://learn.microsoft.com/en-us/entra/external-id/external-identities-pricing)
[^lk-region]: [LiveKit Pricing](https://livekit.com/pricing)、[Regions and endpoints](https://docs.livekit.io/deploy/admin/regions/endpoints/)
[^gem-guide]: [Live translation with Gemini Live API (Google AI Studio)](https://aistudio.google.com/docs/live-api/live-translate)
[^gem-drop]: [間の後の最初の言葉が抜けるという報告（開発者フォーラム）](https://discuss.ai.google.dev/t/bug-gemini-4-live-translate-drops-or-misrecognizes-first-words-after-pauses-regression-from-3-5/215384)
[^gem-replay]: [同じ出だしの文で前の訳の音声が出るという報告（開発者フォーラム）](https://discuss.ai.google.dev/t/bug-gemini-4-live-translate-audio-replays-previous-turn-mumbles-on-repeated-sentence-prefixes-outputtranscription-is-right/212159)
[^gem-segment]: [発言を区切って送る非公式の実装例](https://github.com/noumenallabs/translated-call/pull/4)
[^gem-forum]: [Gemini 3.5 Live Translateの指示文と否定の逆転に関する報告（開発者フォーラム）](https://discuss.ai.google.dev/t/gemini-3-5-live-translate-preview-systeminstruction-is-accepted-and-silently-ignored-plus-polarity-reversals-on-long-sentences/179912)
[^gem-stt]: [Gemini Transcribe Live 1](https://aistudio.google.com/docs/models/gemini-transcribe-live-1)、[Live transcription guide](https://ai.google.dev/gemini-api/docs/live-api/live-transcribe)
[^gem-tts]: [Gemini 3.8 Flash TTS](https://aistudio.google.com/docs/models/gemini-3.8-flash-tts)
[^lk-audio]: [livekit_client 2.16.0](https://pub.dev/packages/livekit_client) 同梱の音声ガイド（`doc/audio.md`）
[^glyph]: 例: [非ラテン文字を表示できないことに関する、あるグラスの開発者からの要望](https://github.com/even-realities/everything-evenhub/issues/37)
[^lk-token]: [livekit-api 2.1.0](https://pypi.org/project/livekit-api/2.1.0/) の `VideoGrants.can_publish_sources`。役割別のトークンを作れることを確認
