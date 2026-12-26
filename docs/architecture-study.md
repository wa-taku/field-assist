# 遠隔作業支援 + リアルタイム双方向翻訳アプリ 構成検討書

調査日: 2026-12-26（第2版） / 状態: 提案（PoC前）

## 1. 結論

| 領域 | 採用 | 理由 |
|---|---|---|
| アプリ | Flutter（iOS / Android。将来はWebも同じコードから） | 公式SDKが3環境に対応 |
| 映像・音声の配信 | **LiveKit**（WebRTC） | 公式Flutter SDKと、Gemini対応の翻訳用部品が揃っている。AWS等との比較は4章 |
| 翻訳 | **Gemini 4 Live Translate**（Google Cloud経由で契約） | 東南アジアの言語に対応 |
| 業務バックエンドと**保存** | **Azure 東日本リージョン** | 録画・字幕・履歴はすべてここに置く |

### 決定事項

| 項目 | 決定 |
|---|---|
| 対象言語 | 日本語と、東南アジアの複数言語 |
| 音声の国外処理 | 可 |
| 音声の国外**保存** | **不可** → 6章。Googleとの契約条件の確認が必要 |
| 支援者の端末 | 初期はスマートフォンアプリ。将来はPCブラウザ |
| 作業者の端末 | 初期はスマートフォンのカメラ・マイク・スピーカー。将来はスマートグラス → 7章 |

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
  W["作業者アプリ<br/>Flutter iOS/Android<br/>（将来: スマートグラス）"]
  S["支援者アプリ<br/>Flutter iOS/Android<br/>（将来: PCブラウザ）"]
  subgraph LK["LiveKit（映像・音声の中継）"]
    R["ルーム"]
  end
  subgraph AZ["Azure 東日本"]
    API["API<br/>Container Apps"]
    AG1["翻訳エージェントA<br/>作業者 → 支援者の言語"]
    AG2["翻訳エージェントB<br/>支援者 → 作業者の言語"]
    DB[("PostgreSQL<br/>履歴・字幕")]
    BL[("Blob<br/>録画")]
  end
  M["Gemini 4<br/>Live Translate"]
  W -- "映像 + 音声" --> R
  S -- "音声" --> R
  R -- "映像 + 翻訳音声 + 字幕" --> S
  R -- "翻訳音声 + 字幕" --> W
  R <--> AG1
  R <--> AG2
  AG1 <--> M
  AG2 <--> M
  W -. "認証・入室トークン" .-> API
  S -. "認証・入室トークン" .-> API
  API --> DB
  R -- "録画" --> BL
