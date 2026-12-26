"""配信と参加者の状態をPostgreSQLで管理する。"""

import contextlib
import uuid
from pathlib import Path

from psycopg.rows import dict_row
from psycopg_pool import AsyncConnectionPool

from .auth import User
from .config import Config

SCHEMA = (Path(__file__).parent / "schema.sql").read_text("utf-8")

# 席を使っている参加者。確保したまま接続しなかった席は、時間が過ぎれば空く
_ACTIVE = """(p.state = 'joined' OR
              (p.state = 'reserved' AND p.changed_at > now() - %(reserve)s * interval '1 second'))"""


class NotFound(Exception):
    pass


class Full(Exception):
    pass


class Store:
    def __init__(self, config: Config) -> None:
        self._config = config
        self._pool = AsyncConnectionPool(config.database_url, open=False, min_size=1, max_size=10,
                                         kwargs={"row_factory": dict_row})

    async def open(self) -> None:
        await self._pool.open(wait=True, timeout=30)
        async with self._pool.connection() as c:
            # 複数のAPIが同時に起動しても、表の作成が衝突しないようにする
            await c.execute("SELECT pg_advisory_xact_lock(7001)")
            await c.execute(SCHEMA)

    async def close(self) -> None:
        await self._pool.close()

    @contextlib.asynccontextmanager
    async def exclusive(self, broadcast_id: str):
        """同じ配信に対する処理を、APIが複数動いていても1つずつにする。"""
        async with self._pool.connection() as c:
            await c.execute("SELECT pg_advisory_xact_lock(7002, hashtext(%s))", (broadcast_id,))
            yield

    @property
    def _params(self) -> dict:
        return {"reserve": self._config.reserve_seconds, "grace": self._config.reconnect_seconds}

    async def create(self, user: User, language: str) -> tuple[str, list[str]]:
        """新しい配信を作る。同じ人の終わっていない配信は終了し、そのIDを返す。"""
        broadcast_id = f"b_{uuid.uuid4().hex}"
        async with self._pool.connection() as c:
            await c.execute("SELECT pg_advisory_xact_lock(hashtext(%s))", (user.id,))
            replaced = await (await c.execute(
                "UPDATE broadcasts SET ended_at = now(), end_reason = 'replaced' "
                "WHERE broadcaster_id = %s AND ended_at IS NULL RETURNING id", (user.id,))).fetchall()
            await c.execute(
                "INSERT INTO broadcasts (id, broadcaster_id, broadcaster_name) VALUES (%s, %s, %s)",
                (broadcast_id, user.id, user.name))
            await self._reserve(c, broadcast_id, user, "broadcaster", language)
        return broadcast_id, [r["id"] for r in replaced]

    async def join(self, broadcast_id: str, user: User, language: str) -> str:
        """席を確保して役割を返す。通信が切れた人は、同じ人として入り直せる。"""
        async with self._pool.connection() as c:
            # 配信の行をロックし、2人が同時に押しても1人だけが入れるようにする
            row = await (await c.execute(
                "SELECT broadcaster_id FROM broadcasts WHERE id = %s AND ended_at IS NULL FOR UPDATE",
                (broadcast_id,))).fetchone()
            if row is None:
                raise NotFound
            if row["broadcaster_id"] == user.id:
                await self._reserve(c, broadcast_id, user, "broadcaster", language)
                return "broadcaster"
            others = await (await c.execute(
                f"SELECT count(*) AS n FROM participants p WHERE p.broadcast_id = %(id)s "
                f"AND p.role = 'supporter' AND p.user_id <> %(user)s AND {_ACTIVE}",
                self._params | {"id": broadcast_id, "user": user.id})).fetchone()
            if others["n"] >= self._config.max_supporters:
                raise Full
            await self._reserve(c, broadcast_id, user, "supporter", language)
            return "supporter"

    @staticmethod
    async def _reserve(c, broadcast_id: str, user: User, role: str, language: str) -> None:
        await c.execute(
            "INSERT INTO participants (broadcast_id, user_id, name, role, language, state) "
            "VALUES (%s, %s, %s, %s, %s, 'reserved') "
            "ON CONFLICT (broadcast_id, user_id) DO UPDATE SET name = excluded.name, "
            "language = excluded.language, state = 'reserved', livekit_sid = NULL, "
            "changed_at = now()",
            (broadcast_id, user.id, user.name, role, language))

    async def live(self, user: User) -> list[dict]:
        """一覧に出す配信。配信者が接続しているものだけを返す。"""
        async with self._pool.connection() as c:
            return await (await c.execute(
                f"""SELECT b.id, b.broadcaster_name, b.created_at, me.language,
                           (SELECT count(*) FROM participants p WHERE p.broadcast_id = b.id
                             AND p.role = 'supporter' AND p.user_id <> %(user)s AND {_ACTIVE})
                             < %(max)s AS available
                      FROM broadcasts b
                      JOIN participants me ON me.broadcast_id = b.id AND me.user_id = b.broadcaster_id
                     WHERE b.ended_at IS NULL AND me.state = 'joined' AND b.broadcaster_id <> %(user)s
                     ORDER BY b.created_at DESC LIMIT 100""",
                self._params | {"user": user.id, "max": self._config.max_supporters})).fetchall()

    async def end(self, broadcast_id: str, reason: str, by: str | None = None) -> bool:
        async with self._pool.connection() as c:
            cur = await c.execute(
                "UPDATE broadcasts SET ended_at = now(), end_reason = %(reason)s "
                "WHERE id = %(id)s AND ended_at IS NULL "
                "AND (%(by)s::text IS NULL OR broadcaster_id = %(by)s)",
                {"id": broadcast_id, "reason": reason, "by": by})
            return cur.rowcount > 0

    async def leave(self, broadcast_id: str, user_id: str) -> None:
        async with self._pool.connection() as c:
            await c.execute(
                "UPDATE participants SET state = 'left', changed_at = now() "
                "WHERE broadcast_id = %s AND user_id = %s AND state <> 'left'",
                (broadcast_id, user_id))

    async def connected(self, broadcast_id: str, user_id: str, sid: str) -> None:
        async with self._pool.connection() as c:
            await c.execute(
                "UPDATE participants SET state = 'joined', livekit_sid = %s, changed_at = now() "
                "WHERE broadcast_id = %s AND user_id = %s", (sid, broadcast_id, user_id))

    async def disconnected(self, broadcast_id: str, user_id: str, sid: str) -> None:
        async with self._pool.connection() as c:
            await c.execute(
                "UPDATE participants SET state = 'left', changed_at = now() "
                "WHERE broadcast_id = %s AND user_id = %s AND livekit_sid = %s AND state = 'joined'",
                (broadcast_id, user_id, sid))

    async def abandoned(self) -> list[str]:
        """配信者が接続しなかった、または戻ってこなかった配信。"""
        async with self._pool.connection() as c:
            rows = await (await c.execute(
                """SELECT b.id FROM broadcasts b
                     JOIN participants p ON p.broadcast_id = b.id AND p.user_id = b.broadcaster_id
                    WHERE b.ended_at IS NULL AND (
                      (p.state = 'reserved' AND p.changed_at < now() - %(reserve)s * interval '1 second')
                      OR (p.state = 'left' AND p.changed_at < now() - %(grace)s * interval '1 second'))""",
                self._params)).fetchall()
        return [r["id"] for r in rows]

    async def joined_since(self, seconds: int) -> dict[str, set[str]]:
        """接続中のはずの参加者。直前に変わったものは、通知の行き違いを避けるため除く。"""
        async with self._pool.connection() as c:
            rows = await (await c.execute(
                "SELECT p.broadcast_id, p.user_id FROM participants p "
                "JOIN broadcasts b ON b.id = p.broadcast_id "
                "WHERE b.ended_at IS NULL AND p.state = 'joined' "
                "AND p.changed_at < now() - %s * interval '1 second'", (seconds,))).fetchall()
        result: dict[str, set[str]] = {}
        for r in rows:
            result.setdefault(r["broadcast_id"], set()).add(r["user_id"])
        return result
