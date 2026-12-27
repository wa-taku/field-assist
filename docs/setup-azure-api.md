# APIと翻訳エージェントをAzure東日本で動かす手順

モバイル回線や別の拠点から通話を試すための構成です。**続けて使うなら、同じものを自動で更新できる[Terraformの手順](setup-terraform.md)をお勧めします。** 両方で作ると2つできるので、どちらか一方だけを使ってください。

先に、同じWi-Fiの中で[通話と翻訳](trial.md)を確かめてから進めてください。

この手順で、次のものが東日本に作られます。設定ファイルは [`server/azure/`](../server/azure/) にあります。映像と音声の中継には、LiveKit Cloudを使います。

| 作るもの | 役割 |
|---|---|
| Container Apps（2つ） | APIと翻訳エージェント。APIは、AzureがつけるHTTPSのURLで公開する |
| PostgreSQL | 参加の記録と、残す設定にした字幕。インターネットからはつながらない |
| コンテナレジストリ | サーバーのプログラムの置き場所 |
| ネットワーク、ログ | ログには会話の内容を出さない。30日で消える |

> 定義ファイルの検査と、同じCPU・メモリの上限での通話のテストは済んでいます。**実際のAzureと、AzureからGeminiへの接続は、まだ試していません。**

## 費用

1か月つけたままで、**最大 約$150**です。使わない間は止めると、約$36/月に下がります。

| 項目 | 月額 | 止めている間 |
|---|---|---|
| Container Apps（合計1.25コア、2.5GB） | 最大 約$93 | なし |
| PostgreSQL（B1ms、32GB） | 約$23 | 約$4（保存の分だけ） |
| ロードバランサー、IPアドレス、DNS | 約$26 | 約$26 |
| コンテナレジストリ | 約$5 | 約$5 |

[Azureの価格API](https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices)で2026-12-27に確認した、東日本の単価（米ドル、税別）から計算しました。ロードバランサーとIPアドレスは、自分のネットワークの中で動かすとAzureが自動で作るもので、数は想定です。通信量と、5GBを超えるログは別にかかります。LiveKit CloudとGeminiの料金も別です。

## 1. 用意するもの

