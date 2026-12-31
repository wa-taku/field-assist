# CI/CDの手順

`main` に入れた変更を、テストに通ったものだけAzureに反映します。GitHub ActionsとAzure Pipelinesの両方を用意しました。どちらも同じスクリプト（[`ci/`](../ci/)）を呼ぶので、することは同じです。

> GitHub Actionsは、テストからAzureへの反映まで、実際に動かして確かめました。**Azure Pipelinesは、まだ動かしていません。** ファイルの書式の検査だけを済ませています。

## どちらを使うか

**いまはGitHub Actionsをお勧めします。** コードがGitHubにあり、すぐに使えるためです。Azure Pipelinesは、反映の前に人の承認を挟みたいときや、会社がAzure DevOpsに統一しているときに向きます。

| | GitHub Actions | Azure Pipelines |
|---|---|---|
| 準備 | 5つの値を登録するだけ | Azure DevOpsの組織、サービス接続、無料枠の申請 |
| 反映の前の承認 | 非公開のリポジトリでは、Enterpriseプランだけ[^gh-review] | できる |
| 無料枠 | 公開のリポジトリなら、標準のマシン（Macも含む）は無料[^gh-pub]。非公開では月2,000分で、iPhone版のビルドは10倍で数える[^gh-min] | 月1,800分、1回60分まで。新しい組織は申請が必要で、数日かかる[^ado-min] |
| iPhone版のビルド | ある | 入れていない |

**反映は、どちらか一方だけで行ってください。** 両方を有効にすると、同じ変更を2回反映します。

## 何が動くか

