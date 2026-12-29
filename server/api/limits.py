"""外から届く要求の量を抑える。"""

import ipaddress
import math
import time
from collections.abc import Callable

from fastapi import HTTPException, Request
from fastapi.responses import JSONResponse
from starlette.datastructures import Headers
from starlette.types import ASGIApp, Message, Receive, Scope, Send

BODY_BYTES = 64 * 1024               # アプリとLiveKitからの要求には、これで足りる
CAPTIONS_BODY_BYTES = 4 * 1024 ** 2  # 翻訳エージェントは、字幕を最大200件まとめて送る


class LimitBody:
    """大きすぎる本文を、メモリに読み込む前に断る。"""

    def __init__(self, app: ASGIApp, allowed: Callable[[Scope], int]) -> None:
        self._app, self._allowed = app, allowed

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            return await self._app(scope, receive, send)
        allowed, received = self._allowed(scope), 0
        declared = Headers(scope=scope).get("content-length", "")
        if declared.isdecimal() and int(declared) > allowed:
            response = JSONResponse({"detail": "too_large"}, 413, {"connection": "close"})
            return await response(scope, receive, send)

        async def limited() -> Message:  # 長さを示さずに、少しずつ送られることもある
            nonlocal received
            message = await receive()
            received += len(message.get("body", b""))
            if received > allowed:
                raise HTTPException(413, "too_large", {"connection": "close"})
            return message

        await self._app(scope, limited, send)


def client_address(request: Request) -> str:
    """接続元。Container Appsが確かめて書き足すのは右端だけで、ほかは送り主が自由に書ける。"""
    forwarded = request.headers.getlist("x-forwarded-for")
    value = (forwarded[-1].rpartition(",")[2].strip() if forwarded
             else request.client.host if request.client else "")
    try:
        address = ipaddress.ip_address(value)
    except ValueError:
        return value
    if address.version == 6:  # 1人が、下位64ビットを自由に変えられる
        return str(ipaddress.ip_network((address, 64), strict=False))
    return value


class FailureLimit:
    """失敗が続いた接続元を、しばらく断る。記録はメモリに置くので、APIの台数ごとに数える。"""

    def __init__(self, failures: int = 10, seconds: float = 300,
                 clock: Callable[[], float] = time.monotonic) -> None:
        self._failures, self._seconds, self._clock = failures, seconds, clock
        self._seen: dict[str, tuple[int, float]] = {}  # 接続元ごとの、失敗の回数と数え終わる時刻

    def check(self, address: str) -> None:
        count, until = self._seen.get(address, (0, 0))
        left = until - self._clock()
        if count >= self._failures and left > 0:
            raise HTTPException(429, "too_many_attempts", {"retry-after": str(math.ceil(left))})

    def failed(self, address: str) -> None:
        now = self._clock()
        count, until = self._seen.get(address, (0, 0))
        if until <= now:
            count, until = 0, now + self._seconds
        if len(self._seen) >= 1000:
            self._seen = {a: seen for a, seen in self._seen.items() if seen[1] > now}
        self._seen[address] = count + 1, until
