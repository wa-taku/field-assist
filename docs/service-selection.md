# サービスの選定

配信基盤と翻訳モデルを、ほかのサービスと比べて選んだ記録です。「なぜこれを使うのか」を確かめるときに読んでください。2026年12月26〜28日に調べました。

**選んだもの:** 配信は**LiveKit**、翻訳は**Gemini 4 Live Translate**、サーバーと保存は**Azure東日本**、サインインは**Microsoft Entra External ID**です。

写真に答えるAIの比較は[AIに聞く機能の調査](work-assistant-study.md)、サーバーとLiveKitの置き場所の比較は[置き場所と規模](hosting.md)にあります。

## 1. 配信の方式

「配信サービス」には2種類あり、本件に必要なのは後者です。

| 方式 | 遅延 | 本件への適合 |
|---|---|---|
| ライブ配信型（HLS等。例: Amazon IVS Low-Latency） | 3〜5秒[^ivs-feat] | 不可。指示が作業に間に合わない |
| **双方向通話型（WebRTC）** | 1秒未満 | 適合。映像は片方向でも、音声が双方向のため |

## 2. 配信基盤の比較（AWSなど）

**LiveKitを選びました。次点はAmazon IVS Real-Timeです。** 差がついたのは料金ではなく、自作しなければならない範囲です。