| ファイル | いつ動くか | すること |
|---|---|---|
| [`server.yml`](../.github/workflows/server.yml) | サーバーを変えたとき | 本番と同じイメージで一式を動かし、テスト用の翻訳で通話して確かめる |
| [`infra.yml`](../.github/workflows/infra.yml) | Terraformを変えたとき | 書式と内容の検査、クラウドに触れないテスト |
| [`app.yml`](../.github/workflows/app.yml) | アプリを変えたとき | 検査、テスト、Android版のビルド |
| [`ios-build.yml`](../.github/workflows/ios-build.yml) | iPhone版に関わるファイルを変えたとき | iPhone版のビルド |
| [`ios-call.yml`](../.github/workflows/ios-call.yml) | 手で動かしたとき | iPhoneのシミュレーターで通話する（[下の説明](#通話の試験で見ていること)） |
| [`android-call.yml`](../.github/workflows/android-call.yml) | Android固有の部分、通話やサーバーへの接続、この試験を変えたとき。手でも動かせる | Androidの仮想端末で通話する（[下の説明](#通話の試験で見ていること)） |
| [`web-call.yml`](../.github/workflows/web-call.yml) | アプリの画面、ブラウザ版、サーバーのどれかを変えたとき | 2つのブラウザで通話する（[下の説明](#通話の試験で見ていること)） |
| [`deploy.yml`](../.github/workflows/deploy.yml) | サーバーかTerraformの変更が `main` に入ったとき | テストに通ったら、Azureに反映する |

反映では、次の順に進みます。途中で失敗すると止まります。

1. 何が変わるかを調べる。**削除や作り直しを含むときは、ここで止まる**
2. プログラムを登録する。サーバーの中身が前と同じなら省く
3. 反映して、新しい版が動き出すのを待つ。動き出さなければ失敗にする。前の版は動き続ける

### 通話の試験で見ていること

どれも、テスト用の翻訳とAIを使います。

| 試験 | 確かめること |
|---|---|
| ブラウザ | 片方の回線だけを切って戻す。切れている間の知らせ、10秒以内に通話が戻ること、**戻った人の声と映像が相手に届くこと**、切れていた間の発言と預かった質問が届くこと |
| Android | 電話、画面を消したとき、カメラを使うほかのアプリ、「AIに聞く」（通話中、1人、声）、履歴の要約、圏外（自分、相手、質問の預かり） |
| iPhone | アプリを離れたとき、着信、保留の表示、「AIに聞く」（通話中、1人、声、話すだけ）、圏外、イヤホン、カメラなど。相手の映像がなめらかに届かないときや、圏外から戻った後に声が相手に届かないときも失敗にする |

- **Android固有の部分**は `app/android` と `app/lib/devices`、**通話とサーバーへの接続**は `app/lib/call` と `app/lib/core` です。
- **Androidの仮想端末のマイクには、音を入れられません。** 声の代わりに、録音が止められていないことを見ます。話すだけで聞く画面は、マイクが入る、放す、また入るまでを見ます。
- **スマートフォンの2つの試験は、手で動かすときに「tcp_only」を選べます。** 映像と音声をTCPだけにして、[証明書なしのデモ用の構成](setup-livekit-demo.md)でも通話できるかを見ます。
- **iPhoneの試験は、1回の上限が1時間です。** すべての場面は入りきらないことがあるので、2つほどずつ、分けて同時に動かします。非公開のリポジトリではMacの時間が高いので、必要な場面だけを選びます。

## GitHub Actionsで反映する

先に[Terraformの最初の準備](setup-terraform.md#2-最初の準備1回だけ)を済ませます。

1. Cloud Shellの `infra/setup` で `terraform output pipeline_variables` を実行します。4つの値が出ます。これだけではAzureに入れませんが、公開リポジトリのログに出さないように、次の手順で伏せます。
2. GitHubのリポジトリで「Settings」→「Secrets and variables」→「Actions」→「**Secrets**」を開き、「New repository secret」で4つとも同じ名前で登録します。前に「Variables」に入れた同じ名前の値があれば、消します。

   `AZURE_CLIENT_ID`、`AZURE_TENANT_ID`、`AZURE_SUBSCRIPTION_ID`、`STATE_STORAGE_ACCOUNT`

3. 隣の「**Variables**」で、`DEPLOY_TO_AZURE` を `true` にします。反映を止めたいときは、これを消します。
4. 「Actions」→「Azureへの反映」→「Run workflow」で、**まず計画だけを見ます**。「何が変わるかを見るだけで、反映しない」にチェックが入ったまま動かします。
5. 計画に問題がなければ、`main` に変更を入れるか、チェックを外してもう一度動かすと、反映されます。

**LiveKitの設定（`settings.auto.tfvars`）は、値を登録する前に `main` に入れてください。** 登録した後は、`main` に入れた時点で反映が始まります。

登録するまでは、`main` に入れてもテストだけが動き、Azureには触れません。

**サーバーのURLは、ログでは伏せています。** Azure Portalで「api」のコンテナーアプリを開くと見られます。ログには、ほかの部品の名前や設定は出ます。秘密の値を、設定ファイルに直接書かないでください。

**手で動かすとき**は、「Actions」→「Azureへの反映」→「Run workflow」を使います。

- 「何が変わるかを見るだけで、反映しない」：先に計画だけを見る。最初からチェックが入っていて、反映するときに外す
- 「作り直しや削除を含む変更も反映する」：止まった変更が意図したものだったとき。**先に計画を見てから使います**

間違えて動かしたときは、実行の画面の「Cancel workflow」で止めます。最初の2分ほどのテストの間なら、Azureには何も起きません。「Re-run」は同じ条件で動き直すので、やり直すときは「Run workflow」を使います。

Azureに入れるのは `main` ブランチのGitHub Actionsだけで、パスワードは使いません。リポジトリの名前や所有者を変えると、`infra/setup/terraform.tfvars` の `github_subject` も直す必要があります。2026年7月15日より後に作ったリポジトリなので、数字のIDが入る新しい書き方です[^gh-sub]。

## Azure Pipelinesで反映する

1. [Azure DevOps](https://dev.azure.com/)で組織とプロジェクトを作ります。新しい組織では、無料枠を[申請](https://aka.ms/azpipelines-parallelism-request)します。
2. 「Project settings」→「Service connections」→「New service connection」→「Azure Resource Manager」を選び、手動（manual）のWorkload identity federationにします[^ado-manual]。
3. 名前を **`azure-remote-assist`** にして、次に表示される「Issuer」と「Subject identifier」を控えます。画面は開いたままにします。
4. `infra/setup/terraform.tfvars` の `azure_devops` に2つの値を入れ（GitHubにも同じ変更を入れます）、Cloud Shellで `terraform apply` をします。GitHub Actionsでは反映しないなら、`github_subject` を `null` にします。
5. 3の画面に戻り、`terraform output pipeline_variables` の値を入れて保存します。
6. 「Pipelines」→「New pipeline」→「GitHub」でこのリポジトリを選び、「Existing Azure Pipelines YAML file」で `/azure-pipelines.yml` を選びます。「Variables」に `STATE_STORAGE_ACCOUNT` を加えます。
7. 承認を挟むなら、「Environments」→「azure」→「Approvals and checks」で承認する人を決めます。

サービス接続がないと、テストも始まりません。

## 気をつけること

- **反映すると、10分を超える通話は訳が途中で途切れることがあります。** 続いている通話の翻訳は、最大10分間待ちます。`main` に入れるのは、通話の少ない時間にしてください。
- **本番と試験の環境は、まだ分けていません。** 作るのは1つだけです。社外の人が使い始める前に、2つに分けることをお勧めします。
- アプリをストアに出す作業は、まだ入っていません。署名の鍵と、ストアの登録が必要です。Actionsで作るAndroid版は、ビルドできることの確認だけに使い、配りません。
- Flutterの版は `ci/install-flutter.sh`、Terraformの版は `ci/install-terraform.sh` で変えます。

[^gh-review]: [GitHub: Deployments and environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments)。検索結果の抜粋で確認
[^gh-min]: [GitHub: How use of GitHub Actions is measured](https://docs.github.com/en/billing/concepts/product-billing/github-actions)。無料プランの場合。2026年10月から金額での計算に変わったという[第三者の記事](https://dev.to/kalemi/how-github-actions-pricing-works-m0o)もあるため、請求の画面で確かめる
[^gh-pub]: [GitHub: Pricing changes for GitHub Actions](https://github.com/resources/insights/2026-pricing-changes-for-github-actions)。大きいマシン（larger runners）は、公開でも有料
[^ado-min]: [Microsoft: Configure and pay for parallel jobs](https://learn.microsoft.com/azure/devops/pipelines/licensing/concurrent-jobs)。検索結果の抜粋で確認
[^ado-manual]: [Microsoft: Manually set an Azure Resource Manager workload identity service connection](https://learn.microsoft.com/en-us/azure/devops/pipelines/release/configure-workload-identity?view=azure-devops)
[^gh-sub]: [GitHub: Immutable subject claims](https://github.blog/changelog/2026-04-23-immutable-subject-claims-for-github-actions-oidc-tokens/)、[Microsoft: Migrate to immutable subjects](https://learn.microsoft.com/en-us/entra/workload-id/workload-identities-github-immutable-subjects)
