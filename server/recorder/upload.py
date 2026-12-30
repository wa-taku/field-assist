"""録画ファイルを、書いた所から保存先（Azure Blob Storage）に送る。"""

import logging

from azure.core.exceptions import AzureError, ResourceNotFoundError
from azure.storage.blob import BlobBlock, ContentSettings
from azure.storage.blob.aio import BlobClient

from .movie import Output

log = logging.getLogger("recorder")


class Upload:
    """送るたびに、そこまでを再生できるファイルにする。途中で落ちても、送った分は残る。"""

    def __init__(self, url: str, output: Output) -> None:
        self.bytes = 0  # 保存先に残っている大きさ
        self._output = output
        # やり直しは、次の回にまとめて行う
        self._blob = BlobClient.from_blob_url(url, retry_total=0, connection_timeout=10,
                                              read_timeout=30)
        self._pending = b""
        self._sent = 0        # 送ったまとまりの数。0番は、ファイルの先頭
        self._head = b""

    async def aclose(self) -> None:
        await self._blob.close()

    async def send(self, everything: bool = False) -> bool:
        """たまった分を送る。失敗したら、次の回で送り直す。すべて送れたらTrue。"""
        self._pending += self._output.take(everything)
        head = self._output.head
        if not self._pending and head == self._head:
            return True
        if not self._pending and not self._sent:  # まだ、再生できるものがない
            return True
        try:
            if head != self._head:
                await self._blob.stage_block(_name(0), head)
            sent = self._sent
            if self._pending:
                sent += 1
                await self._blob.stage_block(_name(sent), self._pending)
            await self._blob.commit_block_list(
                [BlobBlock(_name(i)) for i in range(sent + 1)],
                content_settings=ContentSettings(content_type="video/mp4"))
        except AzureError as e:
            log.warning("failed to send the recording; will retry: %s", e)
            return False
        self.bytes += len(self._pending) + len(head) - len(self._head)
        self._sent, self._head, self._pending = sent, head, b""
        return True

    async def discard(self) -> bool:
        """録っている間に履歴が消されたとき、保存先に残さない。消せたらTrue。"""
        try:
            await self._blob.delete_blob()
        except ResourceNotFoundError:
            pass
        except AzureError as e:
            log.warning("failed to delete the recording; will retry: %s", e)
            return False
        return True


def _name(number: int) -> str:
    return f"{number:06d}"  # すべて同じ長さにする決まり
