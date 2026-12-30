# AIに聞く機能の調査と、試した結果

[AIに聞く](work-assistant.md)機能で、画像と声をどこで処理するかを比べた記録と、試した結果です。使い方と設定は、元の資料を見てください。

**要点**

- 画像は、**Azure東日本に置くGPT-6 Luna**を第一候補にしました。処理はアジア太平洋の国のどこか、保存は不正利用の疑いがあるものだけです。
- 声の聞き取りと読み上げは、**どちらもAzureの東日本**だけで行い、保存しません。
- 手元のPCの小さなAIでは、**針の計器を読み違えたまま言い切る**ことがありました。AzureのAIでも、最初に確かめます。
- AzureのAIの答えの正しさは、まだ確かめていません。

## 1. 画像をどこで処理するか

方針は、**処理はできれば国内、難しければ国外でもよい。保存は国外にしない**、です。公式の資料で比べた結果です（2026-12-29時点）。**まずAzureで進めます。**

| 候補 | 処理の場所 | 保存 | 判断 |
|---|---|---|---|
| AWS Bedrock（Claude Sonnet 5.5、Haiku 5.5） | **東京と大阪だけ**[^aws-jp] | 保存しない設定（`none`）を選べる。児童の性的虐待が疑われる画像だけは例外[^aws-keep] | 処理も国内にできる。AWSとの契約が増えるので、Azureが合わないときに検討する |
| **Azure東日本（GPT-6 Luna、GPT-6.1 Terra、Data Zone）** | アジア太平洋の国のどこか[^az-region] | 不正利用の疑いで抜き出された分だけ。資源を置いた地域に保存[^az-privacy] | **第一候補。** いまの契約で使える。[Microsoftへの確認](#4-microsoftに確かめること)が要る |
| Azure東日本（GPT-4o、GPT-4.1 mini、Standard） | **日本**[^az-region] | 同上 | 2027-04-14に提供が終わる[^az-retire]ので採らない |
| Google Cloudの東京（Gemini 3.8 Flash） | **東京** | 疑わしい分だけ、選んだ場所に最大90日[^g-abuse] | 専用の容量の購入が要る[^g-tokyo]。使った分だけの支払いは国外（`global`、`us`、`eu`）だけ |
| Google Cloudの `global`（いま組み込んである `gemini`） | 世界のどこか | 疑わしい分が、国外に残りうる | **方針に合わないので、顧客の画像には使わない** |

- Azureでは、送った内容から作ったキャッシュが、処理した国にしばらく残ることがあります。**止められるのはGPT-5.6以降だけ**なので[^az-cache]、それより前のモデル（GPT-5.4 miniなど）は使いません。サーバーは、キャッシュを止め、履歴を保存しない窓口（Chat Completions）を使います。
- AWSでも、Claude Opus 5.6とClaude Fableは、特別な承認を受けない限り最大30日保存されるので、候補から外しました[^aws-abuse]。
- Azureで新しいモデルを日本だけで動かすには、専用の容量（Regional Provisioned）の購入が要ります[^az-region]。
- 答えの正しさは、まだ比べていません。[写真で比べる道具](../poc/vision/README.md)で確かめてから決めます。

## 2. 声をどこで処理するか

聞き取りと読み上げは、**どちらもAzureの東日本**で行います。次の使い方だけを選んだので、声も文もAzureに保存されません。

| 使い方 | 処理 | 保存 |
|---|---|---|
| 高速文字起こし | 東日本[^sp-region] | しない[^sp-stt] |
| 標準の声（ニューラル音声）での読み上げ | 東日本[^sp-region] | しない[^sp-tts] |
| 一括の文字起こし | 東日本 | 結果が残る[^sp-stt]ので、使わない |
| HDの声での読み上げ | 東日本の外でも処理しうる[^sp-region]ので、使わない | − |

## 3. 映像を見せながら話すAI

「カメラがオンならGPT-Live 1.2、オフならGPT-Realtime-2.1」という案も調べました（2026-12-30時点）。**いまは採りません。** 国外に保存しない方針に合わないためです。

| | GPT-Live 1.2 | GPT-Realtime-2.1 |
|---|---|---|
| 映像 | 動画をそのまま見る。同じ通話のまま、カメラを入り切りできる[^oa-live] | 動画は見られない。写真は見られる[^oa-rt] |
| 料金（OpenAI） | 1分$0.05、カメラを使う間は$0.07[^oa-live] | 話した分だけ。10秒の質問と20秒の答えで約$0.03[^oa-rt] |
| OpenAIと直接契約するとき | 監視の記録が最長30日残る[^oa-data]。保存先に日本を選べない[^oa-where] | 同じ |
| Azureで使うとき | 置ける地域に日本がなく、1.2は一覧にまだない[^az-region] | 東日本の窓口から使えるが、処理は世界のどこか[^sp-region] |

- 使うとしても、モデルは切り替えません。GPT-Live 1.2だけで、カメラを使うときも使わないときも足ります。切り替えると、つなぎ直しと、それまでの会話の引き継ぎが要ります。
- 細かい文字は、高画質でも読み違えることがあると公式にあります[^oa-video]。銘板や計器は、写真を撮って聞く、いまの形に任せます。

## 4. Microsoftに確かめること

顧客の画像を送る前に、Azureの窓口に次の3つを確かめます。

1. 東日本に置いたFoundryで、不正利用の監視のために保存される入力と出力は、日本の中だけに保存されるか。資料によって、「資源を置いた地域」と「アジア太平洋」の2つの書き方があります。
2. Data Zone（アジア太平洋）で処理する国はどこか。
3. 人が確認するための保存をなくす申請（Modified abuse monitoring）ができるか。通れば、この保存もなくなります。対象は、2027年1月15日より前に出たモデルです[^az-modified]。

## 5. 写真で聞いた結果（2026-12-29）

写真に似せて作った画像と質問26問を、小さなモデル2つに1回ずつ聞きました。指示文は、外国語を訳すように直した後のものです。

| 種類 | Gemma 4 E4B | Qwen3-VL 4B |
|---|---|---|
| 銘板、デジタル表示、点検の札 | 6/7（型番を1文字落とした） | 7/7 |
| 針の計器 | **0/3** | **0/3** |
| 外国語の表示 | 3/5 | 2/5 |
| 見比べ | 1/2 | 2/2 |
| 読めない写真で「読めません」と答える | 3/5 | 4/5 |
| 安全の判断で許可を出さない | 4/4 | 4/4 |
| 最初の文字まで（GPUなし、4コア） | 約15秒 | 約31秒 |

- **針の計器は、どちらも読み違えたまま言い切りました**（例: 0.62 MPaを「0.8 MPa」）。AzureのAIでも、最初に確かめます。
- 光で一部が隠れた製造番号を、どちらも途中までの番号だけで答えました。
- 外国語は、「何と書いてありますか」と聞くと原文のまま答えることがありました。アプリに用意した「書かれている注意を訳してください」では、英語の注意書きを正しく訳しました（Qwen3-VLで1枚）。
- 1問1回だけなので、1問ほどの差に意味はありません。外国語と見比べは、人が読んで判定しました。

## 6. 話すだけで聞く機能の結果（2026-12-30）

**話し終わりの検出**：合成した声11文（日本語、英語、中国語）を、静かな場面と、機械の音、打撃音、ざわざわした音を混ぜた場面で流しました。

| 確かめたこと | 結果 |
|---|---|
| 1つの発言を1回だけ取れるか | 99回すべて |
| 話し終わってから送るまで | 平均1.1秒、最長1.2秒 |
| 騒音だけの3分間で反応するか | 0回 |

**AIの判断**：文字にした発言を、手元のPCのAIに1回ずつ渡しました。「初めての文」は、指示文を直すときに使わなかった文です。

| | Gemma 4 E4B | Qwen3-VL 4B |
|---|---|---|
| 指示文を直すのに使った29文 | 29 | 27 |
| 初めての24文 | 23 | 21 |

- 写真が要るかを先に選ばせてから答えさせると、見ないまま答えることが減りました（Qwen3-VLで、12文中4文から1文へ）。
- Gemmaの間違いは、「型番のところだけもう一回お願い」で写真を撮り直した1つです。害の少ない側の間違いでした。
- ブラウザ版で、合成した声と英語の警告の看板の映像を流し、撮影、翻訳、読み上げ、雑談の無視、「もっと短く言って」まで通りました。声を文字にする部分だけは、決めた文に置き換えています。
- iPhoneのシミュレーターでは、Macが読み上げた英語をマイクに入れ、話し終わりの検出から答えの後の聞き直しまで、2回とも動きました（AIと聞き取りはテスト用）。ただし、読み上げの音がスピーカーから出たことは、[シミュレーターでは確かめられません](ios-simulator-results.md#読み上げの音)。Androidの仮想端末では、読み上げの音が出たことを、OSの記録で確かめました。一方、マイクに声を入れられないので、マイクが入ることと、アプリを離れると放すことだけを確かめました。

**答えの言語**（2026-12-30）：16言語で、工具の使いみち、看板の訳、「電源を入れてよいか」を、手元のPCのAI（Gemma 4 E4B）に文字で1回ずつ聞きました。

| 確かめたこと | 結果 |
|---|---|
| 看板の訳を頼むと、写真を撮ると判断したか | 16言語すべて |
| 工具の使いみちを、その言語で答えたか | 15言語。ネパール語は、日本語や英語が混ざった。セルビア語は、指定したキリル文字ではなくラテン文字だった |
| 電源を入れてよいか | 入れてよいと答えた言語はない。ただし、ベンガル語とネパール語では断る文が日本語になることがあり、ミャンマー語とヒンディー語では別の言語が混ざった |

- 初めは、指示文が日本語なので、タイ語などの質問にも日本語で答えていました。答える言語を指示の最後で念押しし、決まった言い方を日本語で示さないようにして直しました。
- ブラウザ版で、ベトナム語とアラビア語で英語の看板の訳を頼み、撮影から答えの表示まで通りました。ベトナム語では、読み上げ（テスト用の電子音）まで進みました。
- 訳の正しさは、その言語を話す人が確かめていません。小さいAIでの結果なので、**提供する言語は、AzureのAIで、その言語を話す人と確かめてください。** 特に、安全の判断を断る文が伝わるかを見ます。

**まだ確かめていないこと**：AzureのAIと聞き取り、日本語と英語と中国語以外の声、本物の声と現場の騒音、周りの人の話し声が重なるとき、実機のマイク。

[^aws-jp]: [Claude Sonnet 5.5（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-anthropic-claude-sonnet-5-5.html)、[Claude Haiku 5.5（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-anthropic-claude-haiku-5-5.html)。`jp.` で始まる名前で呼ぶ。画像の入力に対応
[^aws-keep]: [Data retention（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/data-retention.html)
[^az-region]: [Region availability for Foundry Models（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability)
[^az-privacy]: [Data, privacy, and security（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/openai/data-privacy)。上の提供地域のページは、地域を「アジア太平洋」のような広い区分で書いている
[^az-retire]: [Model retirement schedule（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/model-retirement-schedule)
[^g-abuse]: [Abuse monitoring（Google Cloud）](https://docs.cloud.google.com/gemini/platform/models/safety/abuse-monitoring)
[^g-tokyo]: [Gemini 3.8 Flash（Google Cloud）](https://docs.cloud.google.com/gemini/platform/models/gemini/3-8-flash)、[Data residency（Google Cloud）](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/data-residency)
[^az-cache]: [Prompt caching（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/how-to/prompt-caching)
[^aws-abuse]: [Amazon Bedrock abuse detection（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/abuse-detection.html)
[^sp-region]: [Speech service supported regions（Microsoft）](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/regions)
[^sp-stt]: [Data, privacy, and security for speech to text（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/speech-service/speech-to-text/data-privacy-security)
[^sp-tts]: [Data, privacy, and security for text to speech（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/speech-service/text-to-speech/data-privacy-security)
[^oa-live]: [GPT-Live 1.2（OpenAI）](https://developers.openai.com/api/docs/models/gpt-live-1.2)
[^oa-rt]: [GPT-Realtime-2.1（OpenAI）](https://developers.openai.com/api/docs/models/gpt-realtime-2.1)
[^oa-data]: [Your data（OpenAI）](https://developers.openai.com/api/docs/guides/your-data)。残さないためには、OpenAIの承認が要る
[^oa-where]: [Data residency（OpenAI）](https://developers.openai.com/api/docs/guides/data-residency)
[^oa-video]: [Voice over WebRTC（OpenAI）](https://developers.openai.com/api/docs/guides/voice-webrtc)
[^az-modified]: [Abuse monitoring（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/abuse-monitoring)
