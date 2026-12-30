# LiveKitを自社のVMで動かす手順（LiveKit Cloudを契約しない場合）

映像と音声の中継を、LiveKit Cloudの代わりに、自社のVM（仮想マシン）で動かす手順です。会社でLiveKit Cloudを契約できないときや、中継も国内の自社サーバーに限りたいときに使います。

- **契約も利用料も要りません。** LiveKitのサーバーは、商用でも使えるオープンソースです（[OSSの確認](commercial-use.md)）。かかるのはVMの費用だけです。
- **アプリは作り直しません。** どのLiveKitにつなぐかは、通話を始めるときにサーバーがアプリへ伝えます。
- **使える機能は同じです。** 翻訳、字幕、録画、AIに聞く機能は、LiveKitの置き場所に関係なく動きます。
- **443番しか通さない社内ネットワークからも通話できます。** ほかのポートが使えないときは、映像と音声も443番で中継します（[しくみ](#443番だけで通話できるしくみ)）。

> **VMは1台です。** 故障や再起動の間は、すべての通話が止まります。試験には使えます。商用で使う前に足すものは[7章](#7-商用で使う前に)にあります。

**確かめたこと**（2026年12月30日。この手順と同じ設定を1台のLinuxの中で動かし、テスト用の翻訳とテスト用の証明書で実施）

- 制限のない回線と、443番（TCP）しか通さないネットワークの両方で、通話と翻訳のテスト12件に合格（録画のテストは除く）
- 443番しか通さないネットワークの中で、このアプリのブラウザ版どうしが通話でき、映像と訳が出た
- 443番の中継だけを使う音声の通話を13分続けた。途中で443番の受け口（Caddy）を再起動したときに0.4秒途切れたほかは、途切れなし（テスト用のプログラムで測定）

**まだ試していないこと**：実際のAzureのVM、本物の証明書、スマートフォンからの接続。

## 1. どちらの方法で作るか

| | **A. AzureにTerraformで作る** | **B. 用意されたVMに手で入れる** |
|---|---|---|
| 向いている場合 | このサービスのサーバーをAzureに置く | 会社が用意したVMや、Azure以外のクラウドを使う |
| VMとネットワーク | 自動で作る | 自分で用意し、ポートを開ける |
| 秘密の値 | 自動で作り、Key Vaultに置く | 自分で作り、VMとサーバーの両方に入れる |
| 進む章 | [2章](#2-用意するもの) → [3章](#3-a-azureにterraformで作る) → [5章](#5-動いているか確かめる) | [2章](#2-用意するもの) → [4章](#4-b-用意されたvmに手で入れる) → [5章](#5-動いているか確かめる) |

どちらも、動かすもの（[`server/livekit/`](../server/livekit/)）は同じです。迷ったらAをお勧めします。

同じWi-Fiの中で試すだけなら、VMは要りません。LiveKitもPCの中で動きます（[手元のPCで動かして試す](trial.md)）。

## 2. 用意するもの

**ホスト名**：自社のドメインの名前を1つ決めます（例：`livekit.example.co.jp`）。顧客に通信の許可を頼むのも、この名前です。Aでは、Azureが付ける名前（`〜.japaneast.cloudapp.azure.com`）だけでも作れますが、その名前で証明書を取れるかは確かめていません。

**メールアドレス**：証明書の登録に使います。証明書は、認証局のZeroSSLから自動で取得し、更新も自動です。**このメールアドレスとホスト名は、ZeroSSLに伝わります。** 個人のものではなく、担当の部署のものにしてください。ZeroSSLへの申し込みは要りません。[自動で取得する90日の証明書は、無料です](https://zerossl.com/pricing)。

> **自社のドメインにCAAレコードがあるときは、`sectigo.com` を足します。** 証明書を出してよい認証局を決めるDNSの設定です。あるのに `sectigo.com` が入っていないと、[証明書を取れません](https://help.zerossl.com/hc/en-us/articles/360060119753)。`nslookup -type=CAA example.co.jp` で確かめられます。

**開けるポート**：インターネットからVMへの、次の通信を許可します。Aでは自動で開きます。

| ポート | 用途 |
|---|---|
| 443/TCP | 通話の開始（HTTPS/WSS）と、ほかのポートが通らない回線での、映像と音声の中継 |
| 80/TCP | 証明書の取得と更新 |
| 7882/UDP | 映像と音声 |
| 7881/TCP | UDPが通らない回線での、映像と音声 |

**利用者の側のネットワークで要るのは、443/TCPだけです。** 通信先を限っている顧客には、APIのホスト名と、このホスト名の2つの許可を頼みます。録画を再生するなら、保存先（`〜.blob.core.windows.net`）も加えます。7882/UDPも通ると、回線が悪いときの映像と音声が途切れにくくなります。

**VMの大きさ**：2コア、メモリ4GB以上、Ubuntu 24.04。手元の測定では1組あたり約0.03〜0.04コアだったので、2コアで30組ほどが目安です。両方の端末が443番の中継を使う通話は約0.07コアで、15組ほどに減ります。VMでは測っていません。

**費用**：Aの初めの設定（2コア、メモリ8GB）で、つけたままなら約$96/月です。通信量は別です。サーバーの費用（[最大 約$150/月](setup-terraform.md#費用)）と合わせると、最大で約$250/月になります。

| 項目 | 単価（東日本） | 1か月 |
|---|---|---|
| VM（Standard_D2s_v5） | $0.124/時 | 約$90 |
| ディスク（32GB）と固定のIPアドレス | − | 約$6。VMを止めている間もかかる |

[Azureの価格API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices)で2026-12-30に確認しました（米ドル、税別）。

## 3. A. AzureにTerraformで作る

サーバーをAzureに作る手順（[setup-terraform.md](setup-terraform.md)）の一部を、次のように変えます。

- **これから初めてサーバーを作る場合**：1章の「LiveKit Cloudのプロジェクト」は要りません。2章は1と2だけを行い、**3と4（LiveKit Cloudの値を入れる所）を飛ばして**、下の手順に進みます。
- **LiveKit Cloudから替える場合**：下の手順だけを行います。[課金をなくした後](setup-terraform.md#7-課金をなくす)なら、先に同じ章の「再開するとき」に従います。**切り替わるときに続いている通話は途切れる**ので、使っていない時間に行います。

1. **管理用のSSH鍵を作ります。** SSHのポートは開けませんが、VMを作るのに必要です。Azure Cloud Shellで実行し、最後に出た `ssh-rsa` から始まる1行を控えます。

   ```sh
   mkdir -p ~/.ssh && ssh-keygen -t rsa -b 4096 -N "" -f ~/.ssh/livekit
   cat ~/.ssh/livekit.pub
   ```

2. **Azureでの名前（`dns_label`）を決めます。** 小文字、数字、ハイフンで、東日本の中でほかの人と重ならないものにします（例：`example-livekit`）。

3. **DNSにCNAMEレコードを加えます。** 自社のホスト名を使う場合だけです。VMが動く前に済ませると、証明書が最初から取れます。

   | 種類 | 名前 | 値 |
   |---|---|---|
   | CNAME | `livekit.example.co.jp` | `example-livekit.japaneast.cloudapp.azure.com` |

4. **設定を入れます。** [`infra/app/settings.auto.tfvars`](../infra/app/settings.auto.tfvars) の `livekit_server` の `#` を外して値を入れ、`livekit_cloud` の4行を消します。`domain` は、自社のホスト名を使わないなら行ごと消します。

   ```hcl
   livekit_server = {
     dns_label        = "example-livekit"
     admin_public_key = "ssh-rsa AAAA..."
     cert_email       = "infra@example.co.jp"
     domain           = "livekit.example.co.jp"
   }
   ```

   SSHの公開鍵は、公開しても安全な値です。`~/.ssh/livekit`（`.pub` が付かない方）は秘密の値なので、ここには書きません。

5. **反映します。** `main` に入れて[CI/CD](ci-cd.md)で反映するか、[Cloud Shellから反映](setup-terraform.md#3-反映する)します。VMとネットワークで10個が増えます。

LiveKitの秘密の値は、[最初の準備](setup-terraform.md#2-最初の準備1回だけ)のときに作ったものを、VMが自分で読みます。VMは最初の起動で必要なものを入れるので、反映が終わってからも数分待ちます。その後、[5章](#5-動いているか確かめる)に進みます。

## 4. B. 用意されたVMに手で入れる

Ubuntu 24.04で、固定のグローバルIPアドレスを持つVMを前提にします。先に、[2章](#2-用意するもの)のポートを開け、DNSのAレコードでホスト名をVMのIPアドレスに向けておきます。

1. **ファイルをVMに送ります。** このリポジトリのフォルダで実行します。

   ```sh
   scp server/livekit/compose.yaml server/livekit/Caddyfile （ユーザー名）@livekit.example.co.jp:
   ```

2. **VMにログインし、必要なものを入れます。**

   ```sh
   sudo apt-get update && sudo apt-get install -y docker.io docker-compose-v2
   sudo mkdir -p /opt/livekit && sudo mv compose.yaml Caddyfile /opt/livekit/
   ```

3. **設定を書きます。** 初めの3行を自社の値に直してから実行します。秘密の値は、その場で作られます。

   ```sh
   DOMAIN=livekit.example.co.jp
   PUBLIC_IP=203.0.113.10          # VMのグローバルIPアドレス
   CERT_EMAIL=infra@example.co.jp  # 証明書の登録に使う
   sudo install -m 600 /dev/null /opt/livekit/.env
   sudo tee /opt/livekit/.env >/dev/null <<EOF
   DOMAIN=$DOMAIN
   PUBLIC_IP=$PUBLIC_IP
   PRIVATE_IP=$(ip route get 1.1.1.1 | sed -n 's/.* src \([^ ]*\).*/\1/p')
   CERT_EMAIL=$CERT_EMAIL
   LIVEKIT_API_KEY=assist
   LIVEKIT_API_SECRET=$(openssl rand -hex 32)
   WEBHOOK_URL=
   EOF
   ```

   `PRIVATE_IP` には、VMのネットワークカードに付いたIPアドレスが自動で入ります。グローバルIPアドレスが直接付いているVMでは、`PUBLIC_IP` と同じ値になります。

   `WEBHOOK_URL` は、サーバーをAzureに置くときだけ入れます。値は `https://（APIのホスト名）/v1/livekit/webhook` です。入退室がすぐに伝わるようになりますが、空でも動きます。後から入れたときは、4をもう一度実行します。

4. **動かします。** VMを再起動しても、自動で動き出します。

   ```sh
   cd /opt/livekit && sudo docker compose up --detach
   ```

5. **秘密の値を控えます。** 次の手順で使います。チャットやメールには貼らないでください。

   ```sh
   sudo sed -n 's/^LIVEKIT_API_SECRET=//p' /opt/livekit/.env
   ```

6. **サーバーをこのLiveKitにつなぎます。**

   | サーバーの置き場所 | すること |
   |---|---|
   | Azure | [setup-terraform.md の2章](setup-terraform.md#2-最初の準備1回だけ)の3で、控えた値をKey Vaultの `livekit-api-secret` に入れる。その後、`settings.auto.tfvars` の `livekit_cloud` を下の値に直して反映する |
   | 手元のPC | `server/.env` の `COMPOSE_PROFILES`、`HOST_IP`、`LIVEKIT_API_SECRET` の3行を消し、`LIVEKIT_URL`、`LIVEKIT_API_KEY`、`LIVEKIT_API_SECRET` を入れる。その後、`docker compose up` で起動し直す |

   ```hcl
   livekit_cloud = { # LiveKit Cloudでなくても、外のLiveKitならこの名前のまま使う
     url     = "wss://livekit.example.co.jp"
     api_key = "assist"
   }
   ```

## 5. 動いているか確かめる

1. **LiveKitの返事と、証明書の元を見ます。** `OK` と、`USERTrust` の入った行が出れば、証明書も含めて動いています。

   ```sh
   curl https://livekit.example.co.jp/; echo
   openssl s_client -connect livekit.example.co.jp:443 -servername livekit.example.co.jp -showcerts </dev/null 2>/dev/null | grep USERTrust
   ```

2. **2台で通話します。** 1台はモバイル回線にします。映像が映り、話すと訳が返れば、翻訳エージェントもつながっています。
3. **30分続けて通話します。** 途中で切れないことを確かめます。
4. **443番だけで通話できることを確かめます。** 映像と音声のポートを一時的に閉じて、2の通話をもう一度行います。**スマートフォンのアプリで行ってください。** 中継の証明書の扱いが、ブラウザとは違うためです。

   Aでは、Cloud Shellで次を実行して閉じます。通話できたら、`Deny` を `Allow` に変えてもう一度実行し、元に戻します。

   ```sh
   for rule in media-udp media-tcp; do
     az network nsg rule update --resource-group remote-assist --nsg-name livekit --name $rule --access Deny --output none
   done
   ```

   Bでは、2章でポートを開けた場所で、7882/UDPと7881/TCPを閉じ、終わったら開けます。
5. **使ってもらう予定の会社のネットワークからも、30分通話します。**

### 443番だけで通話できるしくみ

アプリは、7882/UDP、7881/TCP、443番の中継（TURN）のうち、つながったものをこの順に優先して使います。利用者が選ぶ必要はありません。

```mermaid
flowchart LR
  A[スマホ・PC] -->|7882/UDP か 7881/TCP| L[LiveKit]
  A -->|443/TCP| C[Caddy]
  C -->|通話の開始| L
  C -->|映像と音声の中継| T[LiveKitの中のTURN]
  T --> L
```

- **ホスト名、IPアドレス、証明書は1つずつで足ります。** 443番で受けたCaddyが暗号をほどき、中身を見て、通話の開始と中継に分けます。
- **証明書は、Let's EncryptではなくZeroSSLのものを使います。** スマートフォンのアプリの通話の部品（WebRTC）は、信頼する認証局の一覧を自分で持っています。[Let's Encryptはその一覧にない](https://github.com/livekit/rust-sdks/issues/1872)ので、中継につながりません。ZeroSSLの証明書は、[元が一覧にあるUSERTrust](https://zerossl.com/p/ssl-in-late-2026)です。`server/livekit/Caddyfile` の認証局は、変えないでください。
- **つながらないおそれが残るネットワークが2つあります。** HTTPSの中身を検査する会社と、決まったプロキシを通さないと外に出られない会社です。検査の対象から外すか、直接の通信を許可してもらう相談が要ります。

## 6. 動かし続ける

### 様子を見る、止める

| したいこと | A（Cloud Shellで実行） | B（VMの中で実行） |
|---|---|---|
| 止める（続いている通話は途切れる） | `az vm deallocate --resource-group remote-assist --name livekit` | `cd /opt/livekit && sudo docker compose stop` |
| 動かす | `az vm start --resource-group remote-assist --name livekit` | `cd /opt/livekit && sudo docker compose start` |
| 記録を見る | 下のコマンド | `cd /opt/livekit && sudo docker compose logs --tail 50` |

```sh
az vm run-command invoke --resource-group remote-assist --name livekit --command-id RunShellScript \
  --scripts 'docker compose --project-directory /opt/livekit ps; docker compose --project-directory /opt/livekit logs --tail 50' \
  --query 'value[0].message' --output tsv
```

LiveKitが異常終了したときは、自動で起動し直します。

### OSを更新する

Ubuntuは、安全のための更新を[自動で入れます](https://documentation.ubuntu.com/server/how-to/software/automatic-updates/)。再起動が要るものは、再起動するまで効きません。**月に1回、通話のない時間に再起動します。** 数分で戻り、設定はそのまま残ります。

- A：`az vm restart --resource-group remote-assist --name livekit`
- B：`sudo reboot`

### LiveKitの版を上げる

`server/livekit/compose.yaml` の `livekit/livekit-server:` の後ろの番号を直します。HTTPSと443番の振り分けを受け持つ `livekit/caddyl4:` も、同じように上げます。**続いている通話は途切れます。** 上げる前に、手元で[通話のテスト](../server/tests/test_call.py)を通し、上げた後は[443番だけでの通話](#5-動いているか確かめる)をもう一度確かめてください。

- **B**：直したファイルをVMに送って `/opt/livekit/` に置き、`cd /opt/livekit && sudo docker compose up --detach` を実行します。
- **A**：VMの中の設定は最初に1回だけ書き込まれるので、VMを作り直します。`main` の最新版のZIPをCloud Shellで開き、そのフォルダで実行します。

  ```sh
  export STATE_STORAGE_ACCOUNT=examplestate   # 最初の準備で決めた名前
  export ARM_SUBSCRIPTION_ID=$(az account show --query id --output tsv)
  export TF_VAR_state_storage_account=$STATE_STORAGE_ACCOUNT
  export TF_VAR_image_tag=$(az containerapp show --resource-group remote-assist --name api \
    --query 'properties.template.containers[0].image' --output tsv | cut -d: -f2)
  terraform -chdir=infra/app init -backend-config="storage_account_name=$STATE_STORAGE_ACCOUNT"
  terraform -chdir=infra/app apply -replace='module.livekit[0].azurerm_linux_virtual_machine.main'
  ```

  作り直すのがVMの1つだけであることを確かめて、`yes` と答えます。証明書も取り直すので、短い間に何度も作り直さないでください。認証局に断られるおそれがあります。

### うまくいかないとき

| 症状 | 見るところ |
|---|---|
| 反映で `DnsRecordInUse` と出る | `dns_label` がほかの人と重なっている。別の名前にし、CNAMEの向き先も直す |
| 反映で `QuotaExceeded` と出る | 使えるコア数の上限。`az vm list-usage --location japaneast --output table` で確かめ、[引き上げを申請](https://learn.microsoft.com/en-us/azure/azure-resource-manager/troubleshooting/error-resource-quota)する |
| 反映で `SkuNotAvailable` と出る | その大きさのVMに空きがない。`livekit_server` に `vm_size = "Standard_D2as_v5"` を加えて、別の種類にする |
| `curl` で証明書のエラーが出る、つながらない | DNSがVMのIPアドレスを向いているか（`nslookup livekit.example.co.jp`）、80番と443番が開いているか、CAAレコードに `sectigo.com` があるか。記録の `caddy` の行に理由が出る |
| `curl` は `OK` なのに、通話を始められない | サーバーに入れたURL、APIキー、秘密の値がVMと同じか。秘密の値を直した後は、サーバーに伝わるまで30分ほどかかることがある |
| 通話は始まるが、映像と音声が届かない | VMの側で、[2章](#2-用意するもの)のポートがすべて開いているか。Bでは、`/opt/livekit/.env` の `PUBLIC_IP` がグローバルIPアドレス、`PRIVATE_IP` がVMのネットワークカードのIPアドレスか |
| 443番だけのネットワークで、ブラウザはつながるのに、アプリだけがつながらない | 証明書の元が `USERTrust` か（[5章](#5-動いているか確かめる)の1）。記録の `caddy` の行に `unknown certificate authority` と出ていれば、証明書が原因 |
| 443番だけのネットワークで、ブラウザもつながらない | その会社が、HTTPSの中身を検査しているか、プロキシを必ず通すようにしていないか |
| 社内の端末からだけつながらない（社内に置いたVM） | 社内のDNSで、ホスト名をVMの社内のIPアドレスに向ける |

アプリの表示ごとの原因は、[うまくいかないとき](troubleshooting.md)にあります。

### やめるとき

- **A**：`settings.auto.tfvars` の `livekit_server` を消し、`livekit_cloud` に次につなぐ先を入れます。CI/CDは削除を含む変更を止めるので、「Azureへの反映」を手で動かします。先に計画を見て、削除されるのがVMとそのネットワークだけなら、「作り直しや削除を含む変更も反映する」にチェックを入れて反映します（[動かし方](ci-cd.md)）。
- **B**：サーバーを別のLiveKitにつないでから、`cd /opt/livekit && sudo docker compose down --volumes` を実行します。

## 7. 商用で使う前に

1台のままでは、商用には使えません。次のものを足します。**どれもまだ作っていません。**

| 足すもの | 理由 |
|---|---|
| VMの2台目と、台どうしの連絡に使うRedis | 1台が止まっても、自動で通話に戻れるようにする |
| 監視と通知、夜間と休日の当番 | 止まったことに、利用者より先に気づく |

作りと費用、合格の目安は[商用に向けた構成と運用](production.md#4-決めたことと替える時期)にあります。LiveKit Cloudを使わないと、故障の対応もOSの更新も自社の仕事になります。
