"""録画ファイルを置くAzure Blob Storage。"""

import datetime

from azure.core.exceptions import ResourceExistsError, ResourceNotFoundError
from azure.storage.blob import BlobSasPermissions, generate_blob_sas
from azure.storage.blob.aio import BlobServiceClient

from .config import StorageConfig

URL_LIFETIME = datetime.timedelta(hours=2)
UPLOAD_LIFETIME = datetime.timedelta(hours=6)  # recorder/main.py の MAX_SECONDS より、十分長くする


class Storage:
    def __init__(self, config: StorageConfig) -> None:
        self._config = config
        official = f"https://{config.account}.blob.core.windows.net"
        self._internal = (config.endpoint or official).rstrip("/")
        self._public = (config.public_endpoint or self._internal).rstrip("/")
        self._service = BlobServiceClient(
            config.endpoint or official,
            credential={"account_name": config.account, "account_key": config.key})
        self._container = self._service.get_container_client(config.container)
        self._ready = False

    async def aclose(self) -> None:
        await self._service.close()

    async def prepare(self) -> None:
        """録画の置き場所を用意する。外部には公開しない。"""
        if not self._ready:
            try:
                await self._container.create_container()
            except ResourceExistsError:
                pass
            self._ready = True

    def url(self, path: str) -> str:
        """その録画だけを、短い間だけ再生できるURL。"""
        return self._signed(self._public, path, BlobSasPermissions(read=True), URL_LIFETIME)

    def upload_url(self, path: str) -> str:
        """録画係が、その録画だけを書き込めるURL。ほかの録画は読めず、書けない。"""
        return self._signed(self._internal, path,
                            BlobSasPermissions(create=True, write=True, delete=True),
                            UPLOAD_LIFETIME)

    def _signed(self, endpoint: str, path: str, permission: BlobSasPermissions,
                lifetime: datetime.timedelta) -> str:
        signature = generate_blob_sas(
            self._config.account, self._config.container, path, account_key=self._config.key,
            permission=permission, expiry=datetime.datetime.now(datetime.UTC) + lifetime,
            protocol="https" if endpoint.startswith("https:") else None)
        return f"{endpoint}/{self._config.container}/{path}?{signature}"

    async def delete_all(self, prefix: str) -> None:
        async for blob in self._container.list_blobs(name_starts_with=prefix):
            try:
                await self._container.delete_blob(blob.name, delete_snapshots="include")
            except ResourceNotFoundError:
                pass
