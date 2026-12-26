# 遠隔作業支援 + リアルタイム双方向翻訳アプリ 構成検討書

調査日: 2026-12-26 / 状態: 提案（PoC前）

## 1. 結論

| 領域 | 推奨 | 理由 |
|---|---|---|
| アプリ | Flutter（iOS / Android、支援者用にWebも可） | 公式SDKが1つのコードで3環境に対応 |
| 映像・音声の配信 | **LiveKit**（WebRTC。最初はCloud、要件次第でAzure上に自前構築） | 公式Flutter SDKと、翻訳専用のサーバー部品が揃っている |
| 翻訳 | **Gemini 4 Live Translate** を第一候補、**gpt-realtime-translate（Azure）** を対抗としてPoCで比較 | 同じインターフェースで差し替え可能。対応言語と公表値はGeminiが優位 |
| 業務バックエンド | **Azure**（Container Apps、Entra、PostgreSQL、Blob、Key Vault） | ご希望どおりAzureを基盤にできる |

**Azure Communication Services（ACS）は採用しないでください。** Azureで映像通話を作る標準の選択肢でしたが、
単体サービスとしては2028-09-30に終了します。以降の通話機能はTeams連携のシナリオに限られます[^acs]。

## 2. 前提の整理

「配信サービス」には2種類あり、本件に必要なのは後者です。

| 方式 | 遅延 | 本件への適合 |
|---|---|---|
| ライブ配信型（HLS等。例: Amazon IVS Low-Latency） | 3〜5秒[^ivs-feat] | 不可。指示が作業に間に合わない |
| **双方向通話型（WebRTC）** | 1秒未満 | 適合。映像は片方向でも、音声が双方向のため |

## 3. 全体構成

