"""録画係を、Azure Container Appsのジョブとして起動する。

鍵は使わず、APIのコンテナに付けたID（マネージドID）で操作する。
"""

import logging

import aiohttp

from . import azure_identity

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
            token = await azure_identity.token(http, f"{MANAGEMENT}/", self._client_id)
            async with http.post(self._url, headers={"authorization": f"Bearer {token}"}) as r:
                log.info("recorder job started: %s", r.status)
