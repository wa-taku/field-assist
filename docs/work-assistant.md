# 映像を見て答える作業支援AI

写真や映像の1枚について、AIに質問できます。型番や計器の値を読む、外国語の注意書きを訳す、といった使い方です。使い方は2つあります。

| 使う人 | 入口 | 画像 |
|---|---|---|
| 通話中の支援者 | 通話の画面の「AIに聞く」 | 相手から届いている映像の1枚 |
| 1人で作業する人（通話は不要） | 最初の画面の「AIに聞く」 | その場で撮る写真 |

**初期設定では使えません。** 本物のAIは、[Azureの東日本に置くもの](#azureのaiを使う)を第一候補にしています。**実際のAzureでは、まだ動かしていません。** それまでは、テスト用の答えか、[手元のPCで動かすAI](#手元のpcで無料で試す)で試せます。AzureのAIの正しさは、まだ写真で確かめていません（[確かめる道具](../poc/vision/README.md)）。

## 動き

### 通話中に支援者が聞く

1. 支援者の画面だけに「AIに聞く」が出ます。使えないサーバーや会社では出ません。
2. 押すと映像の1枚が止まって表示されます。指で広げると、**枠に見えている範囲だけ**を送ります。
   映像が粗く届いているときは、読み違えやすいことを知らせます。近くで写してもらってから、右上のカメラのボタンで撮り直します。
3. 用意した質問を選ぶか、600字までの質問を書いて送ります。
4. 配信者の画面に「支援者がAIに画像を送りました」と10秒出ます。配信者に知らせられなかったときは、AIに送りません。
   配信者か支援者が電話などで保留中の間は、使えません。配信者が知らせを見られず、iPhoneでは映像も止まるためです。先に届いた答えは、そのまま読めます。
5. 答えは「AIの参考回答」として、支援者の画面だけに、できた分から出ます。送った画像も並びます。

### 作業者が1人で聞く

1. 最初の画面の「AIに聞く」を押すとカメラが開きます。作業の場面（工事現場など）も選べます。
2. 知りたいものを大きく写して撮ります。撮った後と、アプリを離れている間は、カメラを止めます。
3. 質問の選び方、送る範囲、答えの出方は、通話中と同じです。撮り直しても、前の答えは残ります。
4. 画面を閉じると、写真も答えも消えます。

いまはスマートフォンのカメラ、マイク、スピーカーだけを使います。[スマートグラスなどに替える口](architecture-study.md#7-スマートグラスなど外部デバイスへの備え)は用意しました。

### 話すだけで聞く

[声の設定](#声の設定)をしたサーバーでは、「作業者が1人で聞く」の画面を開くとマイクも入り、ボタンを押さずに使えます。

1. カメラを向けて、「この看板に書かれていることを翻訳して」のように話します。約1秒黙ると、話し終わったとみなします。
2. 声を文字にして、AIが次の3つから選びます。

   | AIの判断 | すること |
   |---|---|
   | 写真が要る（読む、訳す、見比べる、目の前の物について聞く） | 話し終わったときに撮った1枚を送って答える。短い音で、撮ったことを知らせる |
   | 写真は要らない（言葉の意味、計算、「もっと短く言って」など） | 写真を送らずに答える |
   | 質問ではない（人との会話、独り言、放送など） | 答えない。聞き取った文だけを画面に出す |

3. 答えを読み上げ、終わるとまた聞き始めます。直前の3つのやり取りを踏まえて答えます。

- **マイクが入っている間は、周りの人の会話も、文字にするためにサーバーとAzureへ送られます。** 話し声がないときは送りません。声、文字、写真のどれも残しません。使う前に、周りの人にも伝えてください。
- 右下のマイクのボタンで切れます。切ったことは、次に開いたときも覚えています。
- 話し始めと話し終わりは、端末の中で見分けます（Silero VAD。MITライセンス）。
- 考えを待つ間に話した言葉は、最後の1つだけを続けて聞きます。読み上げの間はマイクを放すので、話しても届きません。止めるときは、答えの右上のボタンを押します。
- アプリを離れるとカメラもマイクも放し、戻るとまた聞き始めます。この画面を開いている間は、画面は自動で消えません。
- 撮影ボタンを押すと、次の「声で聞く」や、選択肢と文字での質問も使えます。送る範囲を選びたいときは、こちらを使います。

### 声で聞く

「作業者が1人で聞く」ときは、撮った写真を見ながら、質問を声でして、答えを声で聞けます。[設定](#声の設定)が要ります。通話中の「AIに聞く」では使えません。声がそのまま相手に届いてしまうためです。

1. 写真を撮り、「声で聞く」を押して、「話してください」と出てから話します。長さは30秒までです。
2. 「話し終えたら押す」を押すと、話した内容が文字になって画面に出て、写真と一緒にAIへ送られます。
3. 答えは、文が1つできるたびに読み上げます。画面にも同じ文が出ます。もう一度聞くことも、止めることもできます。
4. 聞き違えていたら、答えの途中でも「言い直す」で録り直せます。質問の欄で文字を直して送ることもできます。

- 読み上げは、右上のスピーカーの印で切れます。切った後は、声も作りません。
- 読み上げの間はマイクを開かず、話し始めると読み上げが止まります。読み上げた声が、質問に混ざることはありません。
- 話している間にアプリを離れると、録音をやめて、それまでの声を捨てます。読み上げも止まります。
- 作業の場面を選んでおくと、その場面の用語を手がかりにして聞き取ります。
- アカン語とルワンダ語はAzureが聞き取れないので、文字で聞きます。
- 読み上げは73言語です。アカン語、ベラルーシ語、ハウサ語、ルワンダ語、シンド語は、Azureに標準の声がない[^sp-lang]ので、文字だけで答えます。

### 共通の決まり

| 項目 | 決まり |
|---|---|
| 答えの言語 | 聞いた人が選んだ「あなたが話す言語」。翻訳と同じ78言語。画面のボタンや案内も、同じ言語で出る |
| 安全の判断 | 触ってよいか、電源を入れてよいかには答えず、現場の責任者に確かめるよう促すよう、AIに指示している |
| 回数 | 通話中は1回の通話で30回まで。1人で使うときは、写真での質問が1人1日100回、声を文字にするのが500回まで（日本時間の0時に戻る）。声を使い切ると、マイクが切れる |
| 待つ時間 | 答え始めるまで15秒、そこから15秒。手元のPCのAIだけは、それぞれ5分 |
| 圏外 | 質問を端末のメモリに預かり、つながると自動で送る。やめることもできる。画面を閉じるか10分たつと捨てる（[圏外のときの動き](offline.md)） |
| 残すもの | 通話ごと、または人と日ごとの質問の回数、声を文字にした回数、かかった時間、声の長さ、モデルの名前。**画像、声、質問、答えは、データベースにもログにも残さない**。読み上げの声は、鳴らす間だけ端末に置き、鳴り終わると消す |

録画を残す通話でも、質問と答えは録画に入りません。Google側には、不正利用の監視のために一時的に残ることがあります（[検討書の6章](architecture-study.md#6-保存は国内のみを守る方法)）。

## 設定

`server/.env` の `ASSIST_ENGINE` で切り替えます。

| 値 | 答えるもの | 画像の行き先 |
|---|---|---|
| `off`（初期設定） | 使わない | − |
| `fake` | テスト用の決まった答え | どこにも送らない |
| `local` | 手元のPCで動かすAI | PCの中だけ |
| `azure` | GPT-6 Luna | Azure。処理はアジア太平洋の国のどこか |
| `gemini` | Gemini Hydrogen | Google Cloud（国外）。国外に残りうるので、顧客の画像には使わない |

### 声の設定

`server/.env` の `ASSIST_VOICE` で切り替えます。`ASSIST_ENGINE` が `off` なら、声も使えません。

| 値 | 聞き取りと読み上げ | 声の行き先 |
|---|---|---|
| `off`（初期設定） | 使わない（文字だけ） | − |
| `fake` | テスト用。何を話しても決まった質問になり、答えの代わりに電子音が鳴る | どこにも送らない |
| `azure` | Azureの音声認識と標準の読み上げ | Azureの東日本 |

### 会社ごとに有効にする

External IDでサインインするサーバーでは、`ASSIST_ENGINE` に加えて、了承を得た会社を1社ずつ有効にします。**どの会社も、最初は無効です。** 声を使うなら、画像だけでなく、**声をAzureで文字にすること**も了承を得ます。

```sh
docker compose exec api python -m api.admin list                  # 会社のIDを調べる
docker compose exec api python -m api.admin assist-on <組織ID>    # 戻すときは assist-off
```

通話中の「AIに聞く」は次に通話に入ったときから、最初の画面の入口は、アプリを開き直したときに変わります。使えるようになった支援者には、文字を読めるよう、いつも細かい映像（1280×720）が届くので、画面の小さい端末では通信量が増えます。開発用の共通コードでサインインするサーバーには会社の区別がないので、`ASSIST_ENGINE` だけで決まります。

## 画像をどこで処理するか

方針は、**処理はできれば国内、難しければ国外でもよい。保存は国外にしない**、です。公式の資料で比べた結果です（2026-12-29時点）。**まずAzureで進めます。**

| 候補 | 処理の場所 | 保存 | 判断 |
|---|---|---|---|
| AWS Bedrock（Claude Sonnet 5.5、Haiku 5.5） | **東京と大阪だけ**[^aws-jp] | 保存しない設定（`none`）を選べる。児童の性的虐待が疑われる画像だけは例外[^aws-keep] | 処理も国内にできる。AWSとの契約が増えるので、Azureが合わないときに検討する |
| **Azure東日本（GPT-6 Luna、GPT-6.1 Terra、Data Zone）** | アジア太平洋の国のどこか[^az-region] | 不正利用の疑いで抜き出された分だけ。資源を置いた地域に保存[^az-privacy] | **第一候補。** いまの契約で使える。[Microsoftへの確認](#microsoftに確かめること)が要る |
| Azure東日本（GPT-4o、GPT-4.1 mini、Standard） | **日本**[^az-region] | 同上 | 2027-04-14に提供が終わる[^az-retire]ので採らない |
| Google Cloudの東京（Gemini 3.8 Flash） | **東京** | 疑わしい分だけ、選んだ場所に最大90日[^g-abuse] | 専用の容量の購入が要る[^g-tokyo]。使った分だけの支払いは国外（`global`、`us`、`eu`）だけ |
| Google Cloudの `global`（いま組み込んである `gemini`） | 世界のどこか | 疑わしい分が、国外に残りうる | **方針に合わないので、顧客の画像には使わない** |

- Azureでは、送った内容から作ったキャッシュが、処理した国にしばらく残ることがあります。**止められるのはGPT-5.6以降だけ**なので[^az-cache]、それより前のモデル（GPT-5.4 miniなど）は使いません。サーバーは、キャッシュを止め、履歴を保存しない窓口（Chat Completions）を使います。
- AWSでも、Claude Opus 5.6とClaude Fableは、特別な承認を受けない限り最大30日保存されるので、候補から外しました[^aws-abuse]。
- Azureで新しいモデルを日本だけで動かすには、専用の容量（Regional Provisioned）の購入が要ります[^az-region]。
- 答えの正しさは、まだ比べていません。[写真で比べる道具](../poc/vision/README.md)で確かめてから決めます。

[^aws-jp]: [Claude Sonnet 5.5（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-anthropic-claude-sonnet-5-5.html)、[Claude Haiku 5.5（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-anthropic-claude-haiku-5-5.html)。`jp.` で始まる名前で呼ぶ。画像の入力に対応
[^aws-keep]: [Data retention（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/data-retention.html)
[^aws-abuse]: [Amazon Bedrock abuse detection（AWS）](https://docs.aws.amazon.com/bedrock/latest/userguide/abuse-detection.html)
[^az-region]: [Region availability for Foundry Models（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability)
[^az-privacy]: [Data, privacy, and security（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/openai/data-privacy)。上の提供地域のページは、地域を「アジア太平洋」のような広い区分で書いている
[^az-modified]: [Abuse monitoring（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/abuse-monitoring)
[^az-retire]: [Model retirement schedule（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/concepts/model-retirement-schedule)
[^az-cache]: [Prompt caching（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/openai/how-to/prompt-caching)
[^g-abuse]: [Abuse monitoring（Google Cloud）](https://docs.cloud.google.com/gemini/platform/models/safety/abuse-monitoring)
[^g-tokyo]: [Gemini 3.8 Flash（Google Cloud）](https://docs.cloud.google.com/gemini/platform/models/gemini/3-8-flash)、[Data residency（Google Cloud）](https://docs.cloud.google.com/gemini-enterprise-agent-platform/resources/data-residency)

### 声をどこで処理するか

聞き取りと読み上げは、**どちらもAzureの東日本**で行います。次の使い方だけを選んだので、声も文もAzureに保存されません。

| 使い方 | 処理 | 保存 |
|---|---|---|
| 高速文字起こし | 東日本[^sp-region] | しない[^sp-stt] |
| 標準の声（ニューラル音声）での読み上げ | 東日本[^sp-region] | しない[^sp-tts] |
| 一括の文字起こし | 東日本 | 結果が残る[^sp-stt]ので、使わない |
| HDの声での読み上げ | 東日本の外でも処理しうる[^sp-region]ので、使わない | − |

### 映像を見せながら話すAI

「カメラがオンならGPT-Live 1.2、オフならGPT-Realtime-2.1」という案も調べました（2026-12-30時点）。**いまは採りません。** 国外に保存しない方針に合わないためです。

| | GPT-Live 1.2 | GPT-Realtime-2.1 |
|---|---|---|
| 映像 | 動画をそのまま見る。同じ通話のまま、カメラを入り切りできる[^oa-live] | 動画は見られない。写真は見られる[^oa-rt] |
| 料金（OpenAI） | 1分$0.05、カメラを使う間は$0.07[^oa-live] | 話した分だけ。10秒の質問と20秒の答えで約$0.03[^oa-rt] |
| OpenAIと直接契約するとき | 監視の記録が最長30日残る[^oa-data]。保存先に日本を選べない[^oa-where] | 同じ |
| Azureで使うとき | 置ける地域に日本がなく、1.2は一覧にまだない[^az-region] | 東日本の窓口から使えるが、処理は世界のどこか[^sp-region] |

- 使うとしても、モデルは切り替えません。GPT-Live 1.2だけで、カメラを使うときも使わないときも足ります。切り替えると、つなぎ直しと、それまでの会話の引き継ぎが要ります。
- 細かい文字は、高画質でも読み違えることがあると公式にあります[^oa-video]。銘板や計器は、写真を撮って聞く、いまの形に任せます。

[^sp-lang]: [Language and voice support for the Speech service（Microsoft）](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/language-support)（2026-12-30に確認）
[^sp-region]: [Speech service supported regions（Microsoft）](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/regions)
[^sp-stt]: [Data, privacy, and security for speech to text（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/speech-service/speech-to-text/data-privacy-security)
[^sp-tts]: [Data, privacy, and security for text to speech（Microsoft）](https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/speech-service/text-to-speech/data-privacy-security)
[^oa-live]: [GPT-Live 1.2（OpenAI）](https://developers.openai.com/api/docs/models/gpt-live-1.2)
[^oa-rt]: [GPT-Realtime-2.1（OpenAI）](https://developers.openai.com/api/docs/models/gpt-realtime-2.1)
[^oa-video]: [Voice over WebRTC（OpenAI）](https://developers.openai.com/api/docs/guides/voice-webrtc)
[^oa-data]: [Your data（OpenAI）](https://developers.openai.com/api/docs/guides/your-data)。残さないためには、OpenAIの承認が要る
[^oa-where]: [Data residency（OpenAI）](https://developers.openai.com/api/docs/guides/data-residency)

### Microsoftに確かめること

顧客の画像を送る前に、Azureの窓口に次の3つを確かめます。

1. 東日本に置いたFoundryで、不正利用の監視のために保存される入力と出力は、日本の中だけに保存されるか。資料によって、「資源を置いた地域」と「アジア太平洋」の2つの書き方があります。
2. Data Zone（アジア太平洋）で処理する国はどこか。
3. 人が確認するための保存をなくす申請（Modified abuse monitoring）ができるか。通れば、この保存もなくなります。対象は、2027年1月15日より前に出たモデルです[^az-modified]。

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
- **手元のAIの答えの正しさは、本番で使うモデルの正しさを示しません。** 画面の動き、指示文の良し悪し、間違えやすい質問を先に見つけるために使います。

### 試した結果（2026-12-29）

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

### 話すだけで聞く機能を試した結果（2026-12-30）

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

- iPhoneのシミュレーターでは、Macが読み上げた英語をマイクに入れ、話し終わりの検出から答えの後の聞き直しまで、2回とも動きました（AIと聞き取りはテスト用）。ただし、読み上げの音がスピーカーから出たことは、[シミュレーターでは確かめられません](setup-ios.md#6-シミュレーターで確かめたこと)。Androidの仮想端末では、読み上げの音が出たことを、OSの記録で確かめました。一方、マイクに声を入れられないので、マイクが入ることと、アプリを離れると放すことだけを確かめました。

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

## AzureのAIを使う

AIを置くだけなら費用はかからず、質問した分だけかかります。GPT-6 Lunaなら、1回0.1円に届かない見込みです。鍵は作らず、サーバーと、設定した人のIDだけが使えます。

1. **AIを置きます。** `infra/setup/terraform.tfvars` に `azure_ai = true` を加え、サブスクリプションの所有者が `infra/setup` の `terraform apply` を行います（[手順](setup-terraform.md#2-最初の準備1回だけ)の2と同じ操作）。`0 to destroy` であることを確かめて `yes` と入力します。東日本に、GPT-6 LunaとGPT-6.1 Terraの2つが置かれます。
2. **一時的なトークンを出します。** 手元のPCから試すときに使います。約1時間で切れます。人に見せず、チャットにも貼らないでください。

   ```sh
   az login
   az account get-access-token --scope https://ai.azure.com/.default --query accessToken --output tsv
   ```

3. **正しさを比べます。** [写真で比べる道具](../poc/vision/README.md)で、どちらのモデルを使うかを決めます。
4. **手元のサーバーで試します。** `server/.env` を次のように直し、`docker compose up --build` で起動し直します。接続先の名前は、`infra/setup` で `terraform output app` を実行すると、`azure_ai_url` に出ます。

   ```sh
   ASSIST_ENGINE=azure
   ASSIST_URL=https://（名前）.openai.azure.com/openai/v1
   ASSIST_TOKEN=（2で出した値）
   # ASSIST_MODEL=gpt-6.1-terra   # 何も書かなければ gpt-6-luna
   ```

5. **声を試します。** `terraform output app` の `azure_speech` に出る2つの値と、声のためのトークンを `server/.env` に足します。トークンは2と同じく、人に見せないでください。

   ```sh
   az account get-access-token --scope https://cognitiveservices.azure.com/.default --query accessToken --output tsv
   ```

   ```sh
   ASSIST_VOICE=azure
   SPEECH_URL=https://（名前）.cognitiveservices.azure.com
   SPEECH_RESOURCE_ID=（resource_id の値）
   SPEECH_TOKEN=（上で出した値）
   ```

   **実際のAzureの声では、まだ動かしていません。** つながるか、現場の騒音の中で正しく聞き取れるか、型番や単位を正しく読み上げるかを、ここで確かめます。
6. [Azureのサーバーで使う](#azureのサーバーで使う)に進みます。

答えられないときは、`docker compose logs api` に理由の符号が出ます。`401` はトークンの期限切れ、`403` は権限がまだ行き渡っていない（数分待つ）、`404` はモデルの名前違い、`content_filter` はAzureの安全の仕組みに止められたことを表します。

## Azureのサーバーで使う

1. [AzureのAIを置く手順](#azureのaiを使う)の1と、[Microsoftへの確認](#microsoftに確かめること)を済ませます。
2. `infra/app/settings.auto.tfvars` の `assist_engine` を `"azure"` にして `main` に入れます。声も使うなら、`assist_voice` も `"azure"` にします。鍵の追加は要りません。
3. 了承を得た会社を有効にします。

   ```sh
   az containerapp exec --resource-group remote-assist --name api --command bash
   python -m api.admin assist-on <組織ID>   # 開いた画面の中で実行する
   ```

止めるときは `assist_engine` を `"off"` に戻します。声だけ止めるなら `assist_voice` を `"off"` にします。1社だけ止めるなら `assist-off` を使います。

Google CloudのGemini（`assist_engine = "gemini"`）でも動きますが、画像が国外に残りうるので、**顧客の画像には使わないでください。** [本物の翻訳に切り替える手順](setup-terraform.md#4-本物の翻訳に切り替える)で `google_project` を設定しておく必要があります。
