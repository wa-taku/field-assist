# うまくいかないとき

通話や翻訳を試していて困ったときの、原因と直し方です。コマンドは `server` フォルダで実行します。

| 困っていること | 見る所 |
|---|---|
| まったく訳が出ない | [訳が出ない](#訳が出ない) |
| ときどき訳が抜ける | [一部の発言だけ訳されない](#一部の発言だけ訳されない)、[混雑で断られている](#混雑で断られている) |
| 話していない言葉や音が出る | [話していない言葉が出る](#話していない言葉が出る)、[言葉ではない音が聞こえる](#言葉ではない音が聞こえる) |
| 聞き違えられる | [最初の言葉が抜ける、違う言葉になる](#最初の言葉が抜ける違う言葉になる)、[名前が違って聞き取られる](#名前が違って聞き取られる) |
| 前の発言の訳が出る | [前の発言の訳が出る](#前の発言の訳が出る) |
| 雑音がする、自分の声が返る | [雑音や自分の声が聞こえる](#雑音や自分の声が聞こえる) |
| 直したはずなのに変わらない | [最新版で動いているか確かめる](#最新版で動いているか確かめる) |

サーバーが止まったときや通信が切れたときに、アプリがどう動くかは [停止や壊れた入力の試験](failure-behavior.md) と [圏外のときの動き](offline.md) にあります。Azureでの調べ方は [Terraformの手順](setup-terraform.md#8-知っておくこと) にあります。

> **人に見せるとき:** ログにはプロジェクトIDが含まれることがあります。`.env` と認証ファイルの中身は、チャットやメールで送らないでください。

## 訳が出ない

通話画面の上に出る表示で、見る場所が変わります。

| 表示 | 考えられる原因 |
|---|---|
| 翻訳が止まっています。再接続中（一瞬「翻訳中」に変わることがある） | Geminiにつながっていない。[試し方の2章](trial.md#2-本物の翻訳に切り替える)のコマンド、`.env` の `COMPOSE_FILE`、`GOOGLE_CREDENTIALS_FILE` の場所を確認する |
| 翻訳を準備中 | 翻訳エージェントが動いていない。`GOOGLE_CLOUD_PROJECT` が空でないかを確認する |
| 翻訳中のまま、訳が出ない | つながってはいる。マイクの権限と、下のログを確認する |

通話を試した後、`server` フォルダで次を実行すると、つながらなかった理由が出ます。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "(caused by|RuntimeError:).{0,200}" | tail -3
```

```powershell
# Windows（PowerShell）
docker compose logs agent | Select-String "(caused by|RuntimeError:).{0,200}" | ForEach-Object { $_.Matches[0].Value } | Select-Object -Last 3
```

## 最新版で動いているか確かめる

新しいコードを取り込んだ後は、`--build` を付けて起動し直します。通話を始めた後、翻訳エージェントの版がログに出ます。[測定](measure-translation.md)では、最初の行に出ます。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "translator version [0-9.-]*" | tail -1
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs agent | Select-String "translator version [0-9.-]*" | ForEach-Object { $_.Matches[0].Value } | Select-Object -Last 1
```

手元の版は、`server/agent/__init__.py` に書いてあります。

## 一部の発言だけ訳されない

画面の下の表示で、いま話して伝わるかが分かります。

| 表示 | 意味 |
|---|---|
| 話すと翻訳されます | マイクが入っていて、翻訳も動いている。準備中や、翻訳をオフにしている間は出ない |
| 声が届いています | 声がサーバーまで届いている。話しているのに出なければ、マイクの選択と権限を確認する |
| 訳を再生中。話すにはマイクを押してください | 訳の音をマイクが拾わないように、マイクを止めている。**この間の声は届かない。** 押すと訳の音が消え、話せる |
| 伝わりませんでした。もう一度話してください | 声は届いたが、Geminiから文字か訳が返らなかった |

Geminiが返さなかった発言は、ログにも残ります（話した内容は残りません）。通話の後に実行してください。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "(speech was not transcribed|no translation): [^\"]*"
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs agent | Select-String '(speech was not transcribed|no translation): [^"]*' | ForEach-Object { $_.Matches[0].Value }
```

`speech was not transcribed` は聞き取られなかった発言、`no translation` は聞き取られたのに訳が出なかった発言です。文の一部だけが抜けたときは、どちらにも出ません。どれくらい抜けるかは、[聞き落としの測定](measure-translation.md#聞き落としを測る)で調べられます。

## 混雑で断られている

ログに `RESOURCE_EXHAUSTED` と出るときは、Geminiに同時に開ける接続の数を超えています。上限は、Google Cloudのプロジェクトごとに決まっています。上限が20本なら、同時に10組までが目安です（[使う接続の数](hosting.md#geminiに同時に開ける接続)）。サーバーに設定した数（`GEMINI_CONNECTIONS`、Azureでは `gemini_connections`）が、認められた数より大きくないかも確かめます。断られた発言は自動でやり直しますが、混雑が続くと抜けます。

上限は、Google Cloudの画面の「IAMと管理」→「割り当てとシステム上限」で確かめます。見るのは、サービスが **Agent Platform API**、名前が「Bidi generate content concurrent requests …」、対象が `gemini-4-live-translate` の行です。足りなければ、その行から引き上げを申請してください。「Gemini API」の行は別の窓口のもので、関係しません。

## 話していない言葉が出る

マイクが拾った小さな音を、Geminiが別の言葉として文字にすることがあります。次のものは、訳も字幕も出しません。

- スピーカーから出た訳を拾ったもの（流した訳と音を比べて見分ける）
- 相手の言語で聞こえた言葉のうち、ほかの人の声や訳と時刻が重なるもの

相手の生の声を拾い、それが話した人自身の言語の言葉になった場合は、本人の声と区別できないので残ります。**同じ部屋で試すときは、2人ともイヤホンを使い、離れて座ってください。**

捨てた理由と回数は、次のコマンドで分かります（話した内容は残りません）。`showing words already in` は、相手の言語で聞こえた言葉を、本人のものとみなして字幕に出した記録です。

```sh
# Mac / Linux
docker compose logs agent | grep -oE "(ignored a sound|showing words already)[^\"]*"
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs agent | Select-String '(ignored a sound|showing words already)[^"]*' | ForEach-Object { $_.Matches[0].Value }
```

## 言葉ではない音が聞こえる

物音や「うーん」という声にも、Geminiが声を返すことがあります。原文の文字が届かない発言は、訳の声を流しません。それでも聞こえるときは、すぐに次のコマンドを実行し、最後の数行を控えてください。いつ、何秒の声が流れたかが分かります（話した内容は残りません）。

```sh
# Mac / Linux
docker compose logs -t agent | grep -E "utterance: |without words" | tail -5
```

```powershell
# Windows（PowerShell。動作は未確認）
docker compose logs -t agent | Select-String "utterance: |without words" | Select-Object -Last 5
```

## 最初の言葉が抜ける、違う言葉になる

「Would」が抜けたり「What」になったりするのは、Geminiの聞き取りの問題と見ています。合成した声の弱い出だしの8文を、声の大きさと雑音を変えて40回流すと、すべてで話し始める0.2秒以上前からの音声をGeminiに送れていました。マイクや端末の雑音除去で消えている可能性は残ります。字幕の原文が違っていたら、もう一度話してください。

## 名前が違って聞き取られる

「Ken」が「Kang」になるように、短い名前は聞き取り違いが起きやすい言葉です。配信の前に「今日の作業」へ、「参加者はKen、Sato」のように書くと、翻訳に渡ります。効果はまだ確かめていません。

## 前の発言の訳が出る

似た文を続けて話すと、Geminiが前の発言の訳を繰り返したり、名前を前のものに置き換えたりすることがあります。同じ接続の中で、前の発言を覚えているためです。いまは発言ごとに新しい接続を使い、前の発言が影響しないようにしています。0.7秒ほど黙ると、1つの発言が終わったとみなします。

依頼が「〜しました」と訳されることが多いときは、`.env` に `TRANSLATION_SPLIT=whole` と書いて起動し直すと、話し終えてから訳し始めます。訳は1〜2秒遅くなります。

## 雑音や自分の声が聞こえる

| 聞こえ方 | 考えられる原因 | 試すこと |
|---|---|---|
| 話した少し後に、自分の言葉がそのままの言語で返ってくる | 相手側のマイクが、こちらの声を拾っている | サーバーを最新版にする（復唱を止め、訳す必要のない言葉の声も流さないようにした）。それでも続くときは、2人が別の部屋に分かれる |
| 自分の話が、少し違う言い方で返ってくる | 相手のスピーカーから出た訳を、相手のマイクが拾い、もう一度訳している | 相手がイヤホンを使う。または、相手の設定の「訳の再生中はマイクを止める」をオンにする |
| 訳の声にザラザラした音が混ざる | Geminiが作る声に混ざっている可能性がある | `.env` に `TRANSLATION_VOICE=Kore` と書いて起動し直し、決まった声と比べる |
| 訳の声が、発言のたびに少し変わる | 発言ごとに、話した人に似せた声を作り直している | 同じく `TRANSLATION_VOICE=Kore` を試す。決まった声になる |
| 訳の声が、ぶつぶつ途切れる | Geminiからの音声の届き方が乱れている | [場面の効果の測定](measure-translation.md#場面の効果を測る)で、「音の途切れ」の回数を見る |

PCのブラウザは、初めの設定では再生中もマイクを止めません。相手の話が二重に訳されて返るときは、イヤホンを使うか、設定の「訳の再生中はマイクを止める」をオンにしてください。

## それ以外の不具合

次の内容が手がかりになります。

```sh
docker compose logs --tail 100 api agent livekit
```
