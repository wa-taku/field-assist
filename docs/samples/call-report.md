# 要約と作業報告の見本

> **本物のGeminiが作ったものではありません。** この環境からはGeminiにつなげないため、開発を手伝ったAI（Claude）が、Geminiに渡すのと同じ指示に従って答えを書きました。その答えを、本番と同じ確認の処理に通しています。会話は作り物です。本物での試し方は [通話後の要約と作業報告](../call-reports.md#本物のgeminiで試す) にあります。

（）の数字は、もとになった字幕の番号です。アプリでは、項目を押すとその字幕が出ます。見出しは、アプリでは表示の言語に合わせて変わります。

## 日本語で話す人に見えるもの

冷却水ポンプの下からの水漏れについて、作業者が支援者に相談した。ポンプを止めて調べると、オイルシールのひびと、フランジのボルト2本の緩みが見つかった。ボルトは締め直したが、オイルシールは予備がなく交換できていない。交換が済むまで、ポンプは再起動しない。

### 行った作業

- ポンプを止め、遮断器を切った（5）
- 検電器で、電圧がないことを確認した（7）
- 緩んでいたボルト2本を、トルクレンチで54 N·mに締めた（9, 10, 11）

### 確認した状態

- 冷却水ポンプの下から水が漏れていた（1）
- ポンプの運転中、圧力計は0.35 MPaだった（3）
- オイルシールにひびが入っていた。フランジのボルトが2本緩んでいた（9）

### 支援者の指示

- フランジのボルトを54 N·mで締める（10）

### 残っている作業

- オイルシールの予備がないため、注文する（13）
- 遮断器に札を付ける（通話の時点では、まだ付けていない）（14, 15）
- 部品が届いたら、支援者に連絡する（16）

### 注意点

- オイルシールを交換するまで、ポンプを再起動しない（14）

## 英語で話す人に見えるもの

The worker asked the supporter about water leaking from under the cooling water pump. With the pump stopped, they found a cracked oil seal and 2 loose flange bolts. The bolts were tightened, but the oil seal has not been replaced because there is no spare. The pump must stay off until it is replaced.

### 行った作業

- Stopped the pump and turned off the circuit breaker（5）
- Checked with the voltage detector that there was no voltage（7）
- Tightened the 2 loose bolts to 54 N·m with a torque wrench（9, 10, 11）

### 確認した状態

- Water was leaking from under the cooling water pump（1）
- The pressure gauge read 0.35 MPa while the pump was running（3）
- The oil seal was cracked and 2 flange bolts were loose（9）

### 支援者の指示

- Tighten the flange bolts to 54 N·m（10）

### 残っている作業

- Order an oil seal, because there is no spare（13）
- Put a tag on the breaker (not yet done at the time of the call)（14, 15）
- Contact the supporter when the part arrives（16）

### 注意点

- Do not restart the pump until the oil seal is replaced（14）

## もとの字幕

[`server/samples/call.json`](../../server/samples/call.json) と同じものです。

| 番号 | 話した人 | 原文 | 訳文 |
|---|---|---|---|
| 1 | 作業者 | 冷却水ポンプの下から水が漏れています。 | Water is leaking from under the cooling water pump. |
| 2 | 支援者 | Is the pump still running? | ポンプはまだ動いていますか？ |
| 3 | 作業者 | はい、まだ動いています。圧力計は0.35メガパスカルです。 | Yes, it is still running. The pressure gauge reads 0.35 megapascals. |
| 4 | 支援者 | Stop the pump first. Do not open the cover until the breaker is off. | まずポンプを止めてください。遮断器を切るまで、カバーを開けないでください。 |
| 5 | 作業者 | ポンプを止めて、遮断器を切りました。 | I stopped the pump and turned off the circuit breaker. |
| 6 | 支援者 | Check that there is no voltage with the voltage detector. | 検電器で電圧がないことを確認してください。 |
| 7 | 作業者 | 検電器で確認しました。電圧はありません。 | I checked with the voltage detector. There is no voltage. |
| 8 | 支援者 | Now open the cover and look at the oil seal. | ではカバーを開けて、オイルシールを見てください。 |
| 9 | 作業者 | オイルシールにひびが入っています。フランジのボルトも2本緩んでいます。 | The oil seal is cracked. Two flange bolts are also loose. |
| 10 | 支援者 | Tighten the bolts to 45 newton meters. Sorry, 54 newton meters. | ボルトを45ニュートンメートルで締めてください。すみません、54ニュートンメートルです。 |
| 11 | 作業者 | 54ですね。トルクレンチで2本とも締めました。 | 54, right. I tightened both with the torque wrench. |
| 12 | 支援者 | Do you have a spare oil seal? | オイルシールの予備はありますか？ |
| 13 | 作業者 | 予備はありません。注文が必要です。 | There is no spare. We need to order one. |
| 14 | 支援者 | Then do not restart the pump until the seal is replaced. Put a tag on the breaker. | では、シールを交換するまでポンプを再起動しないでください。遮断器に札を付けてください。 |
| 15 | 作業者 | 分かりました。このあと札を付けます。 | Understood. I will put the tag on after this. |
| 16 | 支援者 | Thank you. Call me again when the part arrives. | ありがとうございます。部品が届いたら、また連絡してください。 |
