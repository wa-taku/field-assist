"""試作用の本人確認。共通のアクセスコードを知っている人に、端末ごとのIDを発行する。

本番ではMicrosoft Entraなどのログインに置き換える。その場合も、ほかのコードが使うのは
current_user() が返す User だけなので、このファイルの差し替えで済む。
"""

import hmac
import time
import uuid
from dataclasses import dataclass

import jwt
from fastapi import HTTPException, Request

SESSION_SECONDS = 30 * 24 * 3600


@dataclass(frozen=True)
class User:
    id: str
    name: str


def sign_in(access_code: str, name: str, *, expected: str, secret: str) -> tuple[User, str]:
    if not hmac.compare_digest(access_code.encode(), expected.encode()):
        raise HTTPException(401, "invalid_access_code")
    user = User(id=f"u_{uuid.uuid4().hex}", name=name)
    now = int(time.time())
    token = jwt.encode({"sub": user.id, "name": name, "iat": now, "exp": now + SESSION_SECONDS},
                       secret, algorithm="HS256")
    return user, token


def current_user(request: Request) -> User:
    scheme, _, token = request.headers.get("authorization", "").partition(" ")
    if scheme.lower() != "bearer":
        raise HTTPException(401, "sign_in_required")
    try:
        claims = jwt.decode(token, request.app.state.config.session_secret, algorithms=["HS256"],
                            options={"require": ["sub", "exp"]})
    except jwt.InvalidTokenError:
        raise HTTPException(401, "sign_in_required") from None
    return User(id=claims["sub"], name=claims.get("name", ""))
