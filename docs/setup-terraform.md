# Terraformで、サーバーをAzure東日本に作る手順

モバイル回線や別の拠点から使えるように、サーバーをAzureに置く手順です。最初の準備を1回だけ手で行い、その後は[CI/CD](ci-cd.md)が反映します。先に、同じWi-Fiの中で[通話と翻訳](trial.md)を確かめてから進めてください。

> 2026年12月28日に、4章までを実際のAzureで行い、LiveKit CloudとGeminiで、訳が出ることを確かめました。**6章（録画と、自社のVM）は、実際のAzureではまだ試していません。**

## 構成

| 場所 | 作るもの | 動かす人 |
|---|---|---|
| [`infra/setup`](../infra/setup/) | リソースグループ、レジストリ、秘密の値の置き場所（Key Vault）、サーバーとCI/CDのID、権限、Google Cloud側の許可 | **サブスクリプションの所有者**。最初と、権限を変えるとき |
| [`infra/app`](../infra/app/) | ネットワーク、データベース、APIと翻訳エージェント。録画を使うときは、録画係と保存先も | **CI/CD** |

- **CI/CDは権限を配れません。** 触れるのは、このサービスのリソースグループと、stateの保存先だけです。
- **パスワードなどは自動で作り、Key Vaultだけに置きます。** GitHubやAzure DevOpsには、秘密の値を登録しません。
- **データベースと録画は、設定を間違えても消えません。** 削除を含む変更は、Terraformとスクリプトの両方が止めます。
- 置き場所は日本しか選べません。

## 費用

1か月つけたままで、**最大 約$150**です。使わない間は止めると、約$36/月に下がります。

| 項目 | 月額 | 止めている間 |
|---|---|---|
| Container Apps（合計1.25コア、2.5GB） | 最大 約$93 | なし |
| PostgreSQL（B1ms、32GB） | 約$23 | 約$4（保存の分だけ） |
| ロードバランサー、IPアドレス、DNS | 約$26 | 約$26 |
| コンテナレジストリ | 約$5 | 約$5 |

[Azureの価格API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices)で2026-12-27に確認した、東日本の単価（米ドル、税別）から計算しました。ロードバランサーとIPアドレスは、自分のネットワークの中で動かすとAzureが自動で作るもので、数は想定です。通信量と、5GBを超えるログは別にかかります。Key Vaultとstateの保存にも少額かかります。

