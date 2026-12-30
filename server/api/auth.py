"""本人確認。

本番: Microsoft Entra External ID が発行したアクセストークンを確かめる。
開発: 共通のアクセスコードを知っている人に、端末ごとのIDを発行する。
"""

import asyncio
import hashlib
import hmac
import logging
import math
import time
import uuid
from collections.abc import Awaitable, Callable
from dataclasses import dataclass

import aiohttp
import jwt
from fastapi import HTTPException, Request

from .config import EntraConfig

log = logging.getLogger("auth")

SESSION_SECONDS = 30 * 24 * 3600
KEY_REFRESH_SECONDS = 60  # 署名の公開鍵を、これより短い間隔では取りに行かない
KEY_LIFE_SECONDS = 24 * 3600  # 無効になった鍵を信じ続けないように、この時間で取り直す
SCOPE = "access"  # APIのアプリ登録で公開するスコープ名
DEFAULT_ORGANIZATION = "default"  # 開発用のログインでは、全員が同じ組織になる


@dataclass(frozen=True)
class User:
    id: str
    name: str
    organization_id: str


@dataclass(frozen=True)
class Identity:
    """本人確認だけが済んだ状態。どの組織の人かは、まだ分からない。"""

    id: str
    name: str


class InvalidToken(Exception):
    pass


async def _get_json(url: str) -> dict:
    timeout = aiohttp.ClientTimeout(total=10)
    async with aiohttp.ClientSession(timeout=timeout, trust_env=True) as http, http.get(url) as r:
        r.raise_for_status()
        return await r.json()


class EntraVerifier:
    def __init__(self, config: EntraConfig,
                 fetch: Callable[[str], Awaitable[dict]] = _get_json) -> None:
        self._config, self._fetch = config, fetch
        self._issuer = ""
        self._keys: dict[str, jwt.PyJWK] = {}
        self._fetched_at = self._asked_at = -math.inf
        self._lock = asyncio.Lock()

    async def verify(self, token: str) -> Identity:
        try:
            key = await self._key(jwt.get_unverified_header(token).get("kid", ""))
            claims = jwt.decode(
                token, key, algorithms=["RS256"], audience=self._config.api_client_id,
                issuer=self._issuer, leeway=60,
                options={"require": ["exp", "iss", "aud", "oid", "tid"]})
        except jwt.InvalidTokenError as e:
            raise InvalidToken(str(e)) from None
        # 人がサインインして得たトークンだけを受け付ける（アプリ単独のトークンにはscpがない）
        if claims["tid"] != self._config.tenant_id or SCOPE not in claims.get("scp", "").split():
            raise InvalidToken("wrong tenant or scope")
        # EntraのIDは、LiveKitやほかの参加者にそのまま見せない
        digest = hashlib.sha256(f"{claims['tid']}/{claims['oid']}".encode()).hexdigest()
        return Identity(id=f"u_{digest[:32]}", name=str(claims.get("name") or "")[:40])

    async def _key(self, kid: str) -> jwt.PyJWK:
        if self._outdated(kid):
            async with self._lock:
                # でたらめな鍵のIDを送られても、問い合わせを繰り返さない
                if self._outdated(kid) and time.monotonic() - self._asked_at >= KEY_REFRESH_SECONDS:
                    try:
                        await self._refresh()
                    except (aiohttp.ClientError, TimeoutError) as e:
                        if kid not in self._keys:
                            raise
                        self._asked_at = time.monotonic()  # しばらくは、前の鍵で確かめる
                        log.warning("using the previous signing keys: %s", e)
        try:
            return self._keys[kid]
        except KeyError:
            raise InvalidToken("unknown key") from None

    def _outdated(self, kid: str) -> bool:
        return kid not in self._keys or time.monotonic() - self._fetched_at >= KEY_LIFE_SECONDS

    async def _refresh(self) -> None:
        metadata = await self._fetch(self._config.discovery_url)
        keys = await self._fetch(metadata["jwks_uri"])
        self._issuer = metadata["issuer"]
        self._keys = {k["kid"]: jwt.PyJWK(k, algorithm="RS256") for k in keys["keys"]}
        self._fetched_at = self._asked_at = time.monotonic()


def sign_in(access_code: str, name: str, *, expected: str, secret: str) -> tuple[Identity, str]:
    if not hmac.compare_digest(access_code.encode(), expected.encode()):
        raise HTTPException(401, "invalid_access_code")
    identity = Identity(id=f"u_{uuid.uuid4().hex}", name=name)
    now = int(time.time())
    token = jwt.encode({"sub": identity.id, "name": name, "iat": now, "exp": now + SESSION_SECONDS},
                       secret, algorithm="HS256")
    return identity, token


async def current_identity(request: Request) -> Identity:
    scheme, _, token = request.headers.get("authorization", "").partition(" ")
    if scheme.lower() != "bearer":
        raise HTTPException(401, "sign_in_required")
    try:
        if verifier := request.app.state.entra:
            return await verifier.verify(token)
        claims = jwt.decode(token, request.app.state.config.session_secret, algorithms=["HS256"],
                            options={"require": ["sub", "exp"]})
    except (InvalidToken, jwt.InvalidTokenError):
        raise HTTPException(401, "sign_in_required") from None
    return Identity(id=claims["sub"], name=claims.get("name", ""))


async def current_user(request: Request) -> User:
    """組織に所属している人だけを通す。"""
    identity = await current_identity(request)
    if not request.app.state.entra:
        return User(identity.id, identity.name, DEFAULT_ORGANIZATION)
    member = await request.app.state.organizations.member(identity.id)
    if member is None:
        raise HTTPException(403, "organization_required")
    return User(identity.id, member["name"], member["organization_id"])