- **Azureのサブスクリプション（従量課金）**。リソースグループの「所有者」の権限が必要です。無料試用だと、手順3のイメージ作成が[止められていることがあります](https://learn.microsoft.com/en-us/answers/questions/2140587/tasksoperationsnotallowed-error-using-free-azure-a)。
- **LiveKit Cloudのプロジェクト**。設定で**エージェントの監視機能（Agent observability）を無効**にし、「Settings → API keys」の値を控えます。
- 課金を有効にしたGoogle Cloudのプロジェクト（手順5から）

## 2. 土台を作る

1. GitHubでこのブランチを開き、「Code」→「Download ZIP」で保存します。
2. [Azure Cloud Shell](https://shell.azure.com/) を開いてBashを選び、「ファイルの管理」→「アップロード」でZIPを送ります。最初にストレージを聞かれたら、**ストレージをマウントする方**を選びます。選ばないと、次に開いたときに `.env` が消えます。
3. 設定ファイルを作ります。パスワードなどは、ここで自動で作られます。

   ```sh
   unzip remote-assist-translator-*.zip && cd remote-assist-translator-*/server/azure
   cp .env.example .env && chmod 600 .env
   sed -i "s|^DATABASE_PASSWORD=.*|DATABASE_PASSWORD=$(openssl rand -hex 24)|" .env
   sed -i "s|^SESSION_SECRET=.*|SESSION_SECRET=$(openssl rand -hex 32)|" .env
   sed -i "s|^ACCESS_CODE=.*|ACCESS_CODE=$(openssl rand -hex 10)|" .env
   ```

4. `code .env` で開き、LiveKit Cloudの `LIVEKIT_URL`、`LIVEKIT_API_KEY`、`LIVEKIT_API_SECRET` を入れて保存します。
5. 作ります。15分ほどかかることがあります。

   ```sh
   set -a; . ./.env; set +a
   for p in Microsoft.App Microsoft.OperationalInsights Microsoft.ContainerRegistry Microsoft.DBforPostgreSQL; do
     az provider register --namespace $p --wait
   done
   az group create --name remote-assist --location japaneast
   az deployment group create --resource-group remote-assist --name infra --parameters infra.bicepparam \
     --query properties.outputs
   ```

**2回目からは、Cloud Shellを開くたびに** `server/azure` フォルダに移り、`set -a; . ./.env; set +a` を実行してから続けます。`.env` を直した後も同じです。

## 3. プログラムを登録する

```sh
sed -i "s|^IMAGE_TAG=.*|IMAGE_TAG=$(date +%Y%m%d%H%M)|" .env; set -a; . ./.env; set +a
REGISTRY=$(az deployment group show --resource-group remote-assist --name infra --query properties.outputs.registry.value --output tsv)
az acr build --registry $REGISTRY --image remote-assist-server:$IMAGE_TAG ..
```

`TasksOperationsNotAllowed` と出たら、Rancher DesktopかDocker Desktopのある手元のPCで `server` フォルダに移り、次の方法で登録します。[Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) が必要です。`（レジストリ名）` と `（版）` には、Cloud Shellで `echo $REGISTRY $IMAGE_TAG` を実行して出る値を入れます。

```sh
az login
az acr login --name （レジストリ名）
docker build --platform linux/amd64 -t （レジストリ名）.azurecr.io/remote-assist-server:（版） .
docker push （レジストリ名）.azurecr.io/remote-assist-server:（版）
```

## 4. テスト用の翻訳で動かす

```sh
az deployment group create --resource-group remote-assist --name apps --parameters apps.bicepparam \
  --query properties.outputs.url.value --output tsv
```

イメージを取得できないというエラーなら、権限が行き渡るまで数分待って、同じコマンドをもう一度実行します。

1. 表示されたURLの後ろに `/healthz` をつけて、端末のブラウザで開きます。`{"ok":true}` と出れば動いています。
2. アプリの接続先で「クラウド」を選び、表示されたURLを入れて「接続する」を押します。コードには `.env` の `ACCESS_CODE` を入れます。
3. **1台をモバイル回線にして**、2台で通話します。映像が映り、話すと決まった文と電子音が返れば成功です。

`ACCESS_CODE` を知っている人は、誰でもすべての配信を見られます。試す人にだけ、安全な方法で伝えてください。

## 5. 本物の翻訳に切り替える

鍵のファイルを作らずに、「このAzureの翻訳エージェントだけに、Geminiを使わせる」という許可をGoogle Cloudに登録します。

1. **Azure Cloud Shell**で、Googleに見せる身分証の宛先を登録します。最後に表示される3行を控えます。どれも秘密の値ではありません。

   ```sh
   APP_ID=$(az ad app create --display-name remote-assist-google --query appId --output tsv)
   az ad app update --id $APP_ID --identifier-uris api://$APP_ID
   az ad sp create --id $APP_ID --output none
   show() { az deployment group show --resource-group remote-assist --name infra --query properties.outputs.$1.value --output tsv; }
   echo "TENANT=$(show tenantId)"; echo "OBJECT=$(show identityObjectId)"; echo "AUDIENCE=api://$APP_ID"
   ```

2. [**Google Cloud Shell**](https://shell.cloud.google.com/)で対象のプロジェクトを選び、控えた3行を貼り付けて実行してから、次を実行します。

   ```sh
   PROJECT=$(gcloud config get project)
   NUMBER=$(gcloud projects describe $PROJECT --format 'value(projectNumber)')
   ACCOUNT=translator@$PROJECT.iam.gserviceaccount.com
   POOL=projects/$NUMBER/locations/global/workloadIdentityPools/azure

   gcloud services enable aiplatform.googleapis.com iam.googleapis.com sts.googleapis.com iamcredentials.googleapis.com
   gcloud iam service-accounts create translator
   gcloud projects add-iam-policy-binding $PROJECT --member "serviceAccount:$ACCOUNT" \
     --role roles/aiplatform.user --condition None
   gcloud iam workload-identity-pools create azure --location global
   gcloud iam workload-identity-pools providers create-oidc azure --location global --workload-identity-pool azure \
     --issuer-uri "https://sts.windows.net/$TENANT/" --allowed-audiences "$AUDIENCE" \
     --attribute-mapping google.subject=assertion.sub --attribute-condition "assertion.sub == '$OBJECT'"
   gcloud iam service-accounts add-iam-policy-binding $ACCOUNT --role roles/iam.workloadIdentityUser \
     --member "principal://iam.googleapis.com/$POOL/subject/$OBJECT"

   echo "TRANSLATION_ENGINE=gemini
   GOOGLE_CLOUD_PROJECT=$PROJECT
   GOOGLE_SERVICE_ACCOUNT=$ACCOUNT
   GOOGLE_FEDERATION_PROVIDER=$POOL/providers/azure
   GOOGLE_FEDERATION_AUDIENCE=$AUDIENCE"
   ```

3. 表示された5行の値を、Azure Cloud Shellの `.env` に入れます。`.env` を読み直し、手順4のコマンドをもう一度実行します。
4. 通話して、本物の訳が返ることを確かめます。許可が行き渡るまで、数分かかることがあります。

## 6. 使わない間は止める

```sh
DATABASE=$(az deployment group show --resource-group remote-assist --name infra --query properties.outputs.databaseServer.value --output tsv)

# 止める
RUNNING=false az deployment group create --resource-group remote-assist --name apps --parameters apps.bicepparam --output none
az postgres flexible-server stop --resource-group remote-assist --name $DATABASE

# 動かす
az postgres flexible-server start --resource-group remote-assist --name $DATABASE
az deployment group create --resource-group remote-assist --name apps --parameters apps.bicepparam --output none
```

データベースは、止めても[7日たつと自動で動き出します](https://learn.microsoft.com/en-us/answers/questions/2223469/shut-down-azure-postgresql-without-azure-restartin)。

もう使わないときは `az group delete --name remote-assist` ですべて消せます。**履歴と、同じ場所に作ったLiveKitや録画も消えます。**

## 運用で知っておくこと

- **プログラムを新しくする**：新しいZIPを送り、`.env` を新しい `server/azure` フォルダに移してから、手順3と4を実行します。続いている通話の翻訳は、最大10分間、終わるのを待ちます。
- **様子を見る**：`az containerapp logs show --resource-group remote-assist --name agent --tail 50`。APIを見るときは `--name api` にします。
- **消した字幕は、データベースのバックアップに7日間残ります。** バックアップも東日本に置かれます。
- どれも1つずつの構成です。故障や更新の間は、通話や翻訳が途切れることがあります。翻訳エージェント1つで、同時に5組まで通話できます。増やすときは、`.env` の `AGENT_REPLICAS` と `API_REPLICAS` を変え、`.env` を読み直して手順4のコマンドを実行します。**Geminiの同時接続の上限が20本のままだと、増やしても同時に3組までです**（[規模と台数](cloud-migration.md#4-規模と台数)）。
- Azureの中から外へのUDP通信が不安定だと、翻訳の音声が途切れる可能性があります。そのときは、出口を固定するNAT Gatewayを加えます。

## Entra External IDに切り替える

社外の人に使ってもらう前に、共通のコードから切り替えます。

1. [Entraの手順](setup-entra.md)で値を用意し、`.env` の `ENTRA_` で始まる4つに入れて、手順4のコマンドを実行します。
2. 会社を登録して、招待コードを出します。

   ```sh
   az containerapp exec --resource-group remote-assist --name api --command bash
   python -m api.admin add 株式会社サンプル   # 開いた画面の中で実行する
   ```

## 録画を使うとき

LiveKit Cloudでは録画できません。[LiveKitをAzureで動かす手順](setup-azure-livekit.md)を同じリソースグループ（`remote-assist`）で行い、`.env` の `LIVEKIT_` で始まる3つを新しい値に変え、`RECORDING_STORAGE_ACCOUNT` に録画用のストレージアカウントの名前を入れて、手順4のコマンドを実行します。
