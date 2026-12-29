# 要約と作業報告の見本

> **Geminiが作ったものではありません。** 手元で動く無料のLLM（GoogleのGemma 4、12B）に、Geminiに渡すのと同じ指示で作らせ、本番と同じ確認の処理に通したものです。手を加えていません。会話は作り物です。

（）の数字は、もとになった字幕の番号です。アプリでは、項目を押すとその字幕が出ます。見出しは、アプリでは表示の言語に合わせて変わります。

## 日本語で話す人に見えるもの

冷却水ポンプからの水漏れを確認するため、ポンプを停止し、電圧の有無を確認した。オイルシールにひびがあり、フランジのボルトが緩んでいることが判明した。オイルシールの予備がないため、部品の注文と遮断器への札の取り付けを行う予定である。

### 行った作業

- ポンプを停止し、遮断器を切った。（5）
- 検電器で電圧がないことを確認した。（7）
- トルクレンチでボルト2本とも54ニュートンメートルで締めた。（11）

### 確認した状態

- 冷却水ポンプの下から水が漏れており、圧力計は0.35メガパスカルである。（1, 3）
- オイルシールにひびがあり、フランジのボルトが2本緩んでいる。（9）
- オイルシールの予備がない。（13）

### 支援者の指示

- 遮断器を切るまで、カバーを開けないこと。（4）
- 検電器で電圧がないことを確認すること。（6）
- ボルトを54ニュートンメートルで締めること。（10）
- シールを交換するまでポンプを再起動しないこと。遮断器に札を付けること。（14）

### 残っている作業

- オイルシールを注文し、部品が届いたら連絡する。シールを交換するまでポンプを再起動せず、遮断器に札を付ける。（14, 15, 16）

## 英語で話す人に見えるもの

The worker and supporter discussed a water leak from the cooling water pump. The worker stopped the pump, checked for voltage, and found a cracked oil seal and loose flange bolts. Since no spare oil seal is available, the worker will order a part and tag the breaker until the repair is complete.

### 行った作業

- The worker stopped the pump and turned off the circuit breaker.（5）
- The worker confirmed there is no voltage with the voltage detector.（7）
- The worker tightened both bolts to 54 newton meters with a torque wrench.（11）

### 確認した状態

- Water is leaking from under the cooling water pump, and the pressure gauge reads 0.35 megapascals.（1, 3）
- The oil seal is cracked and two flange bolts are loose.（9）
- There is no spare oil seal.（13）

### 支援者の指示

- Do not open the cover until the breaker is off.（4）
- Check that there is no voltage with the voltage detector.（6）
- Tighten the bolts to 54 newton meters.（10）
- Do not restart the pump until the seal is replaced. Put a tag on the breaker.（14）

### 残っている作業

- Order the oil seal and contact the supporter when the part arrives. Do not restart the pump until the seal is replaced and put a tag on the breaker.（14, 15, 16）

## 気になる点

- 「残っている作業」に、注文、連絡、再起動の条件、札の4つが1項目にまとまっている。分かれているほうが見やすい
- 「まずポンプを止める」「カバーを開けてオイルシールを見る」の2つの指示が、指示の一覧から抜けた（どちらも済んだ作業）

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