```mermaid
flowchart LR
  W["作業者アプリ<br/>Flutter iOS/Android"]
  S["支援者アプリ<br/>Flutter / Web"]
  subgraph LK["LiveKit（映像・音声の中継）"]
    R["ルーム"]
  end
  subgraph AZ["Azure"]
    API["API<br/>Container Apps"]
    AG1["翻訳エージェントA<br/>作業者 → 支援者の言語"]
    AG2["翻訳エージェントB<br/>支援者 → 作業者の言語"]
    DB[("PostgreSQL<br/>履歴・字幕")]
    BL[("Blob<br/>録画")]
  end
  M["翻訳モデル<br/>Gemini / GPT"]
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

- **翻訳は1方向につき1セッション。** どちらのモデルも1セッションに設定できる出力言語は1つだけなので、双方向には2つ必要になる[^sdk]。
- **エージェントも方向ごとに分ける。** LiveKitの翻訳部品は、訳文の字幕をエージェント自身の音声トラックに紐づける。
  1つのエージェントに2方向を載せると、字幕の帰属が曖昧になりうる[^lk-src]。
- **翻訳はサーバー側で行う。** 端末から直接モデルに接続する方式も可能だが、APIキー管理、履歴保存、モデル切替、端末の電池消費の点で不利。
- **支援者が複数いて言語が異なる場合**、必要なセッション数は「話者 × 出力言語」で増える。

## 4. 配信基盤の比較

| 候補 | Flutter SDK | 翻訳との接続 | 判断 |
|---|---|---|---|
| **LiveKit** | 公式。直近30日で約44万DL、2026-12-22更新[^pub] | 翻訳用の部品がOpenAIとGeminiに対応済み（ベータ版）[^lk-src] | **推奨** |
| Azure Communication Services | 非公式のみ | サーバー経由で可能 | **不可**（単体利用は2028年に終了） |
| Amazon IVS Real-Time | 公式はWeb/iOS/Androidのみ。Flutterは個人製 | 自作が必要 | 次点以下。東京のAPIエンドポイントはある |
| Agora | 公式あり[^pub] | 今回は未調査 | LiveKitがPoCで不合格の場合の代替 |

LiveKitはオープンソースなので、Cloudで始めて後からAzure上に移せます。ベンダー都合の終了リスクを避けられる点が、ACSの件を踏まえると大きな利点です。
ただしLiveKitサーバーはUDPの受信が必要なため、自前構築ではApp ServiceやContainer AppsではなくVMかAKSを使います。

## 5. 翻訳モデルの比較

| 項目 | Gemini 4 Live Translate | gpt-realtime-translate |
|---|---|---|
| 状態 | GA（2026-12-02公開）[^gem-doc] | OpenAIとAzure Foundryで提供 |
| 出力できる言語 | 70以上。日・英・中・越・尼のほか、**タイ、ミャンマー、ネパール、フィリピン、クメール**を含む[^gem-doc] | **13のみ**。日・英・中・韓・越・尼・西・葡・仏・独・伊・露・印（ヒンディー）[^oai-cook] |
| 料金（1方向・1分） | 最大 約$0.037（入力$0.0053 + 出力$0.0315）[^gem-price] | $0.034。原文字幕を付けると +$0.017[^oai-price] |
| 翻訳品質 ※ | **0.64** | 0.53 |
| 話し始めから訳が出るまで ※ | **1.83秒** | 2.72秒 |
| 発話中の遅れ ※ | 4.81秒 | **4.43秒** |
| 用語集・指示文 | 不可 | 不可 |
| 処理場所 | Vertex AIではglobalのみ[^lk-src] | Azureは Global Standard。**東日本リージョンでは提供なし**[^az-region] |

※ Googleの自社評価[^gem-eval]。12言語ペアの平均で、日本語は「英→日」のみ。**日本語からの翻訳は評価に含まれていない**ため、自社の会話でのPoCが必須です。

**選び方:** 相手の言語が13言語に収まり、契約をAzureに一本化したいならGPT。タイ語やミャンマー語などが必要ならGeminiしか選べません。

## 6. 主なリスクと対策

| リスク | 内容 | 対策 |
|---|---|---|
| **専門用語の誤訳** | 両モデルとも用語集を渡せない。部品名や社内用語に弱い可能性がある | PoCで最初に検証。不合格なら「音声認識 → 用語集付きLLM翻訳 → 音声合成」に切り替える（遅延は増える） |
| **翻訳音声の回り込み** | スピーカーの翻訳音声をマイクが拾い、再び翻訳されてループする | ヘッドセットを標準とする。予備として「押して話す」モードを用意 |
| **現場騒音** | 認識精度が落ちる | 接話マイク、ノイズ抑制。実際の騒音環境で試験 |
| **誤訳による事故** | 数値、単位、否定の誤訳が危険につながる | 原文と訳文を併記。重要指示は復唱・確認ボタンを必須にする。静止画への書き込み指示も有効 |
| **数秒の遅延** | 訳は同時には届かない | 「止まれ」等の緊急指示は、翻訳を通さない定型ボタン（警告音 + 多言語表示）にする |
| **データの国外処理** | 両モデルとも処理場所を日本に限定できない | 顧客の機密要件を先に確認。国内限定なら下記の代替案 |
| **iOSの背景動作** | アプリを背景に回すと、原則カメラが止まる | 配信中は前面表示を維持し、中断を支援者に表示 |
| **長時間の接続** | モデル側に接続時間の上限がある | LiveKitの部品は自動で再接続する（OpenAI側は20分ごと）。切替時の欠落をPoCで確認 |
| **部品がベータ版** | LiveKitの翻訳部品は `beta` 配下にあり、仕様が変わりうる | バージョン固定。自社コードから直接触る範囲を薄く保つ |

**国内処理が必須の場合の代替案:** LiveKitをAzure東日本に自前構築し、翻訳は東日本で使えるAzure Speechの音声翻訳にします[^az-speech]。
自然さと速さは専用モデルより劣る見込みです。

## 7. 費用の目安

作業者1名 + 支援者1名、月100時間の通話を想定。

| 項目 | 計算 | 月額 |
|---|---|---|
| 翻訳（Gemini） | $0.0368 × 2方向 × 6,000分 | 最大 約$440 |
| 翻訳（GPT、原文字幕あり） | $0.051 × 2方向 × 6,000分 | 約$610 |
| LiveKit Cloud（Shipプラン） | 基本$50 + エージェント超過 7,000分 × $0.01 | 約$120 |
| Azureバックエンド | 構成次第のため未算出 | − |

**費用の約8割は翻訳です。** Azureの仕様では無音中も音声を送り続ける必要があるため、GPTは会話がなくても接続中は課金される前提で見積もっています。
「翻訳オン/オフ」ボタンや、無音が続いたときの自動停止が最も効きます。エージェントをAzure側で動かせば、LiveKitの超過分は計算資源の費用に置き換わります。

料金は検索結果と公式ページの抜粋に基づきます。契約前に各社の料金ページで再確認してください。

## 8. 進め方

| 段階 | 作るもの | 次に進む条件 |
|---|---|---|
| **1. 翻訳PoC** | 録音した実際の現場会話を両モデルに流し、比較する。アプリは作らない | 専門用語と数値の正確さが業務に耐える |
| **2. 通話PoC** | Flutter最小アプリ + LiveKit Cloud + 翻訳エージェント2つ | 実機とモバイル回線で、回り込みがなく会話が成立する |
| **3. MVP** | 認証、呼び出し通知、字幕履歴、録画、静止画への書き込み | 限定した現場で試験運用できる |
| **4. 配信** | ストア審査、監視、費用上限の管理 | − |

段階1を先に行うのは、最大の不確実性が配信ではなく**専門用語の翻訳精度**にあり、アプリを作らずに検証できるためです。

## 9. 決めていただきたいこと

1. **対象言語** — 13言語に収まるかどうかで、モデルの選択肢が決まる
2. **データを国外で処理してよいか** — 不可なら構成が大きく変わる
3. **支援者の端末** — スマートフォンのみか、PCブラウザも必要か
4. 同時通話数と月間利用時間 — LiveKitのプランと費用に影響
5. 録画と会話履歴の保存要否・保存期間

## 10. 未確認の事項

この環境からは各社の公式ドキュメントを直接開けず、検索結果の抜粋で確認した項目があります（ACSの終了、料金、リージョン、対応言語）。
次の点は確認できていません。

- LiveKitの翻訳部品からAzure Foundryへ接続できるか（URL形式は対応しているが、認証は未検証）
- Geminiの出力料金が無音中にもかかるか、字幕に追加料金があるか
- LiveKit Cloudで日本だけに経路を限定できるか（リージョン固定はScaleプラン以上で、公開されている区分は「日本 + シンガポール」）[^lk-region]
- Amazon IVSの東京の単価

## 出典

[^acs]: [ACS Retirement and breaking changes guide (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/communication-services/acs-retirement-and-breaking-changes-guide)
[^ivs-feat]: [Amazon IVS Features](https://aws.amazon.com/ivs/features/)
[^sdk]: 公式SDKの型定義で確認: [openai 3.76.1](https://pypi.org/project/openai/3.76.1/) の `RealtimeTranslationSession`、[google-genai 3.12.0](https://pypi.org/project/google-genai/3.12.0/) の `TranslationConfig`
[^lk-src]: ソースコードで確認: [livekit-agents 1.9.7](https://pypi.org/project/livekit-agents/1.9.7/) の `beta/translation`、[livekit-plugins-openai](https://pypi.org/project/livekit-plugins-openai/1.9.7/)、[livekit-plugins-google](https://pypi.org/project/livekit-plugins-google/1.9.7/)
[^pub]: pub.dev: [livekit_client](https://pub.dev/packages/livekit_client)、[acs_flutter_sdk](https://pub.dev/packages/acs_flutter_sdk)、[ivs_broadcaster](https://pub.dev/packages/ivs_broadcaster)、[agora_rtc_engine](https://pub.dev/packages/agora_rtc_engine)
[^gem-doc]: [Gemini 4 Live Translate (Google Cloud)](https://docs.cloud.google.com/gemini/platform/models/gemini/4-live-translate)
[^gem-price]: [Gemini 4 Live Translate (Google AI Studio)](https://aistudio.google.com/docs/models/gemini-4-live-translate)
[^gem-eval]: [Gemini 4 Live Translate Model evaluation (PDF)](https://storage.googleapis.com/deepmind-media/gemini/gemini-4-live-translate-model-evaluation.pdf)
[^oai-cook]: [Build Live Translation Apps with gpt-realtime-translate (OpenAI Cookbook)](https://developers.openai.com/cookbook/examples/voice_solutions/realtime_translation_guide)
[^oai-price]: [gpt-realtime-translate](https://developers.openai.com/api/docs/models/gpt-realtime-translate)、[gpt-realtime-whisper](https://developers.openai.com/api/docs/models/gpt-realtime-whisper)
[^az-region]: [Region availability for Foundry Models](https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability)、[GPT Realtime Translate overview](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/gpt-realtime-translate)
[^az-speech]: [Supported regions for Azure Speech](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/regions)
[^lk-region]: [LiveKit Pricing](https://livekit.com/pricing)、[Regions and endpoints](https://docs.livekit.io/deploy/admin/regions/endpoints/)
