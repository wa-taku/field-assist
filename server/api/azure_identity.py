"""鍵を使わずに、コンテナに付けたAzureのID（マネージドID）でつなぐためのトークン。"""

import os

import aiohttp


async def token(http: aiohttp.ClientSession, resource: str, client_id: str) -> str:
    async with http.get(
            os.environ["IDENTITY_ENDPOINT"], raise_for_status=True,
            params={"api-version": "2019-08-01", "resource": resource, "client_id": client_id},
            headers={"X-IDENTITY-HEADER": os.environ["IDENTITY_HEADER"]}) as r:
        return (await r.json())["access_token"]
