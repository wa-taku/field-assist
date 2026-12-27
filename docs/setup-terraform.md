# Terraformで、サーバーをAzure東日本に作る手順

APIと翻訳エージェントをAzureに置く、本番に向けた作り方です。最初の準備を1回だけ手で行い、その後は[CI/CD](ci-cd.md)が反映します。

> **実際のAzureではまだ試していません。** 確かめたのは、Terraformの検査、クラウドに触れないテスト、偽のAzureを相手にした反映スクリプトの動作までです。最初の1回は、計画（`plan`）の表示を読みながら進めてください。

同じものを作るBicepの設定（[server/azure](../server/azure/)、[server/livekit](../server/livekit/)）もあります。**どちらか一方だけを使ってください。** 両方で作ると、2つできてしまいます。

## 構成

| 場所 | 作るもの | 動かす人 |
|---|---|---|
| [`infra/setup`](../infra/setup/) | リソースグループ、レジストリ、秘密の値の置き場所（Key Vault）、サーバーとCI/CDのID、権限、Google Cloud側の許可 | **サブスクリプションの所有者**。最初と、権限を変えるとき |
| [`infra/app`](../infra/app/) | ネットワーク、データベース、APIと翻訳エージェント。録画を使うときは、LiveKitのVMと保存先も | **CI/CD** |

- **CI/CDは権限を配れません。** 触れるのは、このサービスのリソースグループと、stateの保存先だけです。
- **パスワードなどは自動で作り、Key Vaultだけに置きます。** GitHubやAzure DevOpsには、秘密の値を登録しません。
- **データベースと録画は、設定を間違えても消えません。** 削除を含む変更は、Terraformとスクリプトの両方が止めます。
- 置き場所は日本しか選べません。