**LiveKit CloudとGeminiの料金は含みません。** 録画を使うときの費用は[6章](#6-録画を使う)にあります。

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

3. LiveKit Cloudのシークレットを、Key Vaultに入れます。**次の1行だけを先に実行**し、シークレットを貼り付けてEnterを押します。打った文字は画面に出ません。続きの行とまとめて貼ると、次の行がシークレットとして読まれてしまうことがあります。

   ```sh
   read -rsp 'LiveKitのシークレット: ' SECRET; echo
   ```

   続けて、書き込んで確かめます。

   ```sh
   VAULT=$(az keyvault list --resource-group remote-assist --query '[0].name' --output tsv)
   az keyvault secret set --vault-name $VAULT --name livekit-api-secret --value "$SECRET" --output none; unset SECRET
   az keyvault secret show --vault-name $VAULT --name livekit-api-secret --query 'length(value)'
   ```

   最後に、LiveKitのシークレットの文字数が出れば完了です。`SecretNotFound` と出たら、入っていません。

4. [`infra/app/settings.auto.tfvars`](../infra/app/settings.auto.tfvars) の `livekit_cloud` に、LiveKit CloudのURLとAPIキーを入れます。GitHubの画面で直し、`main` に入れます。**シークレットは書きません。**

## 3. 反映する

[CI/CDの手順](ci-cd.md)で、GitHubかAzure DevOpsをつなぎます。以後は、`main` に入れた変更が自動で反映されます。最初は、データベースを作るのに15分ほどかかることがあります。

CI/CDを使わずに、Cloud Shellから反映することもできます。`settings.auto.tfvars` を直してから、ZIPを開いたフォルダで実行します。

```sh
IMAGE_TAG=$(date +%Y%m%d%H%M) ci/deploy.sh                   # 反映する
PLAN_ONLY=true IMAGE_TAG=$(date +%Y%m%d%H%M) ci/deploy.sh    # 何が変わるかを見るだけ
```

`TasksOperationsNotAllowed` と出たら、そのAzureの契約では、Azureの中でプログラムを作れません（無料試用だと[止められていることがあります](https://learn.microsoft.com/en-us/answers/questions/2140587/tasksoperationsnotallowed-error-using-free-azure-a)）。CI/CDで反映してください。

`Unable to get value using Managed identity ... for secret livekit-api-secret` と出たら、手順2のシークレットが入っていません。入れ直した後、作りかけのAPIを消してから、もう一度反映します。データは入っていないので、消えて困るものはありません。

```sh
az containerapp delete --resource-group remote-assist --name api --yes
```

終わると、アプリの「クラウド」に入れるURLが表示されます。GitHub Actionsでは伏せているので、Azure Portalで「api」のコンテナーアプリを開いて見ます。サインインのコードは、次で見られます。

```sh
az keyvault secret show --vault-name "$(az keyvault list --resource-group remote-assist --query '[0].name' --output tsv)" \
  --name access-code --query value --output tsv
```

このコードを知っている人は、誰でもすべての配信を見られます。試す人にだけ、安全な方法で伝えてください。

動いているかは、次の順に確かめます。

1. URLの後ろに `/healthz` をつけて、端末のブラウザで開きます。`{"ok":true}` と出れば動いています。
2. アプリの接続先で「クラウド」を選び、URLを入れて「接続する」を押し、コードを入れます。
3. **1台をモバイル回線にして**、2台で通話します。映像が映り、話すと決まった文と電子音が返れば成功です。

## 4. 本物の翻訳に切り替える

最初は、テスト用の翻訳（決まった文を返す）で動きます。通話できることを確かめてから切り替えます。

1. [Google Cloud Shell](https://shell.cloud.google.com/)で `gcloud auth print-access-token` を実行し、出た値を控えます。1時間だけ使える、あなたの権限です。**チャットやメールに貼らないでください。**
2. `infra/setup/terraform.tfvars` の `google_project` にプロジェクトIDを入れます。GitHubとCloud Shellの両方で同じように直します。GitHubに残さないと、次に動かしたときに許可が消えます。
3. Azure Cloud Shellで手順2と同じ準備（`export` と `cd setup`、`terraform init`）をします。**次の1行だけを先に実行**し、1の値を貼り付けてEnterを押します。画面には何も出ません。

   ```sh
   read -rsp 'Googleの値: ' GOOGLE_OAUTH_ACCESS_TOKEN; echo; export GOOGLE_OAUTH_ACCESS_TOKEN
   ```

   続けて反映します。`0 to destroy` となっていることを確かめて `yes` と答えます。

   ```sh
   terraform apply
   unset GOOGLE_OAUTH_ACCESS_TOKEN
   ```

   `SERVICE_DISABLED` や `403` と出たら、数分待って `terraform apply` をもう一度実行します。値の期限（1時間）が切れたら、1からやり直します。

4. `infra/app/settings.auto.tfvars` の `translation_engine` を `"gemini"` にして、`main` に入れます。

通話して、本物の訳が返ることを確かめます。許可が行き渡るまで、数分かかることがあります。鍵のファイルは作りません。このAzureのサーバーだけに、Geminiを使う許可が登録されます。

## 5. 設定を変える

`infra/app/settings.auto.tfvars` を直して `main` に入れると、反映されます。

| したいこと | 直すところ |
|---|---|
| 同時に通話できる数を増やす | Google Cloudで引き上げが認められたら、`gemini_connections` をその数に直し、`agent_replicas` も増やす（1つで5組まで）。**少ない方に合わせて受け付け、超える通話は「混み合っています」と断る**（[規模と台数](cloud-migration.md#4-規模と台数)） |
| APIを2つ以上にする | `api_replicas`。1つが落ちても使える |
| 使わない間は止める | `running = false`。データベースも下のコマンドで止める |
| External IDでサインインする | `entra` の4つ（[手順](setup-entra.md)） |
| PCのブラウザから試す | `allowed_origins`。最初は、`--web-port 8080` で動かしたものだけを許可している。本番では消す |
| 録画を使う | `recording`（下の6章）。**先に `infra/setup` をもう一度動かす** |
| LiveKitを自社のVMで動かす | `livekit_server`（[6章の後半](#livekitを自社のvmで動かす)） |

データベースは、サーバーを止めた後に止め、サーバーを動かす前に動かします。止めても[7日たつと自動で動き出します](https://learn.microsoft.com/en-us/answers/questions/2223469/shut-down-azure-postgresql-without-azure-restartin)。

```sh
DATABASE=$(az postgres flexible-server list --resource-group remote-assist --query '[0].name' --output tsv)
az postgres flexible-server stop --resource-group remote-assist --name $DATABASE    # 止める
az postgres flexible-server start --resource-group remote-assist --name $DATABASE   # 動かす
```

### External IDに切り替える

社外の人に使ってもらう前に、共通のコードから切り替えます。

1. [Entraの手順](setup-entra.md)で用意した値を `entra` の4つに入れ、`main` に入れます。
2. 会社を登録して、招待コードを出します。

   ```sh
   az containerapp exec --resource-group remote-assist --name api --command bash
   python -m api.admin add 株式会社サンプル   # 開いた画面の中で実行する
   ```

## 6. 録画を使う

LiveKit Cloudのままで使えます。録画は、通話に参加する**録画係**が作り、東日本のストレージに直接送ります。途中のファイルも含めて、LiveKitの側には残りません（[仕組みと測定の結果](production.md#2-録画)）。

> 手元では、録画、再生、削除、故障からの復帰まで確かめました。**実際のAzureと、LiveKit Cloudとの組み合わせは、まだ試していません。**

**費用：** 録画1時間あたり約$0.10です。支援者を待つ間も、10分まで同じ単価でかかります。録画しない間はかかりません。保存料と通信量は別です。720pの録画は、1時間で最大 約1.2GBです。

1. **権限を加えます。** 録画係を起動する権限が必要で、これはCI/CDでは付けられません。サブスクリプションの所有者が、`main` の最新版で `infra/setup` の `terraform apply` をもう一度行います。Geminiに切り替えた後なら[4章](#4-本物の翻訳に切り替える)の1と3、まだなら[2章](#2-最初の準備1回だけ)の2と同じ操作です。`0 to destroy` であることを確かめて `yes` と入力します。
2. **保存先の名前を決めます。** `infra/app/settings.auto.tfvars` の `recording` の `#` を外し、`storage_account` に、小文字と数字だけの3〜24文字の名前を入れて `main` に入れます。Azure全体で、ほかの人と重ならない名前にします。
3. **試します。** アプリの設定で「録画を残す」を選び、2台で1分ほど通話します。画面に「録画中」と出て、終わった後に履歴から再生できれば成功です。

録画中と出ないときは、次で理由を見ます。

```sh
az containerapp logs show --resource-group remote-assist --name api --tail 50 | grep -i record
az containerapp job execution list --resource-group remote-assist --name recorder --output table
```

- 「録画中」と出るまでの映像と音声は残りません。録画係の起動には時間がかかるので、配信の開始と同時に起動して待たせます。
- 反映でサーバーを新しくしても、録画中のものは前の版のまま最後まで録る見込みです（Azureでは未確認）。
- 録画の保存先は、設定を消しても削除されません。誤って消さないように、Terraformが止めます。

### LiveKitを自社のVMで動かす

**いまは必要ありません。** LiveKit Cloudから替えると決めたとき（[条件](production.md#4-決めたことと替える時期)）の、最初の試し用です。録画の有無には関係しません。

**商用にはこのまま使えません。** VMが1台だけで、443番しか通さない社内ネットワークからは映像と音声がつながらないためです。2台、共通のRedis、443番のTURNを加える必要があります。

**費用：** 2コアのVMは約$0.12/時、つけたままなら約$90/月です。ディスクとIPアドレスに、止めている間も約$6/月かかります。通信量は別です（単価の出典は[費用](#費用)と同じ）。

**自社のドメインのホスト名**（例：`livekit.example.co.jp`）の用意をお勧めします。Azureが付ける名前だけでも動きますが、多くの利用者が同じドメインを使うため、[証明書の発行数の上限に当たって、接続できないことがあります](https://community.letsencrypt.org/t/rate-limit-issue-with-cloudapp-azure-com/217156)。

1. 管理用のSSH鍵を作ります。SSHのポートは開けませんが、VMを作るのに必要です。`ssh-keygen -t rsa -b 4096 -f ~/.ssh/livekit` を実行し、`~/.ssh/livekit.pub` の中身を使います。
2. `settings.auto.tfvars` の `livekit_server` の `#` を外して値を入れ、`main` に入れます。
3. 自社のホスト名を使うなら、DNSにCNAMEレコードを加えます。向ける先は `（dns_labelの値）.japaneast.cloudapp.azure.com` です。

LiveKitの秘密の値と、LiveKitからの通知は、自動でつながります。数分待ってから `curl https://livekit.example.co.jp/` を実行し、`OK` と出れば動いています。2台で通話して確かめてください。

#### 使わない間は止める

止めると、続いている通話は途切れます。

```sh
az vm deallocate --resource-group remote-assist --name livekit   # 止める
az vm start --resource-group remote-assist --name livekit        # 動かす
```

#### VMを作り直す

VMの中の設定ファイルは、最初に1回だけ書き込まれます。版を上げるなど `server/livekit/` を変えたときは、VMを作り直します。続いている通話は途切れます。リポジトリの一番上のフォルダで実行します。

```sh
export TF_VAR_state_storage_account=$STATE_STORAGE_ACCOUNT
export TF_VAR_image_tag=$(az containerapp show --resource-group remote-assist --name api \
  --query 'properties.template.containers[0].image' --output tsv | cut -d: -f2)
terraform -chdir=infra/app init -backend-config="storage_account_name=$STATE_STORAGE_ACCOUNT"
terraform -chdir=infra/app apply -replace='module.livekit[0].azurerm_linux_virtual_machine.main'
```

#### 知っておくこと

| 受信するポート | 用途 |
|---|---|
| 443/TCP、80/TCP | 接続の開始（HTTPS/WSS）。80は証明書の取得に使う |
| 7882/UDP | 映像と音声 |
| 7881/TCP | UDPが通らない回線での、映像と音声 |

- VMが壊れたり更新で再起動したりすると、その間は通話できません。1台で何組まで同時に通話できるかは、まだ測っていません。
- 中の様子は、次のように見ます。

  ```sh
  az vm run-command invoke --resource-group remote-assist --name livekit --command-id RunShellScript \
    --scripts 'docker compose --project-directory /opt/livekit ps; docker compose --project-directory /opt/livekit logs --tail 50' \
    --query 'value[0].message' --output tsv
  ```

## 7. 課金をなくす

しばらく使わないときに、費用がかかるものだけを消します。**字幕の履歴と参加の記録は消え、元に戻せません。** Key Vaultの値、GitHubとGoogle Cloudの許可、stateは残すので、最初の準備をやり直さずに再開できます。残したものの費用は、月に数円ほどの見込みです。

1. GitHubの「Actions」→「Azureへの反映」→「…」→「Disable workflow」を押します。**止めておかないと、次に `main` が変わったときに作り直され、費用がかかります。**
2. Azure Cloud Shellで、消すものの名前を確かめます。

   ```sh
   GROUP=remote-assist
   DATABASE=$(az postgres flexible-server list --resource-group $GROUP --query '[0].name' --output tsv)
   REGISTRY=$(az acr list --resource-group $GROUP --query '[0].name' --output tsv)
   echo "データベース: $DATABASE / レジストリ: $REGISTRY"
   ```

3. 消します。環境（`env delete`）は、10分以上かかることがあります。

   ```sh
   az containerapp delete --resource-group $GROUP --name agent --yes
   az containerapp delete --resource-group $GROUP --name api --yes
   az containerapp job delete --resource-group $GROUP --name recorder --yes   # 録画を使っていたとき
   az containerapp env delete --resource-group $GROUP --name assist --yes
   az postgres flexible-server delete --resource-group $GROUP --name $DATABASE --yes
   az network private-dns link vnet delete --resource-group $GROUP --zone-name assist.private.postgres.database.azure.com --name assist --yes
   az network private-dns zone delete --resource-group $GROUP --name assist.private.postgres.database.azure.com --yes
   az acr delete --resource-group $GROUP --name $REGISTRY --yes
   ```

4. 残ったものを確かめます。Key Vault、マネージドID 3つ、仮想ネットワーク、Log Analytics（録画を使っていたときは、保存先のストレージも）だけになり、最後に `false` と出れば終わりです。

   ```sh
   az resource list --resource-group $GROUP --query '[].{name:name,type:type}' --output table
   az group exists --name remote-assist-containers
   ```

**再開するとき**：`main` の最新版で[4章](#4-本物の翻訳に切り替える)の1と3を行います（レジストリと、それを読む権限の2つが作られます）。「Azureへの反映」を「Enable workflow」で戻し、「計画だけ」のチェックを外して動かします。**接続先のURLは変わる**ので、アプリに入れ直します。サインインのコードは変わりません。この再開の手順は、まだ試していません。

**すべて消すとき**：`az group delete --name remote-assist` と `az group delete --name remote-assist-state` を実行します。履歴と録画も消えます。Google Cloud側の許可（`translator` のサービスアカウントと、`azure` のWorkload Identityプール）と、Entra IDの `remote-assist-google` は、それぞれの画面で消します。再開には、最初の準備からやり直しが必要です。

## 8. 知っておくこと

- **様子を見る**：`az containerapp logs show --resource-group remote-assist --name agent --tail 50`。APIを見るときは `--name api` にします。ログには会話の内容を出さず、30日で消えます。
- **消した字幕は、データベースのバックアップに7日間残ります。** バックアップも東日本に置かれます。
- 最初は、どれも1つずつの構成です。故障や更新の間は、通話や翻訳が途切れることがあります。
- Azureの中から外へのUDP通信が不安定だと、翻訳の音声が途切れる可能性があります。そのときは、出口を固定するNAT Gatewayを加えます。
- **stateを読める人を限ってください。** 自動で作るパスワードは入りませんが、録画の保存先とログのキーは入ります。いま読めるのは、`state.sh` を動かした人とCI/CDだけです。
- **Terraformで作ったものを、Azureの画面で直さないでください。** 次の反映で元に戻ります。
- **コードを替えるとき**：`az keyvault secret set` で `access-code` に20文字以上の新しい値を入れます。サーバーには30分以内に伝わる見込みです。急ぐときは、APIを起動し直します。
