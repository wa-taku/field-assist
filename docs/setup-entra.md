# Microsoft Entra External ID の設定

本番のサインインに使う設定の手順です。[Microsoft Entra 管理センター](https://entra.microsoft.com/)で行います。画面の名前は変わることがあるため、各項目の公式ページも確認してください。

**まだ実際のテナントでは試していません。** サーバー側のトークンの検証は、テスト用の鍵で確認済みです。

## 1. 外部テナントを作る

[外部テナントの作成手順](https://learn.microsoft.com/en-us/entra/external-id/customers/how-to-create-external-tenant-portal)に従います。

- **国/地域は必ず「日本」を選びます。** 後から変更できません。
- 作成後の「概要」にあるテナントIDと、ドメイン（`xxxx.onmicrosoft.com`）の `xxxx` を控えます。

以降は、作った外部テナントに切り替えて行います。

## 2. API を登録する

「アプリの登録」→「新規登録」で、APIのアプリを作ります。

1. 「APIの公開」で、アプリケーションID URIを既定の `api://（クライアントID）` のまま保存します。
2. スコープを追加します。名前は **`access`**、同意できるのは「管理者のみ」にします。
3. 「マニフェスト」で、アクセストークンのバージョン（`requestedAccessTokenVersion`）を **`2`** にします。空のままだと、サーバーがトークンを確認できません（[既知の問題](https://learn.microsoft.com/en-us/entra/external-id/customers/troubleshooting-known-issues)）。

## 3. スマートフォンアプリを登録する

もう1つ、アプリ用に登録します。

1. 「認証」でプラットフォーム「モバイル アプリケーションとデスクトップ アプリケーション」を追加し、リダイレクトURIに `com.example.remoteassist://auth` を入れます。
2. 「APIのアクセス許可」で、手順2のAPIの `access` を追加し、管理者の同意を与えます。

アプリのIDを正式なものに変えるときは、このURIと、アプリ側の次の3か所を同じ値に変えます。

- `app/lib/core/session.dart` の `redirectUrl`
- `app/android/app/build.gradle.kts` の `appAuthRedirectScheme`
- `app/ios/Runner/Info.plist` の `CFBundleURLSchemes`

## 4. サインインの方法を決める

「External Identities」→「ユーザー フロー」で新しいフローを作り、手順3のアプリを追加します（[手順](https://learn.microsoft.com/en-us/entra/external-id/customers/how-to-user-flow-add-application)）。

- 最初は「電子メール ワンタイム パスコード」が簡単です。Microsoftアカウントを持たない作業者も、メールだけで入れます。
- 顧客企業が自社のEntra IDを持つ場合は、[フェデレーション](https://learn.microsoft.com/en-us/entra/external-id/customers/concept-authentication-methods-customers)で自社のアカウントを使えるようにできます。

## 5. サーバーに設定する

**Azureで動かしているとき**は、下の値を `infra/app/settings.auto.tfvars` の `entra` に入れます（[手順](setup-terraform.md#external-idに切り替える)）。上から順に `tenant_subdomain`、`tenant_id`、`api_client_id`、`app_client_id` です。

**PCで動かしているとき**は、`server/.env` の `ACCESS_CODE` と `SESSION_SECRET` を消し、次を入れて起動し直します。

| 変数 | 値 |
|---|---|
| `ENTRA_TENANT_SUBDOMAIN` | 手順1の `xxxx` |
| `ENTRA_TENANT_ID` | 手順1のテナントID |
| `ENTRA_API_CLIENT_ID` | 手順2のAPIのクライアントID |
| `ENTRA_APP_CLIENT_ID` | 手順3のアプリのクライアントID |

## 6. 会社を登録する

サインインしただけでは、配信も視聴もできません。会社ごとに招待コードを発行し、利用者がアプリで入力すると参加できます。配信と履歴は、同じ会社の人だけに見えます。

```sh
docker compose exec api python -m api.admin add 株式会社サンプル   # 会社を作り、招待コードを表示
docker compose exec api python -m api.admin invite <組織ID>       # コードを作り直す（前のコードは無効）
docker compose exec api python -m api.admin list                  # 会社と利用者の一覧
docker compose exec api python -m api.admin remove <利用者ID>     # 会社から外す
docker compose exec api python -m api.admin assist-on <組織ID>    # 「AIに聞く」を使えるようにする（戻すときは assist-off）
```

招待コードを知っている人は、誰でもその会社に参加できます。漏れたおそれがあれば、作り直してください。