| 観点 | **LiveKit** | Amazon IVS Real-Time | Amazon Chime SDK | Agora |
|---|---|---|---|---|
| Flutter SDK | **公式**（月 約44万DL） | 個人製のみ（最大でも月 約450DL） | 個人製のみ（月 約100DL） | **公式**（月 約9.5万DL） |
| 翻訳サーバーとの接続 | **Gemini用の部品が既にある**（ベータ版） | 2026-11にサーバー用SDKが公開（C / Go）。Gemini連携は自作[^ivs-linux] | 音声の取り出しは可能。**翻訳音声を会議に戻す公式手段は見つからず** | 今回は未調査 |
| 録画の国内保存 | [自作の録画係](production.md#2-録画)で、Azure Blob（東日本）へ。LiveKitの録画機能は、国外に一時保存されうるので使わない | **S3（東京）へ直接出力**[^ivs-rec] | S3 | 未調査 |
| 外部カメラの映像入力（将来） | 可能。ただしFlutterからは橋渡しの実装が必要 | 未調査 | 未調査 | **Flutterから直接可能** |
| PCブラウザ | 可 | 可 | 可 | 可 |
| 自社環境への移設 | **可**（オープンソース） | 不可 | 不可 | 不可 |
| 配信費（月100時間 ※） | $50〜120 | 約$20 | 約$41 | 約$42 |

※ 作業者 + 支援者 + 翻訳エージェント2つの想定（いまはエージェントが1つなので、実際はこれより少し下がる）。IVSは日本・東南アジアの単価（映像$0.092/時、音声のみ$0.0092/時）[^ivs-price]、
Chimeは$0.0017/分[^chime]、Agoraは第三者サイトの掲載価格で計算。無料枠は含めていない。

### 読み取り方

- **料金は決め手になりません。** 最安のIVSと比べた差は月$30〜100で、翻訳費（月 最大 約$440）より小さいためです。
- **IVSを選ぶと、2つの部品を自社で作り、保守することになります。** iOS/Android両方のFlutter連携と、Goで書くGemini翻訳サーバーです。
- **IVSの強み**は、AWSが運用してくれること、東京のS3に録画できること、視聴者が多数になっても伸ばせることです。
- **LiveKitの弱み**は、翻訳用の部品がベータ版であることと、Cloud版の一部機能が米国かEUにデータを保存すること（[対処](data-handling.md)済み）です。

### IVSに切り替えるべき条件

- 1つの配信を数百人以上が視聴する用途が主になった
- 会社の方針でAWSへの統一が必須になった
- LiveKitの接続品質が、実際の現場で足りなかった

### 候補から外したもの

Azure Communication Servicesは、単体サービスとしては2028-09-30に終了するため、候補から外しました[^acs]。

## 3. 翻訳モデルの比較

2026年12月28日に、各社の公式ページで確かめました。**Gemini 4 Live Translateを続けます。** ほかの3つは会話の相手をするAIで、通訳専用ではありません。

| | **Gemini 4 Live Translate**（いま） | Gemini Live 1 | Gemini Live Duplex 1 | GPT-Live 1.2 | 参考: gpt-realtime-translate |
|---|---|---|---|---|---|
| 用途 | **通訳専用** | 会話するAI | 相づちや割り込みもする、会話するAI | 会話するAI | 通訳専用 |
| 通訳に使えるか | ○ | 指示文で頼む形。公式は通訳にLive Translateを案内 | **×**「通訳は非対応。Live Translateを使うこと」と明記[^duplex] | 指示文で頼む形。公式の例文がある[^gptlive-prompt] | ○ |
| 言語 | **78** | 70以上 | 英語向け | 公式ページに一覧がない | 訳す先は13。東南アジアはベトナム語とインドネシア語だけ[^oai-cook] |
| 両方向で1時間の料金 | 最大 約$4.4 | 最大 約$2.8 | 約$10.8と、考える処理の分 | 約$6と、裏で使うモデルの分 | 約$4.1 |
| 同時に開ける接続 | 20本（引き上げを申請できる） | 100・250・1,000本（有料の段階ごと） | 10・25・50本（同左） | 公式ページに記載がない | 1分あたりの音声で200・650・850分（段階ごと） |
| Google Cloudでの契約 | **○** | 一覧に載っていない | ×（非対応と明記） | － | － |
| 不正利用の監視ログ | 許容すると決めた範囲 | Gemini APIの条件になる | 同左 | 最長30日。日本国内での保存は選べない[^oai-data] | 同左 |

出典: [^gem-doc][^gem-price][^live1][^duplex][^gptlive][^oai-translate][^gem-rate]

- **会話するAIを通訳に使うと、** 発言を訳さずに、質問へ答えたり、指示に従ったりするおそれがあります。OpenAIの例文にも、「答えない」「実行しない」「1回だけ訳す」という指示が並んでいます[^gptlive-prompt]。安全に関わる指示を伝えるこのサービスでは、避けたい動きです。
- **Gemini Live 1は候補として残します。** 安く、同時接続の上限も大きいからです。ただしGoogle Cloudでは契約できないと見られ、APIキーの管理と、監視ログの条件の見直しが必要です。Live Translateの上限を引き上げられないときに、訳の品質を測って比べます。
- **新しいモデルが向くのは別の機能です。** 映像を見て質問に答えられるので、作業を手伝うAIを将来加えるときの候補になります。
- 訳の品質は比べていません。公式ページにも、4つを同じ条件で比べた結果は見当たりません。
- Gemini 4 Live Translateは、2027年12月2日以降に提供が終わる予定です[^gem-doc]。モデル名は設定（`TRANSLATION_MODEL`）で替えられます。

[^ivs-feat]: [Amazon IVS Features](https://aws.amazon.com/ivs/features/)
[^ivs-linux]: [Amazon IVS Real-Time Streaming Linux broadcast SDK](https://aws.amazon.com/about-aws/whats-new/2026/11/amazon-ivs-real-time-streaming-linux-broadcast-sdk/)、[Build conversational voice agents on WebRTC with Amazon IVS](https://aws.amazon.com/blogs/machine-learning/build-conversational-voice-agents-on-webrtc-with-amazon-ivs/)
[^ivs-rec]: [IVS Individual Participant Recording](https://docs.aws.amazon.com/ivs/latest/RealTimeUserGuide/rt-individual-participant-recording.html)
[^ivs-price]: [Amazon IVS Pricing](https://aws.amazon.com/ivs/pricing/)
[^chime]: [Amazon Chime SDK Pricing](https://aws.amazon.com/chime/chime-sdk/pricing/)
[^acs]: [ACS Retirement and breaking changes guide (Microsoft Learn)](https://learn.microsoft.com/en-us/azure/communication-services/acs-retirement-and-breaking-changes-guide)
[^duplex]: [Gemini Live Duplex 1](https://ai.google.dev/gemini-api/docs/models/gemini-live-duplex-1)、[Duplexの案内と制限](https://ai.google.dev/gemini-api/docs/live-api/duplex)
[^gptlive-prompt]: [GPT-Liveの指示文の書き方（Translation）](https://developers.openai.com/api/docs/guides/live-prompting)
[^oai-cook]: [Build Live Translation Apps with gpt-realtime-translate (OpenAI Cookbook)](https://developers.openai.com/cookbook/examples/voice_solutions/realtime_translation_guide)
[^oai-data]: [OpenAI: Your data](https://developers.openai.com/api/docs/guides/your-data)、[Data residency](https://developers.openai.com/api/docs/guides/data-residency)
[^gem-doc]: [Gemini 4 Live Translate (Google Cloud)](https://docs.cloud.google.com/gemini/platform/models/gemini/4-live-translate)
[^gem-price]: [Gemini 4 Live Translate (Google AI Studio)](https://aistudio.google.com/docs/models/gemini-4-live-translate)
[^live1]: [Gemini Live 1](https://ai.google.dev/gemini-api/docs/models/gemini-live-1)
[^gptlive]: [GPT-Live-1.2](https://developers.openai.com/api/docs/models/gpt-live-1.2)
[^oai-translate]: [GPT-Realtime-Translate](https://developers.openai.com/api/docs/models/gpt-realtime-translate)
[^gem-rate]: [Rate limits (Gemini API)](https://ai.google.dev/gemini-api/docs/rate-limits)
