# 要約と作業報告の見本

> **Geminiが作ったものではありません。** 手元で動く無料のLLM（GoogleのGemma 4、12B）に、Geminiに渡すのと同じ指示で作らせ、本番と同じ確認の処理に通したものです。手を加えていません。会話は作り物です。

（）の数字は、もとになった字幕の番号です。アプリでは、項目を押すとその字幕が出ます。見出しは、アプリでは表示の言語に合わせて変わります。

## 日本語で話す人に見えるもの

冷却水ポンプからの水漏れを確認するため、遠隔サポートが行われました。オイルシールのひび割れとフランジボルトの緩みが発見され、ボルトの締め付け作業を行いました。予備のオイルシールがないため、部品の注文とポンプの停止措置を行うことで終了しました。

### 行った作業

- ポンプを停止し、遮断器を切った。（5）
- 検電器で電圧がないことを確認した。（7）
- トルクレンチを使用して2本のボルトを54ニュートンメートルで締めた。（11）

### 確認した状態

- 冷却水ポンプの下から水が漏れており、圧力計は0.35メガパスカルを示している。（1, 3）
- オイルシールにひびが入っており、フランジのボルトも2本緩んでいることが確認された。（9）
- 予備のオイルシールがないことが確認された。（13）

### 支援者の指示

- 遮断器を切るまでカバーを開けないように、まずポンプを止めるよう指示された。（4）
- 検電器で電圧がないことを確認するよう指示された。（6）
- カバーを開けてオイルシールを確認するよう指示された。（8）
- ボルトを54ニュートンメートルで締めるよう指示された。（10）
- シールを交換するまでポンプを再起動せず、遮断器に札を付けるよう指示された。（14）

### 残っている作業

- 遮断器に札を付ける作業が残っている。（15）
- オイルシールの注文と、部品到着後の再連絡が必要である。（13, 14）

## 英語で話す人に見えるもの

The call was held to address a water leak from the cooling water pump. The worker identified a cracked oil seal and loose flange bolts, and the bolts were tightened. Since a spare oil seal was unavailable, the call ended with instructions to order the part and tag the breaker to prevent restarting the pump.

### 行った作業

- The worker stopped the pump and turned off the circuit breaker.（5）
- The worker confirmed there is no voltage with the voltage detector.（7）
- The worker tightened both bolts to 54 newton meters using a torque wrench.（11）

### 確認した状態

- Water is leaking from under the cooling water pump, and the pressure gauge reads 0.35 megapascals.（1, 3）
- The oil seal is cracked and two flange bolts are loose.（9）
- It was confirmed that there is no spare oil seal.（13）

### 支援者の指示

- The worker was instructed to stop the pump first and not to open the cover until the circuit breaker is off.（4）
- The worker was instructed to check for the absence of voltage with a voltage detector.（6）
- The worker was instructed to open the cover and look at the oil seal.（8）
- The worker was instructed to tighten the bolts to 54 newton meters.（10）
- The worker was instructed not to restart the pump until the seal is replaced and to put a tag on the breaker.（14）

### 残っている作業

- The worker still needs to put a tag on the breaker.（15）
- The oil seal needs to be ordered, and a follow-up call is required once the part arrives.（13, 14）

## 気になる点

- 日本語の要約に、「札をまだ付けていない」ことが出てこない（箇条書きの「残っている作業」にはある）
- 「部品到着後の再連絡」のもとの字幕は16番だが、14番と答えている

## もとの字幕

[`server/samples/pump.json`](../../server/samples/pump.json) と同じものです。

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
