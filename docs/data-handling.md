# データの扱い

声、映像、字幕、写真が、どこで処理され、どこに残るかをまとめます。顧客への説明と、契約の前の確認に使ってください。

## 方針

- **保存は国内だけ。** 処理は国外でもかまいませんが、音声、映像、字幕、写真が国外に残らないようにします。
- **例外は1つだけです。** Googleが不正利用を調べるための、一時的な監視ログは許容します。
- 録画と字幕は、**既定ではどちらも残しません。**
- 「1人で聞く」の声と写真は、端末にもサーバーにも残しません。

## 残りうる場所と対処

| 残りうる場所 | 初期設定での動作 | 対処 |
|---|---|---|
| Gemini: 不正利用監視ログ | 入出力が一時的に保存されうる。期間は30日とも90日とも記載があり、モデルの区分による[^gem-abuse] | **許容**。期間は契約時に確認し、顧客への説明に含める |
| Gemini: キャッシュ | 最大24時間。一部はディスクに保存[^gem-zdr] | プロジェクト設定で無効化 |
| Gemini: セッション再開機能 | オフ。有効にすると最大24時間保存[^gem-zdr] | 使わない。LiveKitの部品も使っていないことを確認済み[^lk-src] |
| **LiveKit Cloud: エージェント監視機能** | 録音・字幕・ログを**米国かEU**に30日保存[^lk-obs] | プロジェクト設定で無効化。エージェントのコードでも常に止める |
| LiveKit Cloud: 録画中の一時ファイルと予備保存 | 一時ファイルは、録画が終わるまで録画サーバーに置かれる。場所は日本とは限らない。予備保存は、有効だと失敗時に7日残る[^lk-backup] | **LiveKitの録画機能を使わない。** [自作の録画係](production.md#2-録画)が録り、東日本に直接送る |
| 作業支援AI: 支援者や作業者が送った画像と質問 | Azureでは、不正利用の疑いで抜き出された分だけが、資源を置いた地域に保存される。キャッシュは止めてある。自社のサーバーには残さない | 初期設定では使えない。画像は国外に保存しない方針なので、[Azureの東日本に置くAI](work-assistant.md#azureのaiを使う)を第一候補にする |
| 録画係: 録画中のファイル | メモリの中だけに置き、5秒ごとに保存先へ送る。ディスクには書かない | Azure東日本で動かす |
| Gemini: 要約と作業報告 | 通話の後に、保存した字幕を1回送る。処理は国外（`global`）。監視ログとキャッシュは、翻訳と同じ | 会話を保存するInteractions APIは使わない。作ったものは東日本のPostgreSQLにだけ置く → [要約と作業報告](call-reports.md) |
| 録画・字幕・履歴・用語集 | − | Azure Blob / PostgreSQL（東日本）。複製先も西日本に限定 |
| 自社のVMで動かすLiveKit: 証明書 | 発行元のGoDaddy（国外）に、ホスト名が伝わる。公開の記録（証明書の透明性ログ）にも載る。映像、音声、会話は渡らない | 顧客の名前など、知られて困る言葉をホスト名に入れない（[手順](setup-livekit-vm.md#2-用意するもの)） |
| アプリのログ | 字幕が混入しうる | 本文をログに出さない。ログ基盤も東日本に置く |

契約は、個人開発者向けのGemini API（AI Studio）ではなくGoogle Cloud経由にします。無料枠は入力が製品改善に使われるため、テストでも実際の現場音声を流さないでください。

## 録画と字幕の履歴

残すかどうかと保存期間を、録画と字幕で別々に、配信ごとに決めます。**既定はどちらも残しません。**

| | 録画 | 字幕 |
|---|---|---|
| 内容 | 配信者の映像。音声は左が原音、右が翻訳 | 原文、訳文、用語 |
| 保存先 | Azure Blob Storage | PostgreSQL |
| 始まり | 支援者が入ったとき | 翻訳が動いている間 |
| 期限が来たら | 自動で削除 | 自動で削除 |

- 期限を過ぎたものは、削除の処理が動く前でも画面には出しません。
- 字幕から作る[要約と作業報告](call-reports.md)は、字幕と同じ期間だけ残し、字幕と一緒に消します。
- 録画する配信は、入る前の一覧と通話中の画面で、支援者にも分かるようにしました。
- 見られるのは通話の参加者だけ、期間の変更と削除は配信者だけです。
- 翻訳をオフにしている間と、同じ言語どうしの会話は、字幕が作られないため残りません。
- **録画は、通話に見えない参加者として入る「録画係」が作ります。** LiveKit Cloudでも自前構築でも使え、途中のファイルも東日本にだけ残ります → [方式の比較と測定の結果](production.md#2-録画)
- 録画が縦長か横長かは、最初に届いた映像で決まります。途中で端末の向きを変えると、変えた後の映像は、枠の中に小さく入ります。
- 録画係の準備ができる前の分は残りません。その前に終わったごく短い通話は、録画が残らないことがあります。
- 参加の記録（誰が、いつ）は、録画と字幕を残さない場合もデータベースに残ります。
- データベースのバックアップにも、削除した字幕が保持期間の間だけ残ります。

## AIに送るもの

| 機能 | 送るもの | くわしく |
|---|---|---|
| 翻訳 | 話した声、場面の説明、用語、「今日の作業」に書いた内容 | [翻訳のしくみ](translation.md) |
| 要約と作業報告 | 保存した字幕、用語、場面の説明。名前、ID、時刻、音声、映像は送らない | [要約と作業報告](call-reports.md#データの扱い) |
| AIに聞く | 写真か映像の1枚、質問、質問の声 | [AIに聞く](work-assistant.md#共通の決まり)、[処理する場所の比較](work-assistant-study.md#1-画像をどこで処理するか) |

[^gem-abuse]: [Abuse monitoring (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/models/abuse-monitoring)、[Data residency (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/data-residency)
[^gem-zdr]: [Gemini platform and zero data retention (Google Cloud)](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/zero-data-retention)
[^lk-src]: ソースコードで確認: [livekit-agents 1.9.7](https://pypi.org/project/livekit-agents/1.9.7/) の `beta/translation`、[livekit-plugins-google 1.9.7](https://pypi.org/project/livekit-plugins-google/1.9.7/)。Flutter SDKの利用状況は pub.dev（[livekit_client](https://pub.dev/packages/livekit_client)、[agora_rtc_engine](https://pub.dev/packages/agora_rtc_engine)、[ivs_broadcaster](https://pub.dev/packages/ivs_broadcaster)、[aws_ivs_realtime](https://pub.dev/packages/aws_ivs_realtime)、[flutter_amazon_chime](https://pub.dev/packages/flutter_amazon_chime)）
[^lk-obs]: [Agent insights (LiveKit)](https://docs.livekit.io/testing/observability/insights/)、[Checklist for regional deployments (LiveKit)](https://livekit.com/blog/checklist-for-regional-deployments)
[^lk-backup]: [Backup Egress Recordings (LiveKit)](https://kb.livekit.io/articles/6816370598-backup-egress-recordings)
