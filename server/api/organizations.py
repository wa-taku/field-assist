"""組織と、招待コードによる所属。"""

import hashlib
import secrets
import uuid

from psycopg_pool import AsyncConnectionPool

from .auth import Identity

_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"  # 読み間違えやすい 0/O と 1/I を除く


class InvalidInvite(Exception):
    pass


class AlreadyMember(Exception):
    pass


def new_invite() -> str:
    code = "".join(secrets.choice(_ALPHABET) for _ in range(12))
    return "-".join(code[i:i + 4] for i in range(0, 12, 4))


def _hash(invite: str) -> str:
    normalized = "".join(c for c in invite.upper() if c.isalnum())
    return hashlib.sha256(normalized.encode()).hexdigest()


class Organizations:
    def __init__(self, pool: AsyncConnectionPool) -> None:
        self._pool = pool

    async def member(self, user_id: str) -> dict | None:
        async with self._pool.connection() as c:
            return await (await c.execute(
                "SELECT m.user_id, m.name, m.organization_id, o.name AS organization_name "
                "FROM members m JOIN organizations o ON o.id = m.organization_id "
                "WHERE m.user_id = %s", (user_id,))).fetchone()

    async def join(self, identity: Identity, invite: str, name: str) -> None:
        async with self._pool.connection() as c:
            org = await (await c.execute(
                "SELECT id FROM organizations WHERE invite_hash = %s", (_hash(invite),))).fetchone()
            if org is None:
                raise InvalidInvite
            cur = await c.execute(
                "INSERT INTO members (user_id, organization_id, name) VALUES (%s, %s, %s) "
                "ON CONFLICT (user_id) DO NOTHING", (identity.id, org["id"], name))
            if cur.rowcount == 0:
                raise AlreadyMember

    async def may_ask(self, organization_id: str) -> bool:
        """映像の1枚をAIに送ってよい組織か。"""
        async with self._pool.connection() as c:
            row = await (await c.execute(
                "SELECT assist FROM organizations WHERE id = %s", (organization_id,))).fetchone()
        return bool(row and row["assist"])

    # ---- 運営者の操作（api.admin から使う） ----

    async def create(self, name: str) -> tuple[str, str]:
        id, invite = f"o_{uuid.uuid4().hex}", new_invite()
        async with self._pool.connection() as c:
            await c.execute("INSERT INTO organizations (id, name, invite_hash) VALUES (%s, %s, %s)",
                            (id, name, _hash(invite)))
        return id, invite

    async def renew_invite(self, organization_id: str) -> str | None:
        invite = new_invite()
        async with self._pool.connection() as c:
            cur = await c.execute("UPDATE organizations SET invite_hash = %s WHERE id = %s",
                                  (_hash(invite), organization_id))
        return invite if cur.rowcount else None

    async def set_assist(self, organization_id: str, on: bool) -> bool:
        async with self._pool.connection() as c:
            return (await c.execute("UPDATE organizations SET assist = %s WHERE id = %s",
                                    (on, organization_id))).rowcount > 0

    async def remove_member(self, user_id: str) -> bool:
        async with self._pool.connection() as c:
            return (await c.execute("DELETE FROM members WHERE user_id = %s", (user_id,))).rowcount > 0

    async def everyone(self) -> list[dict]:
        async with self._pool.connection() as c:
            return await (await c.execute(
                "SELECT o.id, o.name AS organization, o.assist, m.user_id, m.name FROM organizations o "
                "LEFT JOIN members m ON m.organization_id = o.id ORDER BY o.created_at, m.joined_at"
            )).fetchall()
