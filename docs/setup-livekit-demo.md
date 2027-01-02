# 証明書なしでデモをする手順（LiveKitもAzure Container Appsで動かす）

LiveKit Cloudの契約も、自社のドメインも、証明書の購入もなしに、Azureだけで通話と翻訳のデモをする手順です。

> **デモ専用です。使うと決めたものではなく、設定は「使わない」になっています。** 商用では[LiveKit Cloud](setup-terraform.md)か[自社のVM](setup-livekit-vm.md)を使います。**実際のAzureでは、まだ試していません。** デモの日より前に、本番と同じ場所と端末で試してください。

## 1. 向いているか確かめる

**会場のネットワークが、外向きの443番だけに限られていると、通話できません。** 映像と音声に7881番（TCP）を使うためです。サインインと配信の一覧までは動きますが、通話がつながりません。そのときは、スマートフォンのモバイル回線かテザリングを使います。

| | このデモの構成 | [LiveKit Cloud](setup-terraform.md) | [自社のVM](setup-livekit-vm.md) |
|---|---|---|---|
| LiveKit Cloudの契約 | 不要 | 要る | 不要 |
| 自社のドメインと証明書 | **不要** | 不要 | 要る |
| 443番だけのネットワーク | **通話できない** | つながる見込み | 通話できる |
| 録画 | **できない** | できる | できる |
| 電波が悪いとき | 遅れが増えやすい（TCPだけのため。[測定](production.md#tcpだけで品質は足りるか)） | UDPも使える | UDPも使える |
| LiveKitの公式の対象 | 対象外 | 対象 | 対象 |

翻訳、字幕の履歴、[AIに聞く](work-assistant.md)は、同じように使えます。アプリも作り直しません。

### 証明書が要らない理由

Container Appsには、Azureが `〜.japaneast.azurecontainerapps.io` という名前と、その証明書を付けます。HTTPSはAzureの入り口が受け持ちます。

```mermaid
flowchart LR
  P[スマホ・PC] -->|サインイン、一覧 443| A[API]
  P -->|通話の開始 443| L
  P -->|映像と音声 TCP 7881| L
  subgraph app[アプリ「livekit」]
    L[LiveKit] <--> T[翻訳エージェント]
  end
  A --> L
  T <--> G[Gemini]
```

- 映像と音声は、通話の部品（WebRTC）が自分で暗号化します。証明書は要りません。
- 翻訳エージェントは、LiveKitと同じアプリの中に入れます。外に出ずにつながります。

### 費用

いつもの構成（[最大 約$150/月](setup-terraform.md#費用)）に、LiveKitの分の約$39/月が加わり、**つけたままで最大 約$190/月**です。1日あたり約$6です。Geminiと[AIに聞く](#aiに聞くの準備)の料金、通信量は別です。デモが終わったら[片付けます](#5-終わったら片付ける)。

## 2. 作る

Azure Cloud Shellで行います。**`main` は変えません。** デモの間だけの設定なので、手元のファイルだけを直して反映します。

### AIに聞くの準備

AIに聞くは、本物のAI（AzureのGPT-6 Luna）と、Azureの声を使う設定にしてあります。**AIは、下の手順1の `infra/setup` の `terraform apply` で、いっしょに置かれます。** 別に申し込むものや、登録する鍵はありません。先に、次の2つを確かめます。

1. **Azureの契約が、従量課金などの有料のものか。** 無料試用、学生向け、Visual Studioの特典などの契約には、[このAIの割り当てがありません](https://learn.microsoft.com/en-us/azure/foundry/openai/quotas-limits)。次のコマンドで `Tier 1` から `Tier 6` のどれかが出れば使えます。エラーになるときは、そのまま進み、手順1の結果で確かめます。

   ```sh
   az rest --method get --query "value[0].properties.currentTierName" --output tsv \
     --url "https://management.azure.com/subscriptions/$(az account show --query id --output tsv)/providers/Microsoft.CognitiveServices/quotaTiers?api-version=2025-10-01-preview"
   ```

2. **操作する人が、サブスクリプションの所有者か。** AIを使う許可も、ここで配るためです。

手順1の `terraform apply` では、`azurerm_cognitive_account`（1つ）、`azurerm_cognitive_deployment`（2つ）、`azurerm_role_assignment.ai`（4つ）が加わります。置くだけなら費用はかからず、使った分だけかかります。1回の質問は、文字なら0.1円未満、声で聞いて読み上げると約0.4円の見込みです（10秒の質問と100文字の答えの場合）。

**写すのは、自分たちで用意した物だけにします。** 顧客の現場や書類を写すのは、[Microsoftへの確認](work-assistant-study.md#4-microsoftに確かめること)が済んでからです。画像はアジア太平洋の国のどこかで処理され、不正利用の疑いがあるものは保存されることがあります。

**AIを置けないとき**（`InsufficientQuota` や `quota` と出るとき）は、AIなしに戻します。`infra/setup` で次の1行目を実行して `terraform apply` をやり直し、その後、`infra/app` の設定を、決まった答えを返すテスト用に替えます。

```sh
sed -i 's/^azure_ai = true/azure_ai = false/' terraform.tfvars
sed -i 's/^\(assist_[a-z]* = \)"azure"/\1"fake"/' ../app/settings.auto.tfvars
```

### 手順

1. **この資料と同じ版のZIPを開いたフォルダで、最初の準備をします。** AIもここで置かれます。
   - 初めて作る場合：[Terraformの手順](setup-terraform.md#2-最初の準備1回だけ)の2章の1と2だけを行います。3と4（LiveKit Cloudの値）は要りません。本物の翻訳を使うなら、[4章](setup-terraform.md#4-本物の翻訳に切り替える)のGoogle Cloudの準備も行います。
   - [課金をなくした後](setup-terraform.md#7-課金をなくす)の場合：同じ章の「再開するとき」の最初の操作（[4章](setup-terraform.md#4-本物の翻訳に切り替える)の1と3）だけを行います。
2. **自動の反映を止めます。** GitHubの「Actions」→「Azureへの反映」→「…」→「Disable workflow」です。動いたままだと、`main` が変わったときに、いつもの構成に戻ります。
3. **同じフォルダで、デモの設定を有効にします。** 最後に `livekit_demo = true` とだけ出れば、書き換わっています。

   ```sh
   sed -i 's/^# livekit_demo = true/livekit_demo = true/' infra/app/settings.auto.tfvars
   grep '^livekit_demo' infra/app/settings.auto.tfvars
   ```

   `livekit_cloud` の値は、残っていても使われません。Google Cloudを用意していないときは、`translation_engine` を `"fake"`（決まった文を返すテスト用の翻訳）にします。
4. **何が変わるかを見てから、反映します。**

   ```sh
   export STATE_STORAGE_ACCOUNT=examplestate   # 最初の準備で決めた名前
   PLAN_ONLY=true IMAGE_TAG=$(date +%Y%m%d%H%M) ci/deploy.sh   # 見るだけ
   IMAGE_TAG=$(date +%Y%m%d%H%M) ci/deploy.sh                  # 反映する
   ```

   いつもの構成が動いているときは、翻訳エージェントが別のアプリに移るので、「削除される」と出て止まります。**`azurerm_container_app.agent` だけなら、意図したとおりです。** 2行目の先頭に `ALLOW_DESTROY=true` を付けて、もう一度動かします。

最後に出る「接続先」のURLを、アプリの「クラウド」に入れます。サインインのコードの見方は[Terraformの手順](setup-terraform.md#3-反映する)にあります。

## 3. 動いているか確かめる

1. **2つの入り口が開いているかを見ます。** Cloud Shellで実行し、`OK` と `7881番も届く` が出れば開いています。

   ```sh
   HOST=$(az containerapp show --resource-group remote-assist --name livekit --query properties.configuration.ingress.fqdn --output tsv)
   curl "https://$HOST/"; echo
   timeout 5 bash -c "</dev/tcp/$HOST/7881" && echo "7881番も届く"
   ```

2. **2台で通話します。** 1台はモバイル回線にします。映像が映り、話すと訳が返れば成功です。
3. **AIに聞くを試します。** アプリを開き直し、最初の画面の「AIに聞く」で、銘板などを撮って聞きます。「画像は見ていません」と答えたら、テスト用のAIのままです。声での質問と読み上げ、通話中に支援者が聞くところも試します。
4. **デモの会場のネットワークで、30分続けて通話します。** 会場に行けないときは、モバイル回線を使う用意をしておきます。
5. **デモの直前にも1回通話します。** AIの答えも1回確かめます。

## 4. 使うときの注意

- **同時に通話できるのは5組までです。** 1つで動かす翻訳エージェントの能力で決まります。手元で測ると、3組でLiveKitが使ったのは0.13コア、メモリ0.14GBでした。割り当ては0.5コア、1GBなので、5組でも足りる計算です。
- **デモの間は、反映しないでください。** LiveKitが新しい版に替わり、続いている通話が切れます。
- **Azureの都合で、LiveKitが動く場所が移ることがあります。** 時期は選べません。手元でLiveKitと翻訳エージェントを止め、5秒後に動かし直すと、声は約11秒で戻り、翻訳も再開しました。その間に話したことは、訳されないことがあります。
- **台数は増やせません。** 2つにすると、同じ通話の2人が別々のLiveKitに分かれます。

### うまくいかないとき

| 症状 | 見るところ |
|---|---|
| 一覧は見えるのに、通話がつながらない | 7881番（TCP）が通らないネットワーク。モバイル回線に替えて試す |
| 反映で「livekit の新しい版が動き出しません」と出る | 下のコマンドで、2つのコンテナの記録を見る。`livekit` に何も出ないときは、Docker HubからLiveKitを取り込めていないことがあるので、少し待って反映し直す |
| 訳が出ない | `agent` の記録。`registered worker` があれば、LiveKitにはつながっている |
| 反映で「AzureのAIを使うには、infra/setup の azure_ai を true に…」と出る | 手順1の `infra/setup` の `terraform apply` が済んでいないか、古いZIPで行った。この資料と同じ版のZIPで、もう一度行う |
| 「AIに聞く」が最初の画面に出ない | アプリを開き直す。出なければ、`infra/app/settings.auto.tfvars` の `assist_engine` が `"off"` でないかを見る |
| AIが答えられない | 下のコマンドの `--name livekit --container agent` を `--name api` に替えて、理由の符号を見る。`403` は、許可が行き渡るまで数分待つ。ほかの符号は[AIに聞く](work-assistant.md#azureのaiを使う)にある |
| 反映で「録画を使えません」と出る | `settings.auto.tfvars` の `recording` に `#` を付ける。前に録画を使っていたなら、保存先を消さないように、このデモの構成は使わない |

```sh
az containerapp logs show --resource-group remote-assist --name livekit --container livekit --tail 50
az containerapp logs show --resource-group remote-assist --name livekit --container agent --tail 50
```

アプリの表示ごとの原因は、[うまくいかないとき](troubleshooting.md)にあります。

## 5. 終わったら片付ける

- **もう使わないとき**：[課金をなくす](setup-terraform.md#7-課金をなくす)の手順で消します。`agent` の行の代わりに、次の2行を実行します。

  ```sh
  az containerapp delete --resource-group remote-assist --name livekit --yes
  az deployment group delete --resource-group remote-assist --name livekit-demo
  ```

- **いつもの構成に戻すとき**：手元の `settings.auto.tfvars` の `livekit_demo` に `#` を付け、`ALLOW_DESTROY=true` を付けて反映します。`livekit_cloud` に、つなぐ先の値が要ります。止めた「Azureへの反映」も「Enable workflow」で戻します。
- **AIに聞くのために置いたAI**：残しておいても、使わなければ費用はかかりません。消すなら、`infra/setup/terraform.tfvars` の `azure_ai` を `false`、`infra/app/settings.auto.tfvars` の `assist_engine` と `assist_voice` を `"off"` にして、両方を反映します。
- **しばらく止めておくとき**：`running = false` にして反映します。LiveKitも止まります。

## 6. 確かめたこと、まだのこと

2026年12月31日に、Terraformが作る設定をそのまま使い、Container Appsと同じ通信の制限（UDPは通さず、外からは通話の開始と7881番だけ）を手元に作って試しました。翻訳はテスト用です。

- 通話と翻訳のテスト12件に合格（録画のテストは除く）
- ブラウザ版のアプリで、通話、訳、圏外から戻る動き。映像と音声は、すべて7881番のTCPを通った
- AndroidとiPhoneのアプリ（GitHubの仮想端末）で、配信、見る、圏外から戻る動き。端末の映像と音声は、すべてTCPを通った。iPhoneの配信は、試験用のMacが混んでいた1回目に「接続できませんでした」と出て、2回目に通った
- AIに聞く（テスト用のAI）の、通話中の質問と答え（2027年1月2日）
- 通話の開始の接続が15秒ごとに切られても、声は途切れず、訳もすべて届いた。Azureの入り口には[240秒の時間切れ](https://learn.microsoft.com/en-us/azure/container-apps/ingress-overview)があるので、通話の接続も切られる場合に備えて試した

**まだのこと**：実際のAzureでの反映と通話、本物のGeminiやAzureのAIとの組み合わせ、スマートフォンの実機、モバイル回線での30分の通話。

しくみは[`infra/app/demo.tf`](../infra/app/demo.tf)にあります。Terraformの部品（azurerm）が、Container Appsの[2つ目のTCPポート](https://learn.microsoft.com/en-us/azure/container-apps/ingress-overview#additional-tcp-ports)にまだ対応していないので、LiveKitのアプリだけはAzureのテンプレート（ARM）で作ります。