費用は[Bicep版の表](setup-azure-api.md#費用)と同じです。加えて、Key Vaultとstateの保存に少額かかります。

## 1. 用意するもの

- Azureのサブスクリプション（従量課金）と、その**所有者**の権限
- LiveKit Cloudのプロジェクト。設定で**エージェントの監視機能（Agent observability）を無効**にします
- 本物の翻訳を使うときは、課金を有効にしたGoogle Cloudのプロジェクト

作業は[Azure Cloud Shell](https://shell.azure.com/)のBashでできます。PCに入れるものはありません。GitHubの「Code」→「Download ZIP」で保存したZIPを、「ファイルの管理」→「アップロード」で送ります。

## 2. 最初の準備（1回だけ）

1. stateの保存先を作ります。stateは、Terraformが作ったものの記録です。名前は小文字と数字で、Azure全体で重ならないものにします。

   ```sh
   unzip remote-assist-translator-*.zip && cd remote-assist-translator-*/infra
   ./state.sh examplestate
   export STATE_STORAGE_ACCOUNT=examplestate
   ```

2. 土台を作ります。何が作られるかが表示されるので、確かめて `yes` と答えます。

   ```sh
   export ARM_SUBSCRIPTION_ID=$(az account show --query id --output tsv)
   export TF_VAR_state_storage_account=$STATE_STORAGE_ACCOUNT
   cd setup
   terraform init -backend-config="storage_account_name=$STATE_STORAGE_ACCOUNT"
   terraform apply
   ```

   `403` や `AuthorizationFailed` と出たら、権限が行き渡るまで数分待って、同じコマンドをもう一度実行します。続くときは `az login` をしてから試します。

3. LiveKit Cloudのシークレットを、Key Vaultに入れます。打った文字は画面に出ません。

   ```sh
   read -rsp 'LiveKitのシークレット: ' SECRET; echo
   az keyvault secret set --vault-name "$(terraform output -raw key_vault)" --name livekit-api-secret \
     --value "$SECRET" --output none; unset SECRET
   ```

4. [`infra/app/settings.auto.tfvars`](../infra/app/settings.auto.tfvars) の `livekit_cloud` に、LiveKit CloudのURLとAPIキーを入れます。GitHubの画面で直し、`main` に入れます。**シークレットは書きません。**

## 3. 反映する

[CI/CDの手順](ci-cd.md)で、GitHubかAzure DevOpsをつなぎます。以後は、`main` に入れた変更が自動で反映されます。最初は、データベースを作るのに15分ほどかかることがあります。

CI/CDを使わずに、Cloud Shellから反映することもできます。`settings.auto.tfvars` を直してから、ZIPを開いたフォルダで実行します。

```sh
IMAGE_TAG=$(date +%Y%m%d%H%M) ci/deploy.sh                   # 反映する
PLAN_ONLY=true IMAGE_TAG=$(date +%Y%m%d%H%M) ci/deploy.sh    # 何が変わるかを見るだけ
```

終わると、アプリの「クラウド」に入れるURLが表示されます。サインインのコードは、次で見られます。

```sh
az keyvault secret show --vault-name "$(az keyvault list --resource-group remote-assist --query '[0].name' --output tsv)" \
  --name access-code --query value --output tsv
```

このコードを知っている人は、誰でもすべての配信を見られます。試す人にだけ、安全な方法で伝えてください。

## 4. 本物の翻訳に切り替える

最初は、テスト用の翻訳（決まった文を返す）で動きます。通話できることを確かめてから切り替えます。

1. [Google Cloud Shell](https://shell.cloud.google.com/)で `gcloud auth print-access-token` を実行し、出た値を控えます。1時間だけ使える、あなたの権限です。**チャットやメールに貼らないでください。**
2. `infra/setup/terraform.tfvars` の `google_project` にプロジェクトIDを入れます。GitHubとCloud Shellの両方で同じように直します。GitHubに残さないと、次に動かしたときに許可が消えます。
3. Azure Cloud Shellで手順2と同じ準備（`export` と `cd setup`、`terraform init`）をしてから、反映します。

   ```sh
   read -rsp 'Googleの値: ' GOOGLE_OAUTH_ACCESS_TOKEN; echo; export GOOGLE_OAUTH_ACCESS_TOKEN
   terraform apply; unset GOOGLE_OAUTH_ACCESS_TOKEN
   ```

4. `infra/app/settings.auto.tfvars` の `translation_engine` を `"gemini"` にして、`main` に入れます。

鍵のファイルは作りません。このAzureのサーバーだけに、Geminiを使う許可が登録されます。

## 5. 設定を変える

`infra/app/settings.auto.tfvars` を直して `main` に入れると、反映されます。

| したいこと | 直すところ |
|---|---|
| 台数を増やす | `agent_replicas`、`api_replicas`。Geminiの同時接続の上限も確かめる（[規模と台数](cloud-migration.md#4-規模と台数)） |
| 使わない間は止める | `running = false`。データベースも下のコマンドで止める |
| External IDでサインインする | `entra` の4つ（[手順](setup-entra.md)） |
| 録画を使う | `livekit_server`（下の6章） |

データベースは、サーバーを止めた後に止め、サーバーを動かす前に動かします。止めても7日たつと自動で動き出します。

```sh
DATABASE=$(az postgres flexible-server list --resource-group remote-assist --query '[0].name' --output tsv)
az postgres flexible-server stop --resource-group remote-assist --name $DATABASE    # 止める
az postgres flexible-server start --resource-group remote-assist --name $DATABASE   # 動かす
```

## 6. 録画を使うとき

LiveKit Cloudの代わりに、LiveKitと録画サーバーを自社のVMで動かします。録画中の一時ファイルも、日本のVMの中だけに置かれます。費用や注意は[LiveKitの手順書](setup-azure-livekit.md)を見てください。

1. 管理用のSSH鍵を作ります。SSHのポートは開けませんが、VMを作るのに必要です。`ssh-keygen -t rsa -b 4096 -f ~/.ssh/livekit` を実行し、`~/.ssh/livekit.pub` の中身を使います。
2. `settings.auto.tfvars` の `livekit_server` の `#` を外して値を入れ、`main` に入れます。
3. 自社のホスト名を使うなら、DNSにCNAMEレコードを加えます。向ける先は `（dns_labelの値）.japaneast.cloudapp.azure.com` です。

LiveKitの秘密の値、録画の保存先、LiveKitからの通知は、自動でつながります。

**VMの中の設定ファイルは、最初に1回だけ書き込まれます。** 版を上げるなど `server/livekit/` を変えたときは、VMを作り直します。続いている通話と録画は途切れますが、保存した録画は残ります。リポジトリの一番上のフォルダで実行します。

```sh
export TF_VAR_state_storage_account=$STATE_STORAGE_ACCOUNT
export TF_VAR_image_tag=$(az containerapp show --resource-group remote-assist --name api \
  --query 'properties.template.containers[0].image' --output tsv | cut -d: -f2)
terraform -chdir=infra/app init -backend-config="storage_account_name=$STATE_STORAGE_ACCOUNT"
terraform -chdir=infra/app apply -replace='module.livekit[0].azurerm_linux_virtual_machine.main'
```

## 7. 知っておくこと

- **stateを読める人を限ってください。** 自動で作るパスワードは入りませんが、録画の保存先とログのキーは入ります。いま読めるのは、`state.sh` を動かした人とCI/CDだけです。
- **Terraformで作ったものを、Azureの画面で直さないでください。** 次の反映で元に戻ります。
- **コードを替えるとき**：`az keyvault secret set` で `access-code` に20文字以上の新しい値を入れます。サーバーには30分以内に伝わる見込みです。急ぐときは、APIを起動し直します。
- **すべて消すとき**：`az group delete --name remote-assist` と `az group delete --name remote-assist-state` を実行します。**履歴と録画も消えます。** Google Cloud側の許可（`translator` のサービスアカウントと、`azure` のWorkload Identityプール）と、Entra IDの `remote-assist-google` は、それぞれの画面で消します。