```

### 処理の流れ

1. 作業者が配信を開始すると、APIがルームを作り、短命の入室トークンを発行する。
2. 支援者が通知から入室し、映像を見る。映像は翻訳を通さず直接届くので遅れない。
3. 翻訳エージェントが話者の音声を受け取り、モデルに流し、翻訳音声と字幕をルームに返す。
4. 各端末は「相手の映像」「自分の言語の翻訳音声」「字幕（原文と訳文）」を受信する。相手の原音は消音か小音量にする。

### 設計上の要点

- **翻訳は1方向につき1セッション。** 1セッションに設定できる出力言語は1つだけなので、双方向には2つ必要になる[^sdk]。
- **エージェントも方向ごとに分ける。** LiveKitの翻訳部品は、訳文の字幕をエージェント自身の音声トラックに紐づける。
  1つのエージェントに2方向を載せると、字幕の帰属が曖昧になりうる[^lk-src]。
- **翻訳はサーバー側で行う。** 端末から直接モデルに接続する方式も可能だが、APIキー管理、履歴の国内保存、端末の電池消費の点で不利。
- **支援者が複数いて言語が異なる場合**、必要なセッション数は「話者 × 出力言語」で増える。

## 4. 配信基盤の比較（AWSなど）

**結論: LiveKitを推奨します。次点はAmazon IVS Real-Timeです。** 差がつくのは料金ではなく、自作しなければならない範囲です。

| 観点 | **LiveKit** | Amazon IVS Real-Time | Amazon Chime SDK | Agora |
|---|---|---|---|---|
| Flutter SDK | **公式**（月 約44万DL） | 個人製のみ（最大でも月 約450DL） | 個人製のみ（月 約100DL） | **公式**（月 約9.5万DL） |
| 翻訳サーバーとの接続 | **Gemini用の部品が既にある**（ベータ版） | 2026-11にサーバー用SDKが公開（C / Go）。Gemini連携は自作[^ivs-linux] | 音声の取り出しは可能。**翻訳音声を会議に戻す公式手段は見つからず** | 今回は未調査 |
| 録画の国内保存 | Azure Blob（東日本）へ直接出力 | **S3（東京）へ直接出力**[^ivs-rec] | S3 | 未調査 |
| スマートグラスの映像入力 | 可能。ただしFlutterからは橋渡しの実装が必要 | 未調査 | 未調査 | **Flutterから直接可能** |
| PCブラウザ | 可 | 可 | 可 | 可 |
| 自社環境への移設 | **可**（オープンソース） | 不可 | 不可 | 不可 |
| 配信費（月100時間 ※） | $50〜120 | 約$20 | 約$41 | 約$42 |

※ 作業者 + 支援者 + 翻訳エージェント2つの想定。IVSは日本・東南アジアの単価（映像$0.092/時、音声のみ$0.0092/時）[^ivs-price]、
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
| 確認できた対応言語 | 日本語、英語、ベトナム語、タイ語、インドネシア語、フィリピン語、ミャンマー語、クメール語（ほか計70以上）[^gem-doc] |
| 料金（1方向・1分） | 最大 約$0.037（入力$0.0053 + 出力$0.0315）[^gem-price] |
| 話し始めから訳が出るまで | 平均1.83秒（Google自社評価）[^gem-eval] |
| 用語集・指示文 | 不可 |
| 処理場所 | globalのみ。東京リージョンの指定は不可[^gem-doc] |

比較したgpt-realtime-translateは出力が13言語のみで、東南アジアではベトナム語とインドネシア語にしか対応していません[^oai-cook]。

**品質は未知数です。** Googleの評価は12言語ペアの平均で、東南アジアの言語は「インドネシア語→英語」だけ、日本語は「英語→日本語」だけです[^gem-eval]。
**日本語とタイ語・ミャンマー語などの組み合わせは評価されていない**ため、PoCで最初に確かめます。

## 6. 「保存は国内のみ」を守る方法

処理は国外でも、音声・字幕が国外に**残らない**ようにします。初期設定のままでは残る箇所が3つあります。

| 残りうる場所 | 初期設定での動作 | 対処 |
|---|---|---|
| **Gemini: 不正利用監視ログ** | 入出力が最大30日保存されうる（モデルの区分により異なる）[^gem-abuse] | **契約で除外する（下記）** |
| Gemini: キャッシュ | 最大24時間。一部はディスクに保存[^gem-zdr] | プロジェクト設定でキャッシュを無効化 |
| Gemini: セッション再開機能 | オフ。有効にすると最大24時間保存[^gem-zdr] | 使わない。LiveKitの部品も使っていないことを確認済み[^lk-src] |
| **LiveKit Cloud: エージェント監視機能** | 録音・字幕・ログを**米国かEU**に30日保存[^lk-obs] | プロジェクト設定で無効化 |
| LiveKit Cloud: 録画の予備保存 | オフ。有効にすると失敗時に7日保存[^lk-backup] | 有効にしない |
| 録画・字幕・履歴 | − | Azure Blob / PostgreSQL（東日本）。複製先も西日本に限定 |
| アプリのログ | 字幕が混入しうる | 本文をログに出さない。ログ基盤も東日本に置く |

### 最優先の確認事項: Googleとの契約

Geminiの不正利用監視ログは、設定だけでは止められない可能性があります。Googleの文書では、Google Cloud Master Agreementを結んだ顧客は
既定で対象外とされる一方、「Frontier」に区分されるモデルは最大30日の記録が条件とされています[^gem-abuse]。
Gemini 4 Live Translateがどちらに当たるかは確認できませんでした。globalエンドポイントには保存場所の保証もありません。

**開発に入る前に、次の2点をGoogle Cloudの営業窓口から書面で確認してください。**

1. Gemini 4 Live Translateで、音声と字幕を一切保存しない契約（ゼロデータ保持）が可能か
2. 不可の場合、ログの保存場所と期間

なお、個人開発者向けのGemini API（AI Studio）ではなく、Google Cloud経由で契約します。無料枠は入力が製品改善に使われるため、テストでも実際の現場音声を流さないでください。

### LiveKitはCloudか自前構築か

| | LiveKit Cloud | Azure東日本に自前構築 |
|---|---|---|
| 国内保存 | 上記の設定で対応 | **経路も含めて自社管理** |
| 運用負荷 | ほぼなし | VM/AKS、UDP、証明書、監視が必要 |
| 使う時期 | PoC〜初期リリース | 顧客の監査で第三者の経由が認められない場合 |

アプリのコードはどちらでもほぼ同じなので、Cloudで始めて必要になったら移せます。

## 7. スマートグラスへの拡張

グラスは大きく2種類あり、必要な開発が異なります。

| | 独立型（産業用） | スマートフォン連携型（一般向け） |
|---|---|---|
| 例 | RealWear Navigator 520 など | Ray-Ban Meta など |
| 仕組み | グラス自体がAndroid端末。アプリを直接入れる | カメラ映像をスマートフォンのアプリが受け取り、配信する |
| 開発量 | 小〜中。Android版を流用し、画面を音声操作向けに作り直す | 中。グラスの映像をLiveKitへ渡すネイティブ実装が必要 |
| 現場適性 | 防塵・防滴、ヘルメット装着など | 軽く安価だが、産業用途向けではない |
| 注意点 | カメラとマイクが標準の方法で使えるかは機種ごとに要検証 | 下記 |

**Ray-Ban Metaの現状:** 日本では2026年5月に発売済み。開発キットは1.0が公開され、アプリの申請も受付中です[^meta]。
非公式ながらFlutter用プラグインもあり、最大720×1280・30fpsの映像と、グラスのマイク音声を取得できます[^dat]。
ただし、開発キットの全機能が日本で使えるかは確認できていません。また、iOSで推奨のWi-Fi接続を使うと、スマートフォンのWi-Fiがグラスに占有されるため、配信にはモバイル回線が必要です[^dat]。

### 初期版で先にやっておくこと

後から作り直さないために、次の3点だけは最初から入れます。

1. **映像と音声の入力元を差し替えられる構造にする。** 「スマートフォンのカメラ」を実装の1つとして扱い、配信処理から切り離す
2. **操作を最小限にする。** 開始・終了・翻訳の切替だけで使えるようにし、後で音声操作に置き換えられるようにする
3. **権限と入室の処理をサーバー側に置く。** 画面の小さいグラスでは、QRコードの読み取りだけで入室できるようにする

## 8. 主なリスクと対策

| リスク | 内容 | 対策 |
|---|---|---|
| **国外にログが残る** | 6章のとおり、契約次第で条件を満たせない | 開発前に書面で確認 |
| **東南アジア言語の品質** | 公開された評価がほとんどない | 言語ごとにPoCし、合格した言語から提供 |
| **専門用語の誤訳** | 用語集を渡せない | PoCで検証。不合格なら「音声認識 → 用語集付きLLM翻訳 → 音声合成」に切り替える（遅延は増える） |
| **翻訳音声の回り込み** | スマートフォンやグラスの**スピーカー**から出た翻訳音声をマイクが拾い、再び翻訳されてループする | エコー除去に加え、**翻訳音声の再生中はマイク入力を翻訳に送らない**。「押して話す」モードも用意。イヤホンが最も確実 |
| **現場騒音** | 認識精度が落ちる | ノイズ抑制。実際の騒音環境で試験 |
| **誤訳による事故** | 数値、単位、否定の誤訳が危険につながる | 原文と訳文を併記。重要指示は確認ボタンを必須にする |
| **数秒の遅延** | 訳は同時には届かない | 「止まれ」等の緊急指示は、翻訳を通さない定型ボタン（警告音 + 多言語表示）にする |
| **iOSの背景動作** | アプリを背景に回すと、原則カメラが止まる | 配信中は前面表示を維持し、中断を支援者に表示 |
| **部品がベータ版** | LiveKitの翻訳部品は仕様が変わりうる | バージョン固定。自社コードから直接触る範囲を薄く保つ |

## 9. 費用の目安

作業者1名 + 支援者1名、月100時間の通話を想定。

| 項目 | 計算 | 月額 |
|---|---|---|
| 翻訳（Gemini） | $0.0368 × 2方向 × 6,000分 | 最大 約$440 |
| LiveKit Cloud（Shipプラン） | 基本$50。エージェントもCloudに置く場合は +$70 | $50〜120 |
| Azureバックエンド | 構成次第のため未算出 | − |

**費用の大半は翻訳です。** 「翻訳オン/オフ」ボタンや、無音が続いたときの自動停止が最も効きます。

料金は検索結果と公式ページの抜粋に基づきます。契約前に各社の料金ページで再確認してください。

## 10. 進め方

| 段階 | 内容 | 次に進む条件 |
|---|---|---|
| **0. 契約確認** | Googleにデータ保存条件を確認（6章） | 国外に保存されないことを書面で確認できた |
| **1. 翻訳PoC** | 対象言語の模擬会話を録音し、Geminiに流して評価する。アプリは作らない | 言語ごとに、専門用語と数値の正確さが業務に耐える |
| **2. 通話PoC** | Flutter最小アプリ + LiveKit Cloud + 翻訳エージェント2つ | 実機のスピーカーとモバイル回線で、回り込みなく会話が成立する |
| **3. 初期リリース** | 認証、呼び出し通知、字幕履歴、録画（東日本に保存） | 限定した現場で試験運用できる |
| **4. PCブラウザ** | 支援者画面をFlutter Webで提供 | − |
| **5. スマートグラス** | 機種を1つに絞って対応 | − |

段階0と1は並行できます。どちらかが不合格なら翻訳モデルの選定からやり直しになるため、アプリ開発より先に行います。

## 11. 決めていただきたいこと

1. **「国外に保存しない」の範囲** — 翻訳事業者の一時的な監視ログ（最大30日）も含むか
2. **対象言語の具体的な一覧** — マレー語とラオス語は対応を個別に確認していない
3. **スマートグラスの種類** — 産業用か一般向けか
4. 同時通話数と月間利用時間
5. 録画と会話履歴の保存期間

## 12. 未確認の事項

この環境からは各社の公式ドキュメントを直接開けず、料金・リージョン・対応言語・データ保存の条件は検索結果の抜粋で確認しました。次の点は確認できていません。

- Gemini 4 Live Translateが不正利用監視ログの対象外にできるか（6章）
- Geminiの出力料金が無音中にもかかるか
- Azure上で動かすエージェントに、LiveKit Cloudのエージェント料金がかからないこと
- LiveKit Cloudで日本だけに経路を限定できるか（固定はScaleプラン以上で、公開されている区分は「日本 + シンガポール」）[^lk-region]
- Meta開発キットの日本での利用可否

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
[^lk-region]: [LiveKit Pricing](https://livekit.com/pricing)、[Regions and endpoints](https://docs.livekit.io/deploy/admin/regions/endpoints/)
[^meta]: [Meta Wearables FAQ](https://developers.meta.com/wearables/faq/)、[Ray-Ban Meta launch in Japan](https://about.fb.com/news/2026/05/ray-ban-meta-ai-glasses-launch-in-japan/)
[^dat]: [flutter_meta_wearables_dat 1.1.1](https://pub.dev/packages/flutter_meta_wearables_dat)（第三者製）
