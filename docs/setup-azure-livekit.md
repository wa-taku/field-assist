# LiveKitと録画サーバーをAzure東日本で動かす手順

録画を使うときの構成です。[Terraform](setup-terraform.md#6-録画を使うとき)でAzureに作った場合は、この手順の「作る」「サーバーをつなぐ」の代わりに、そちらを使います。

**LiveKit Cloudにつないでいる間は、録画できません。** 録画中の一時ファイルが、国外の録画サーバーに置かれる可能性があるためです。録画を使わない間は、LiveKit Cloudのままで構いません。

この手順で、次のものが東日本に作られます。設定ファイルは [`server/livekit/`](../server/livekit/) にあります。

| 作るもの | 役割 |
|---|---|
| 仮想マシン（4コア） | LiveKitと録画サーバーを動かす。録画中の一時ファイルは、このディスクにだけ置かれる |
| ストレージアカウント | 録画の保存先。録画専用 |
| IPアドレス、ネットワーク | 開けるのは、下の表のポートだけ |

**費用：** 仮想マシンは動かしている間ずっとかかり、約$0.25/時、つけたままなら約$181/月です。ディスクとIPアドレスに、止めている間も約$8/月かかります。通信量と録画の保存は別です（[Azureの価格API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices)で2026-12-27に確認した、東日本の単価による）。作る前に [Azureの料金計算ツール](https://azure.microsoft.com/pricing/calculator/) で確認してください。

> この手順は、同じ設定をPCの中で動かして、録画・再生・削除まで確認しています。実際のAzureではまだ試していません。

## 1. 用意するもの

- Azureのサブスクリプション（リソースを作れる権限）
- **自社のドメインのホスト名**（例：`livekit.example.co.jp`）。DNSの設定を変えられること

Azureが付ける名前（`〜.japaneast.cloudapp.azure.com`）だけでも動きますが、多くの利用者が同じドメインを使うため、[証明書の発行数の上限に当たって、接続できないことがあります](https://community.letsencrypt.org/t/rate-limit-issue-with-cloudapp-azure-com/217156)。

## 2. 作る

1. GitHubでこのブランチを開き、「Code」→「Download ZIP」で保存します。
2. [Azure Cloud Shell](https://shell.azure.com/) を開いてBashを選び、「ファイルの管理」→「アップロード」でZIPを送ります。
3. 名前を決めて実行します。`DNS_LABEL` は東日本の中で、`STORAGE` はAzure全体で、ほかと重ならない名前にします。

   ```sh
   unzip remote-assist-translator-*.zip && cd remote-assist-translator-*/server/livekit

   DOMAIN=livekit.example.co.jp   # 自社のホスト名。使わないなら空にする
   DNS_LABEL=example-livekit      # 小文字、数字、ハイフン
   STORAGE=examplerecordings      # 小文字と数字で3〜24文字
   SECRET=$(openssl rand -hex 32)
   ssh-keygen -q -t rsa -b 4096 -N '' -f ~/.ssh/livekit

   az group create --name remote-assist --location japaneast
   az deployment group create --resource-group remote-assist --template-file main.bicep \
     --parameters domain="$DOMAIN" dnsLabel="$DNS_LABEL" storageAccountName="$STORAGE" \
       livekitApiSecret="$SECRET" adminPublicKey="$(cat ~/.ssh/livekit.pub)" \
     --query properties.outputs
   ```

4. 自社のドメインを使う場合は、表示された `publicHost` に向けるCNAMEレコードを、DNSに加えます。
5. 数分待ってから確かめます。`OK` と出れば動いています。自社のドメインを使わない場合は、`publicHost` の名前で確かめます。

   ```sh
   curl https://livekit.example.co.jp/
   ```

## 3. サーバーをつなぐ

**APIをAzureに置いている場合**は、下の表の `LIVEKIT_` で始まる3つを `server/azure/.env` に入れ、`RECORDING_STORAGE_ACCOUNT` に `storageAccount` の値を入れて、[動かす手順](setup-azure-api.md#4-テスト用の翻訳で動かす)のコマンドをもう一度実行します。ストレージのキーは自動で読み取るので、入れる必要はありません。

**APIをPCで動かしている場合**は、`server/.env` から `COMPOSE_PROFILES` と `HOST_IP` を消し、表の値をすべて入れて起動し直します。

秘密の値とキーは、チャットやメールで送らないでください。

| 項目 | 値 |
|---|---|
| `LIVEKIT_URL` | 表示された `livekitUrl` |
| `LIVEKIT_API_KEY` | 表示された `livekitApiKey` |
| `LIVEKIT_API_SECRET` | `echo $SECRET` で出る値 |
| `AZURE_STORAGE_ACCOUNT` | 表示された `storageAccount` |
| `AZURE_STORAGE_KEY` | 下のコマンドで出る値 |

```sh
az storage account keys list --resource-group remote-assist --account-name $STORAGE --query '[0].value' --output tsv
```

アプリの設定で「録画を残す」が選べるようになります。1回録画し、履歴から再生できることを確かめてください。

## 4. 使わない間は止める

試している間は、使うときだけ動かすと費用を抑えられます。ディスク、IPアドレス、保存した録画の費用は、止めてもかかります。

```sh
az vm deallocate --resource-group remote-assist --name livekit   # 止める
az vm start --resource-group remote-assist --name livekit        # 動かす
```

止めると、続いている通話と録画は途切れます。`az group delete` は、**保存した録画もすべて消える**ので注意してください。

## 運用で知っておくこと

| 向き | ポート | 用途 |
|---|---|---|
| 受信 | 443/TCP、80/TCP | 接続の開始（HTTPS/WSS）。80は証明書の取得に使う |
| 受信 | 7882/UDP | 映像と音声 |
| 受信 | 7881/TCP | UDPが通らない回線での、映像と音声 |

- **443番しか通さない社内ネットワークからは、映像と音声がつながりません。** 必要になったら、TURNという中継を加えます。
- 仮想マシンは1台です。壊れたり更新で再起動したりすると、その間は通話できません。
- 1台で何組まで同時に通話・録画できるかは、まだ測っていません。
- 録画は、開始までに数秒かかることがあります。その前に終わったごく短い通話は、録画が残りません。
- SSHのポートは開けていません。中の様子は、次のように見ます。

  ```sh
  az vm run-command invoke --resource-group remote-assist --name livekit --command-id RunShellScript \
    --scripts 'docker compose --project-directory /opt/livekit ps; docker compose --project-directory /opt/livekit logs --tail 50' \
    --query 'value[0].message' --output tsv
  ```

- 設定ファイルは、仮想マシンを作るときに一度だけ書き込まれます。後から変えるときは、仮想マシンの中の `/opt/livekit/` を直します。たとえばAPIをインターネットに公開した後、LiveKitからの通知の送り先を入れるには、次のようにします。通知がなくても、APIが2秒ごとに様子を見に行くので動きます。

  ```sh
  az vm run-command invoke --resource-group remote-assist --name livekit --command-id RunShellScript \
    --scripts "sed -i 's|^WEBHOOK_URL=.*|WEBHOOK_URL=https://api.example.co.jp/v1/livekit/webhook|' /opt/livekit/.env && docker compose --project-directory /opt/livekit up --detach"
  ```
