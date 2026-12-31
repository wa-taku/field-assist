# 商用化に向けたOSSの確認

使っているOSSのライセンスを調べた結果です（2026年12月27日時点）。法的な判断ではないため、公開前に知的財産の専門家の確認を受けてください。

## 結論

**自社でサーバーを動かし、アプリをストアで配る形なら、商用化を妨げるOSSは見つかりませんでした。** 中心となるLiveKit（サーバー、アプリ用の部品）は、商用利用できるApache License 2.0です[^livekit]。

次の2つは対応済みです。

- **ライセンスの表示画面**：MIT、BSD、Apacheは、アプリを配るときに著作権とライセンスの表示を求めます。アプリの設定画面の「使っているOSSのライセンス」で見られます。
- **RedisとLiveKitの録画サーバーを使わない構成**：録画を自作の録画係に替えたので、どちらも要らなくなりました。LiveKitを自社で2台以上動かすときは、台どうしの連絡にRedisかValkeyが要ります。Redis 8は3つの条件から選ぶ形なので[^redis]、自分で動かすなら、制限のゆるいBSDのValkeyにします。

残りは、次の対応が必要です。

| 時期 | 対応 | 理由 |
|---|---|---|
| 録画を使う前 | **H.264とAACの特許料が必要かを確認する** | 録画はH.264とAACのMP4で保存する。H.264の配信の料金は、2026年の新規契約から変わった[^avc]。業務用の録画が対象になるかは確認できていない。通話中の映像はVP8なので、H.264は使わない |
| 本番に置く前 | **部品の脆弱性を定期的に調べる** | サーバーの部品の版は `requirements.lock` で固定した。勝手に新しくならない代わりに、直された版への入れ替えも自分で行う |

## 売り方を変えるときの注意

いまは、サーバーを自社で運用する前提です（Azureに置く場合を含む）。この場合、下の表の条件は基本的にかかりません。

**サーバー一式を顧客に渡す形（顧客の設備への納品など）にすると、条件が変わります。** 渡すこと自体が「配布」になり、自社で動かすだけなら生じない義務が出るためです。

| 部品 | ライセンス | 渡す場合 |
|---|---|---|
| 録画係が使う映像の部品（PyAV）に入っているx264、x265 | GPL | ソースコードの提供などが必要になる。録画係のプログラムにも条件が及ばないかを、専門家に確認する |
| 同じく、FFmpeg | LGPL 3.0 | ライセンスを添え、利用者が差し替えられる状態にする |
| psycopg（データベース接続） | LGPL 3.0 | ライセンスを添え、利用者が差し替えられる状態にする |
| LiveKitの音声モデル（`livekit-local-inference`） | LiveKit Model License | LiveKit Agentsと組み合わせる場合だけ使える。いまの使い方は条件に合う |

## 名前とロゴ

Apache License 2.0は、LiveKitの名前やロゴを使う権利を与えていません[^livekit]。製品名には使わず、「LiveKitを使用」のような説明にとどめます。LiveKit社の商標の規定は確認できていません。

## 調べた範囲

| 対象 | 数 | 内訳 |
|---|---|---|
| サーバーのPython部品 | 97 | Apache、MIT、BSDなど。例外は、上のPyAVの中の部品、psycopg（3個）、LiveKitの音声モデル、MPL 2.0のcertifi（変更せずに使うので問題になりにくい） |
| アプリのFlutter部品 | 110 | MIT、BSD、Apache。MPL 2.0の2つはLinux用で、スマートフォンのアプリには入らない |
| LiveKitの部品（`livekit_ffi`）に組み込まれたRustの部品 | 46 | MIT、Apache。MPL 2.0の `uniffi_core` だけは、入手先をライセンス画面に載せた。変更せずに使うので、アプリのソースコードを公開する必要はない見込み |
| アプリのAndroid固有の部品 | 116 | Apache、BSD |
| コンテナ | 5 | LiveKit、PostgreSQL、Caddy（自社のVMでは、通信を振り分ける部品 caddy-l4 の入ったもの。どちらもApache）、Azurite、Python |

- インフラを作るTerraformは、OSSではなくBusiness Source License 1.1です。自社のサービスを動かすために使うのは認められています。Terraformと競合する有料の製品に組み込むことは、認められていません。
- **AGPLだけの部品はありません。** AGPLは、サービスとして提供するだけでもソースコードの公開を求める条件です。
- サーバーのPython部品に、公表済みの脆弱性は見つかりませんでした（`pip-audit`）。アプリとコンテナは調べていません。
- コンテナの中のOSの部品は、AGPLの有無だけを調べました。
- iOS固有の部品で、ほかにないのはAppAuth for iOS（サインイン、Apache 2.0）だけです。映像と音声の部品（WebRTC）はAndroidと共通です。ライセンスは検索結果の抜粋で確かめました。ビルドしたiPhone版に入っていた部品（Flutter、WebRTC、livekit_ffi、objective_c）は、どれもライセンス画面に載っています。
- Rustの部品は、Android版のプログラムの中に残っている名前から調べました。名前が残らない部品は見落としている可能性があるので、公開前に、LiveKitの配布元の一覧と照らし合わせてください。

## ライセンスの表示を直すとき

Flutterの部品の分は、アプリを作るたびに自動で集まります。**AndroidとiOS固有の部品の分は自動では集まらない**ので[^native]、`app/licenses/native.txt` に入れてあります。部品を足したときや、LiveKitの版を上げたときは、このファイルを見直します。

映像と音声の部品（WebRTC）の分は、LiveKitのPython用の部品に付いている一覧から作りました。Android用とは作られた版が違うので、公開前に、[Android用の配布元の一覧](https://github.com/webrtc-sdk/android/blob/main/Licenses/WEBRTC.md)と照らし合わせてください。

## ライセンス以外の注意

- **LiveKitの翻訳部品はベータ版です。** 版を上げると動かなくなる可能性があるので、上げる前に通話テストを通します。
- **Geminiに同時に開ける接続の数を、本番の前に引き上げます。** いまの上限は20本で、1つの通話を2本で見積もり、同時に10組までの計算です。超える通話は、サーバーが断ります（通話中の人の訳が抜けるのを防ぐため）。「同時に行う通話の数 × 2」（いつも訳を早く出すなら × 6）で必要な数を見積もり、引き上げを申請します。認められるかどうかで商用化の規模が決まるので、早めにGoogle Cloudの営業窓口に相談します（[規模と台数](hosting.md#geminiに同時に開ける接続)）。
- **LiveKit CloudとGeminiはOSSではなく、有料のサービスです。** 利用規約、障害時の補償、データの扱いは、契約の前に別に確認します。

[^livekit]: [LiveKit: LICENSE](https://github.com/livekit/livekit/blob/master/LICENSE)
[^native]: [flutter_native_oss_licenses（固有の部品の表示を足すための部品の説明）](https://pub.dev/packages/flutter_native_oss_licenses)
[^avc]: [H.264 Streaming Fees: What Changed, Who's Affected, and What It Means](https://www.streamingmedia.com/Articles/ReadArticle.aspx?ArticleID=173935)（検索結果の抜粋で確認）
[^redis]: [Redis: Licenses](https://redis.io/legal/licenses/)（検索結果の抜粋で確認）
