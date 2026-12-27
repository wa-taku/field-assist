"""Azure Container Appsから、鍵ファイルを使わずにGoogle Cloudへ接続する。

コンテナに付けたAzureのIDを示すと、Googleが短い間だけ使える権限を返す（Workload Identity連携）。
Googleのライブラリは、ここで作る設定ファイルに従って、必要になるたびに自動でこのやり取りをする。
"""

import json
import os
import tempfile
from collections.abc import MutableMapping
from urllib.parse import urlencode


def configure(env: MutableMapping[str, str] = os.environ) -> None:
    """GOOGLE_FEDERATION_PROVIDER があれば、Googleのライブラリが読む設定ファイルを用意する。"""
    provider = env.get("GOOGLE_FEDERATION_PROVIDER", "").strip()
    if not provider:
        return

    def need(name: str) -> str:
        if not (value := env.get(name, "").strip()):
            raise RuntimeError(f"環境変数 {name} が設定されていません")
        return value

    # Container Appsが用意する、AzureのIDのトークンをもらう窓口
    query = urlencode({"api-version": "2019-08-01", "client_id": need("AZURE_CLIENT_ID"),
                       "resource": need("GOOGLE_FEDERATION_AUDIENCE")})
    config = {
        "type": "external_account",
        "audience": f"//iam.googleapis.com/{provider}",
        "subject_token_type": "urn:ietf:params:oauth:token-type:jwt",
        "token_url": "https://sts.googleapis.com/v1/token",
        "service_account_impersonation_url":
            "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/"
            f"{need('GOOGLE_SERVICE_ACCOUNT')}:generateAccessToken",
        "credential_source": {
            "url": f"{need('IDENTITY_ENDPOINT')}?{query}",
            "headers": {"X-IDENTITY-HEADER": need("IDENTITY_HEADER")},
            "format": {"type": "json", "subject_token_field_name": "access_token"}}}
    # mkstempのファイルは、作った本人だけが読める
    fd, path = tempfile.mkstemp(prefix="google-", suffix=".json")
    with os.fdopen(fd, "w") as f:
        json.dump(config, f)
    env["GOOGLE_APPLICATION_CREDENTIALS"] = path
