# iPhone版をMacで動かす手順

アプリのプログラムはAndroidと同じです。iPhone版を作るには、MacとXcodeが必要です。

> **確認の範囲:** GitHub ActionsのmacOS（Xcode 26.6）で、署名なしのビルドに成功しました。iPhone版に関わるファイルを変えると、[自動でもう一度確かめます](../.github/workflows/ios-build.yml)。**署名と、実機での動作はまだ確かめていません。**

## 1. 用意するもの

| もの | 条件 |
|---|---|
| Mac | Xcode 15以降が動くもの。ストアに出すときはXcode 26以降[^sdk] |
| [Flutter](https://docs.flutter.dev/get-started/install/macos) | 3.50以降 |
| iPhoneとケーブル | iOS 15以降 |
| Apple ID | 自分のiPhoneで試すだけなら、無料のもので足りる |

無料のApple IDでは、入れたアプリは**7日で開けなくなり**、入れ直しが要ります。ほかの人にも配れません[^free]。

## 2. 準備する

1. App StoreでXcodeを入れ、一度開いて追加の部品を入れます。
2. Xcodeの「Settings」→「Accounts」でApple IDを加え、「Manage Certificates」の「＋」から「Apple Development」を作ります。
3. iPhoneをケーブルでつなぎ、「このコンピュータを信頼」を選びます。
4. iPhoneの「設定」→「プライバシーとセキュリティ」→「デベロッパモード」をオンにし、再起動します。
5. `app` フォルダで、署名の設定ファイルを作ります。このファイルはGitに入りません。

   ```sh
   cp ios/Flutter/Signing.xcconfig.example ios/Flutter/Signing.xcconfig
   security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
   ```

   2行目で出る `OU=` の後の英数字10文字が、チームのIDです。`Signing.xcconfig` の `DEVELOPMENT_TEAM` に入れます。無料のApple IDでは、`APP_BUNDLE_ID` もほかの人と重ならないものにします。

## 3. iPhoneに入れる

`app` フォルダで実行します。初めてのときは、部品を取り寄せるので時間がかかります。

```sh
flutter pub get
flutter run --release
```

「信頼されていないデベロッパ」と出たら、iPhoneの「設定」→「一般」→「VPNとデバイス管理」で、自分のApple IDを信頼してから開きます。`--release` で入れたアプリは、ケーブルを外しても使えます。

最初にサーバーへつなぐとき、ローカルネットワークの確認が出ます。許可してから、「接続する」をもう一度押してください。カメラとマイクの確認は、通話を始めるときに出ます。

## 4. 確かめること

[通話と翻訳の試し方](trial.md#3-確かめること)の項目に加えて、iPhoneでは次を見てください。

| 確かめること | 見るところ |
|---|---|
| 権限 | カメラとマイクの確認が出るか。拒否した後、「設定を開く」から直せるか |
| スピーカー | 訳が、受話口ではなくスピーカーから聞こえるか |
| イヤホン | 有線とBluetoothで、つなぐ・外すたびに音の出る先が切り替わるか |
| 画面を閉じたとき | 音声の通話が続くか。映像は、iPhoneの決まりで止まる。相手の画面に「映像が届いていません」と出て、画面を開くと映像が戻るか |
| 着信 | 電話がかかってきて切った後、音声が戻るか |
| 録画の再生 | 履歴から再生できるか |

## 5. ほかの人に配る

[Apple Developer Program](https://developer.apple.com/programs/)（有料）に登録し、TestFlightを使います。その前に、次を決めます。

- **アプリのID**：`ios/Flutter/App.xcconfig` の `APP_BUNDLE_ID`。ストアに出した後は変えられません。
- **アイコンと名前**：いまは仮のものです。名前は `ios/Runner/（言語）.lproj/InfoPlist.strings` にあります。
- **集めるデータの申告**：`ios/Runner/PrivacyInfo.xcprivacy` に、名前、利用者のID、音声、映像、字幕を、アプリの機能のために使うと書いてあります。App Store Connectの申告と合わせて、内容を確かめてください。
- **暗号の申告**：通信を暗号化しているので、アップロードのときに質問が出ます。答えは法務に確認してください。

録画をPCの中に保存して試せるように、同じネットワークの中だけ、暗号化しない接続を許しています（`Info.plist` の `NSAllowsLocalNetworking`）。

[^sdk]: [Apple: Upcoming Requirements](https://developer.apple.com/news/upcoming-requirements/)（検索結果の抜粋で確認。2026年4月28日から）
[^free]: [Apple: Choosing a Membership](https://developer.apple.com/support/compare-memberships/)（検索結果の抜粋で確認）
