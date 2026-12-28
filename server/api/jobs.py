"""録画係を、Azure Container Appsのジョブとして起動する。

鍵は使わず、APIのコンテナに付けたID（マネージドID）で操作する。
"""

import logging
import os

import aiohttp

log = logging.getLogger("jobs")

MANAGEMENT = "https://management.azure.com"
VERSION = "2025-01-01"


class RecorderJob:
    def __init__(self, job_id: str, client_id: str) -> None:
        self._url = f"{MANAGEMENT}{job_id}/start?api-version={VERSION}"
        self._client_id = client_id

    async def start(self) -> None:
        async with aiohttp.ClientSession(
                timeout=aiohttp.ClientTimeout(total=15), raise_for_status=True) as http:
            async with http.get(os.environ["IDENTITY_ENDPOINT"], params={
                    "api-version": "2019-08-01", "resource": f"{MANAGEMENT}/",
                    "client_id": self._client_id},
                    headers={"X-IDENTITY-HEADER": os.environ["IDENTITY_HEADER"]}) as r:
                token = (await r.json())["access_token"]
            async with http.post(self._url, headers={"authorization": f"Bearer {token}"}) as r:
                log.info("recorder job started: %s", r.status)
