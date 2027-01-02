"""配信・参加者・録画・字幕の記録をPostgreSQLで管理する。"""

import contextlib
import logging
import uuid
from dataclasses import dataclass
from pathlib import Path

from psycopg import AsyncConnection
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from psycopg_pool import AsyncConnectionPool

from agent import languages

from .auth import User
from .config import Config

log = logging.getLogger("store")

SCHEMA = (Path(__file__).parent / "schema.sql").read_text("utf-8")

# 席を使っている参加者。確保したまま接続しなかった席は、時間が過ぎれば空く
_ACTIVE = """(p.state = 'joined' OR
              (p.state = 'reserved' AND p.changed_at > now() - %(reserve)s * interval '1 second'))"""

# 通話を続けている参加者。通信が切れただけの人は、戻ってくるまでの間も数える（自分で出た人は数えない）
_HOLDING = f"""({_ACTIVE} OR (p.state = 'left' AND p.livekit_sid IS NOT NULL
              AND p.changed_at > now() - %(grace)s * interval '1 second'))"""

# 録画・字幕を残す設定で、まだ期限が来ていないか。通話中と、日数がNULLのものには期限がない
_KEPT = """(b.keep_{0} AND (b.ended_at IS NULL OR b.{0}_days IS NULL
            OR b.ended_at + b.{0}_days * interval '1 day' > now()))"""
_RECORDING_KEPT = _KEPT.format("recording")
_CAPTIONS_KEPT = _KEPT.format("captions")
_HAS_RECORDING = f"""({_RECORDING_KEPT}
    AND EXISTS (SELECT 1 FROM recordings r WHERE r.broadcast_id = b.id))"""
_HAS_CAPTIONS = f"""({_CAPTIONS_KEPT}
    AND EXISTS (SELECT 1 FROM captions c WHERE c.broadcast_id = b.id))"""

WAIT_SECONDS = 5  # データベースにつながるのを待つ時間。アプリは15秒で諦めるので、その前に断る

CONNECTIONS_PER_CALL = 6  # 次の発言のための接続を待たせておく通話が、Geminiに同時に開く接続の、ほぼ最大
MAX_REPORT_ATTEMPTS = 3
# 作りかけのまま止まったもの（APIが落ちたなど）と、失敗したものを、やり直すまでの時間
_REPORT_LOST = "(r.state = 'working' AND r.changed_at < now() - interval '5 minutes')"
_REPORT_RETRY = f"""(r.attempts < {MAX_REPORT_ATTEMPTS} AND ({_REPORT_LOST}
    OR (r.state = 'failed' AND r.changed_at < now() - interval '1 minute')))"""

MAX_FAILED_RECORDINGS = 3  # 設定の誤りなどで録画が失敗し続けるとき、やり直しを止める回数


class NotFound(Exception):
    pass


class Full(Exception):
    pass


class TranslationFull(Exception):
    """翻訳できる通話の数が、上限に達している。"""


@dataclass(frozen=True)
class Retention:
    """録画と字幕を残すか、終了から何日残すか。日数がNoneなら自動では消さない。"""

    recording: bool = False
    recording_days: int | None = None
    captions: bool = False
    captions_days: int | None = None


@dataclass(frozen=True)
class Seat:
    role: str
    retention: Retention


@dataclass(frozen=True)
class RecordingPlan:
    start: bool  # 始めてよい（2人がそろっていて、まだ録画していない）
    keep: bool   # 続けてよい（短い切断では止めない）
    unclaimed: float | None  # 頼んだ録画が、引き受けられずに待っている秒数


async def open_pool(database_url: str) -> AsyncConnectionPool:
    pool = AsyncConnectionPool(
        database_url, open=False, min_size=1, max_size=10,
        # データベースが切り替わると、手元の接続は切れている。渡す前に確かめて、つなぎ直す
        check=AsyncConnectionPool.check_connection,
        timeout=WAIT_SECONDS,
        # つなぎ直しの間隔は倍々に延びる。既定（5分）のままだと、データベースが戻った後も、
        # 止まっていたのと同じくらいの間、使えないことがある
        reconnect_timeout=WAIT_SECONDS,
        kwargs={"row_factory": dict_row, "connect_timeout": WAIT_SECONDS,
                "tcp_user_timeout": 1000 * WAIT_SECONDS})  # 相手が黙って消えたとき、待ち続けない
    await pool.open(wait=True, timeout=30)
    async with pool.connection() as c:
        # 複数のAPIが同時に起動しても、表の作成が衝突しないようにする
        await c.execute("SELECT pg_advisory_xact_lock(7001)")
        await c.execute(SCHEMA)
    return pool


class Store:
    def __init__(self, config: Config, pool: AsyncConnectionPool) -> None:
        self._config, self._pool = config, pool

    @contextlib.asynccontextmanager
    async def exclusive(self, broadcast_id: str):
        """同じ配信に対する処理を、APIが複数動いていても1つずつにする。

        中でDBを使うときは、渡された接続を使うこと（別の接続を取ると、待ち合いになりうる）。
        """
        async with self._pool.connection() as c:
            await c.execute("SELECT pg_advisory_xact_lock(7002, hashtext(%s))", (broadcast_id,))
            yield c

    @property
    def _params(self) -> dict:
        return {"reserve": self._config.reserve_seconds, "grace": self._config.reconnect_seconds}

    # ---- 配信と入室 ----

    async def create(self, user: User, language: str, retention: Retention = Retention(),
                     portrait: bool = False, scene: str | None = None,
                     topic: str = "") -> tuple[str, list[str]]:
        """新しい配信を作る。同じ人の終わっていない配信は終了し、そのIDを返す。"""
        broadcast_id = f"b_{uuid.uuid4().hex}"
        async with self._pool.connection() as c:
            await c.execute("SELECT pg_advisory_xact_lock(hashtext(%s))", (user.id,))
            replaced = await (await c.execute(
                "UPDATE broadcasts SET ended_at = now(), end_reason = 'replaced', topic = '' "
                "WHERE broadcaster_id = %s AND ended_at IS NULL RETURNING id", (user.id,))).fetchall()
            await c.execute(
                "INSERT INTO broadcasts (id, organization_id, broadcaster_id, broadcaster_name, "
                "portrait, keep_recording, recording_days, keep_captions, captions_days, "
                "scene, topic) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (broadcast_id, user.organization_id, user.id, user.name, portrait,
                 retention.recording, retention.recording_days,
                 retention.captions, retention.captions_days, scene, topic))
            await self._reserve(c, broadcast_id, user, "broadcaster", language)
        return broadcast_id, [r["id"] for r in replaced]

    async def join(self, broadcast_id: str, user: User, language: str) -> Seat:
        """席を確保する。通信が切れた人は、同じ人として入り直せる。"""
        async with self._pool.connection() as c:
            # 配信の行をロックし、2人が同時に押しても1人だけが入れるようにする
            row = await (await c.execute(
                "SELECT * FROM broadcasts WHERE id = %s AND organization_id = %s "
                "AND ended_at IS NULL FOR UPDATE",
                (broadcast_id, user.organization_id))).fetchone()
            if row is None:
                raise NotFound
            role = "broadcaster" if row["broadcaster_id"] == user.id else "supporter"
            if role == "supporter":
                others = await (await c.execute(
                    f"SELECT count(*) AS n FROM participants p WHERE p.broadcast_id = %(id)s "
                    f"AND p.role = 'supporter' AND p.user_id <> %(user)s AND {_ACTIVE}",
                    self._params | {"id": broadcast_id, "user": user.id})).fetchone()
                if others["n"] >= self._config.max_supporters:
                    raise Full
                await self._check_translation(c, broadcast_id, row["broadcaster_id"], language)
            await self._reserve(c, broadcast_id, user, role, language)
        return Seat(role, Retention(row["keep_recording"], row["recording_days"],
                                    row["keep_captions"], row["captions_days"]))

    async def _check_translation(self, c: AsyncConnection, broadcast_id: str,
                                 broadcaster_id: str, language: str) -> None:
        """この支援者が入ると、翻訳できる通話の数を超えるなら断る。

        1組でも超えると、Geminiへの接続が足りなくなり、すでに通話している人の訳まで抜けるため。
        """
        limit = self._config.max_translated_calls
        if not limit:
            return
        broadcaster = await (await c.execute(
            "SELECT language FROM participants WHERE broadcast_id = %s AND user_id = %s",
            (broadcast_id, broadcaster_id))).fetchone()
        if languages.base(broadcaster["language"]) == languages.base(language):
            return  # 同じ言語なら翻訳しない
        # 別々の配信に同時に入っても、上限を超えないように、数えて席を取り終わるまで1人ずつにする
        await c.execute("SELECT pg_advisory_xact_lock(7003)")
        calls = await self._translated_calls(c)
        if broadcast_id not in calls and len(calls) >= limit:
            log.warning("refused a supporter: %d translated calls, limit %d", len(calls), limit)
            raise TranslationFull

    async def _translated_calls(self, c: AsyncConnection, only: str | None = None) -> set[str]:
        """違う言語の人が話している（翻訳を使っている）配信。"""
        rows = await (await c.execute(
            f"""SELECT p.broadcast_id, array_agg(p.language) AS languages
                  FROM participants p JOIN broadcasts b ON b.id = p.broadcast_id
                 WHERE b.ended_at IS NULL AND {_HOLDING}
                   AND (%(only)s::text IS NULL OR b.id = %(only)s)
                 GROUP BY p.broadcast_id HAVING count(*) > 1""",
            self._params | {"only": only})).fetchall()
        return {r["broadcast_id"] for r in rows
                if len({languages.base(code) for code in r["languages"]}) > 1}

    async def has_room(self) -> bool:
        """すべての通話が、次の発言のための接続を待たせておいても、Geminiの上限に収まるか。"""
        if not (limit := self._config.gemini_connections):
            return True
        async with self._pool.connection() as c:
            return len(await self._translated_calls(c)) * CONNECTIONS_PER_CALL <= limit

    async def needs_translation(self, c: AsyncConnection, broadcast_id: str) -> bool:
        return broadcast_id in await self._translated_calls(c, broadcast_id)

    @staticmethod
    async def _reserve(c: AsyncConnection, broadcast_id: str, user: User, role: str,
                       language: str) -> None:
        await c.execute(
            "INSERT INTO participants (broadcast_id, user_id, name, role, language, state) "
            "VALUES (%s, %s, %s, %s, %s, 'reserved') "
            "ON CONFLICT (broadcast_id, user_id) DO UPDATE SET name = excluded.name, "
            "language = excluded.language, state = 'reserved', livekit_sid = NULL, "
            "changed_at = now()",
            (broadcast_id, user.id, user.name, role, language))

    async def live(self, user: User) -> list[dict]:
        """一覧に出す配信。同じ組織の、配信者が接続しているものだけを返す。"""
        limit = self._config.max_translated_calls
        async with self._pool.connection() as c:
            calls = await self._translated_calls(c) if limit else set()
            rows = await (await c.execute(
                f"""SELECT b.id, b.broadcaster_name, b.created_at, b.keep_recording, b.keep_captions,
                           me.language,
                           (SELECT count(*) FROM participants p WHERE p.broadcast_id = b.id
                             AND p.role = 'supporter' AND p.user_id <> %(user)s AND {_ACTIVE})
                             < %(max)s AS available
                      FROM broadcasts b
                      JOIN participants me ON me.broadcast_id = b.id AND me.user_id = b.broadcaster_id
                     WHERE b.ended_at IS NULL AND me.state = 'joined' AND b.broadcaster_id <> %(user)s
                       AND b.organization_id = %(org)s
                     ORDER BY b.created_at DESC LIMIT 100""",
                self._params | {"user": user.id, "org": user.organization_id,
                                "max": self._config.max_supporters})).fetchall()
        return [r | {"can_translate": not limit or len(calls) < limit or r["id"] in calls}
                for r in rows]

    async def end(self, broadcast_id: str, reason: str, by: str | None = None) -> bool:
        async with self._pool.connection() as c:
            cur = await c.execute(
                "UPDATE broadcasts SET ended_at = now(), end_reason = %(reason)s, topic = '' "
                "WHERE id = %(id)s AND ended_at IS NULL "
                "AND (%(by)s::text IS NULL OR broadcaster_id = %(by)s)",
                {"id": broadcast_id, "reason": reason, "by": by})
            return cur.rowcount > 0

    async def ended(self, ids: set[str]) -> list[str]:
        """このうち、終わった配信。別の環境で作られた、知らないIDは含めない。"""
        async with self._pool.connection() as c:
            rows = await (await c.execute(
                "SELECT id FROM broadcasts WHERE id = ANY(%s) AND ended_at IS NOT NULL",
                (list(ids),))).fetchall()
        return [r["id"] for r in rows]

    async def leave(self, broadcast_id: str, user_id: str, *, by_choice: bool = False) -> None:
        """by_choice: 自分で通話を終えた。戻ってくるのを待たず、翻訳の枠をすぐ次の人に渡す。"""
        async with self._pool.connection() as c:
            await c.execute(
                "UPDATE participants SET state = 'left', changed_at = now(), "
                "livekit_sid = CASE WHEN %(by_choice)s THEN NULL ELSE livekit_sid END "
                "WHERE broadcast_id = %(id)s AND user_id = %(user)s "
                "AND (state <> 'left' OR %(by_choice)s)",
                {"id": broadcast_id, "user": user_id, "by_choice": by_choice})

    async def connected(self, broadcast_id: str, user_id: str, sid: str) -> bool:
        """ルームに入った。

        通信が切れていた間や、つなぐのが遅れた間に、席がほかの支援者で埋まっていたら、Falseを返す。
        """
        async with self._pool.connection() as c:
            params = self._params | {"id": broadcast_id, "user": user_id, "sid": sid,
                                     "max": self._config.max_supporters}
            # joinと同じ行をロックし、席を次の人に渡す処理と重ならないようにする
            await c.execute("SELECT 1 FROM broadcasts WHERE id = %(id)s FOR UPDATE", params)
            cur = await c.execute(
                f"""UPDATE participants me SET state = 'joined', livekit_sid = %(sid)s,
                           changed_at = now(), joined_at = coalesce(joined_at, now())
                     WHERE broadcast_id = %(id)s AND user_id = %(user)s
                       AND (role = 'broadcaster' OR state = 'joined' OR
                            (SELECT count(*) FROM participants p WHERE p.broadcast_id = %(id)s
                              AND p.role = 'supporter' AND p.user_id <> %(user)s AND {_ACTIVE})
                            < %(max)s)""", params)
            if cur.rowcount:
                return True
            # 参加者でないもの（翻訳エージェント、録画係、別の環境の人）には、席がない
            row = await (await c.execute(
                "SELECT 1 FROM participants WHERE broadcast_id = %(id)s AND user_id = %(user)s",
                params)).fetchone()
        return row is None

    async def disconnected(self, broadcast_id: str, user_id: str, sid: str) -> None:
        async with self._pool.connection() as c:
            await c.execute(
                "UPDATE participants SET state = 'left', changed_at = now() "
                "WHERE broadcast_id = %s AND user_id = %s AND livekit_sid = %s AND state = 'joined'",
                (broadcast_id, user_id, sid))

    # ---- 見回り ----

    async def seats(self) -> dict[str, list[dict]]:
        """終わっていない配信ごとの参加者。settledは、状態が変わってから時間がたっているもの。"""
        async with self._pool.connection() as c:
            rows = await (await c.execute(
                "SELECT p.broadcast_id, p.user_id, p.state, "
                "p.changed_at < now() - %s * interval '1 second' AS settled "
                "FROM participants p JOIN broadcasts b ON b.id = p.broadcast_id "
                "WHERE b.ended_at IS NULL", (self._config.settle_seconds,))).fetchall()
        result: dict[str, list[dict]] = {}
        for r in rows:
            result.setdefault(r["broadcast_id"], []).append(r)
        return result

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

    # ---- 録画 ----

    async def broadcasts_to_record(self) -> list[str]:
        """録画の様子を見る必要がある配信。終わった後も、保存が済むまでは見る。"""
        async with self._pool.connection() as c:
            rows = await (await c.execute(
                "SELECT id FROM broadcasts WHERE keep_recording AND ended_at IS NULL "
                "UNION SELECT broadcast_id FROM recordings WHERE state IN ('recording', 'stopping')"
            )).fetchall()
        return [r["id"] for r in rows]

    async def recording_plan(self, c: AsyncConnection, broadcast_id: str) -> RecordingPlan | None:
        row = await (await c.execute(
            """SELECT b.ended_at IS NULL AS live,
                      (SELECT count(*) FROM recordings r
                        WHERE r.broadcast_id = b.id AND r.state = 'failed') AS failures,
                      EXISTS (SELECT 1 FROM recordings r WHERE r.broadcast_id = b.id
                        AND r.state IN ('recording', 'stopping')) AS running,
                      (SELECT extract(epoch FROM now() - min(r.started_at))::float
                         FROM recordings r WHERE r.broadcast_id = b.id
                          AND r.state = 'recording' AND r.claimed_at IS NULL) AS unclaimed,
                      EXISTS (SELECT 1 FROM participants p WHERE p.broadcast_id = b.id
                        AND p.role = 'broadcaster' AND p.state = 'joined') AS broadcaster,
                      EXISTS (SELECT 1 FROM participants p WHERE p.broadcast_id = b.id
                        AND p.role = 'supporter' AND p.state = 'joined') AS supporter,
                      EXISTS (SELECT 1 FROM participants p WHERE p.broadcast_id = b.id
                        AND p.role = 'supporter' AND p.joined_at IS NOT NULL
                        AND p.changed_at > now() - %(grace)s * interval '1 second') AS recent
                 FROM broadcasts b WHERE b.id = %(id)s AND b.keep_recording""",
            self._params | {"id": broadcast_id})).fetchone()
        if row is None:
            return None
        return RecordingPlan(
            start=(row["live"] and row["broadcaster"] and row["supporter"]
                   and not row["running"] and row["failures"] < MAX_FAILED_RECORDINGS),
            keep=row["live"] and (row["supporter"] or row["recent"]),
            unclaimed=row["unclaimed"])

    async def request_recording(self, c: AsyncConnection, broadcast_id: str) -> None:
        """録画を頼む。録画係が引き受けると始まる。"""
        name = uuid.uuid4().hex
        await c.execute(
            "INSERT INTO recordings (id, broadcast_id, path, state) VALUES (%s, %s, %s, 'recording')",
            (f"rec_{name}", broadcast_id, f"{broadcast_id}/{name}.mp4"))

    async def claim_recording(self) -> dict | None:
        """まだ誰も引き受けていない録画を1つ渡す。同時に聞かれても、同じものは渡さない。"""
        async with self._pool.connection() as c:
            return await (await c.execute(
                """UPDATE recordings SET claimed_at = now(), seen_at = now(), started_at = now()
                     FROM broadcasts b
                    WHERE recordings.id = (
                            SELECT r.id FROM recordings r JOIN broadcasts l ON l.id = r.broadcast_id
                             WHERE r.state = 'recording' AND r.claimed_at IS NULL
                               AND l.ended_at IS NULL
                             ORDER BY r.started_at LIMIT 1 FOR UPDATE OF r SKIP LOCKED)
                      AND b.id = recordings.broadcast_id
                RETURNING recordings.id, recordings.broadcast_id, recordings.path,
                          b.broadcaster_id, b.portrait""")).fetchone()

    async def report_recording(self, id: str, state: str, seconds: float,
                               size: int) -> tuple[str, bool]:
        """録画係からの知らせを記録し、配信のIDと、録画を続けてよいかを返す。

        落ちたとみなした録画でも、録画係が無事だったときは、最後の長さと大きさに直す。
        """
        async with self._pool.connection() as c:
            row = await (await c.execute(
                """UPDATE recordings SET seen_at = now(), seconds = %(seconds)s, bytes = %(size)s,
                          state = CASE WHEN %(state)s = 'recording' THEN state ELSE %(state)s END
                    WHERE id = %(id)s RETURNING broadcast_id, state""",
                {"id": id, "state": state, "seconds": seconds, "size": size})).fetchone()
        if row is None:
            raise NotFound
        return row["broadcast_id"], row["state"] == "recording"

    async def stop_recordings(self, c: AsyncConnection, broadcast_id: str) -> None:
        """録画係に、次に様子を知らせてきたときに終わらせる。引き受ける前なら、取り下げる。"""
        await c.execute(
            """UPDATE recordings
                  SET state = CASE WHEN claimed_at IS NULL THEN 'failed' ELSE 'stopping' END
                WHERE broadcast_id = %s AND state = 'recording'""", (broadcast_id,))

    async def lose_recordings(self, c: AsyncConnection, broadcast_id: str,
                              seconds: float) -> list[dict]:
        """知らせが途絶えた録画を終わったものとし、その一覧を返す。保存先に送った分は再生できる。"""
        return await (await c.execute(
            """UPDATE recordings
                  SET state = CASE WHEN coalesce(bytes, 0) > 0 THEN 'saved' ELSE 'failed' END
                WHERE broadcast_id = %s
                  AND (state = 'stopping' OR state = 'recording' AND claimed_at IS NOT NULL)
                  AND coalesce(seen_at, started_at) < now() - %s * interval '1 second'
            RETURNING id, state""", (broadcast_id, seconds))).fetchall()

    async def expired_recordings(self) -> list[str]:
        async with self._pool.connection() as c:
            rows = await (await c.execute(
                f"""SELECT b.id FROM broadcasts b
                     WHERE b.ended_at IS NOT NULL AND NOT {_RECORDING_KEPT}
                       AND EXISTS (SELECT 1 FROM recordings r WHERE r.broadcast_id = b.id)
                       AND NOT EXISTS (SELECT 1 FROM recordings r WHERE r.broadcast_id = b.id
                                        AND r.state IN ('recording', 'stopping'))""")).fetchall()
        return [r["id"] for r in rows]

    async def forget_recordings(self, broadcast_id: str) -> None:
        async with self._pool.connection() as c:
            await c.execute("DELETE FROM recordings WHERE broadcast_id = %s", (broadcast_id,))

    # ---- 翻訳に伝えること ----

    async def context(self, broadcast_id: str) -> dict:
        async with self._pool.connection() as c:
            row = await (await c.execute(
                "SELECT scene, topic FROM broadcasts WHERE id = %s", (broadcast_id,))).fetchone()
        if row is None:
            raise NotFound
        return dict(row)

    # ---- AIへの質問 ----

    async def ask(self, broadcast_id: str, user: User, limit: int) -> dict:
        """通話中の支援者かを確かめて1回と数え、答えるのに要ることを返す。"""
        async with self._pool.connection() as c:
            row = await (await c.execute(
                f"""SELECT b.scene, b.broadcaster_id, b.questions, p.language
                      FROM broadcasts b JOIN participants p ON p.broadcast_id = b.id
                     WHERE b.id = %(id)s AND b.organization_id = %(org)s AND b.ended_at IS NULL
                       AND p.user_id = %(user)s AND p.role = 'supporter' AND {_ACTIVE}
                       FOR UPDATE OF b""",
                self._params | {"id": broadcast_id, "org": user.organization_id,
                                "user": user.id})).fetchone()
            if row is None:
                raise NotFound
            if row["questions"] >= limit:
                raise Full
            await c.execute("UPDATE broadcasts SET questions = questions + 1 WHERE id = %s",
                            (broadcast_id,))
        return row

    async def ask_alone(self, user: User, limit: int, heard: bool = False) -> None:
        """通話をしていない人の、今日の質問を1回と数える。日は、日本時間で変わる。

        heardなら、質問ではなく、声を文字にした回数として数える。
        """
        async with self._pool.connection() as c:
            counted = await (await c.execute(
                f"""INSERT INTO solo_questions AS q (user_id, day, count, heard)
                   VALUES (%(user)s, (now() AT TIME ZONE 'Asia/Tokyo')::date,
                           %(asked)s, %(heard)s)
                   ON CONFLICT (user_id) DO UPDATE
                      SET day = excluded.day,
                          count = excluded.count
                                + CASE WHEN q.day = excluded.day THEN q.count ELSE 0 END,
                          heard = excluded.heard
                                + CASE WHEN q.day = excluded.day THEN q.heard ELSE 0 END
                    WHERE q.day <> excluded.day
                       OR q.{"heard" if heard else "count"} < %(limit)s
                   RETURNING count""",
                {"user": user.id, "limit": limit, "asked": int(not heard),
                 "heard": int(heard)})).fetchone()
        if counted is None:
            raise Full

    # ---- 字幕 ----

    async def keeps_captions(self, c: AsyncConnection, broadcast_id: str) -> bool:
        row = await (await c.execute(
            "SELECT keep_captions FROM broadcasts WHERE id = %s", (broadcast_id,))).fetchone()
        return bool(row and row["keep_captions"])

    async def save_captions(self, broadcast_id: str, captions: list[dict]) -> None:
        """字幕を残す設定の配信だけに保存する。同じIDの字幕は、新しい内容で置き換える。"""
        async with self._pool.connection() as c:
            kept = await (await c.execute(
                f"SELECT 1 FROM broadcasts b WHERE b.id = %s AND {_CAPTIONS_KEPT} FOR SHARE",
                (broadcast_id,))).fetchone()
            if kept is None:
                return
            async with c.cursor() as cur:
                await cur.executemany(
                    "INSERT INTO captions (broadcast_id, id, speaker, source_language, language, "
                    "source, translation, terms, spoken_at) VALUES (%(broadcast)s, %(id)s, "
                    "%(speaker)s, %(source_language)s, %(language)s, %(source)s, %(translation)s, "
                    "%(terms)s, to_timestamp(%(spoken_at)s)) "
                    "ON CONFLICT (broadcast_id, id) DO UPDATE SET source = excluded.source, "
                    "translation = excluded.translation, terms = excluded.terms",
                    [x | {"broadcast": broadcast_id, "terms": Jsonb(x["terms"])} for x in captions])

    async def purge_captions(self) -> None:
        async with self._pool.connection() as c:
            await c.execute(
                f"DELETE FROM captions c USING broadcasts b WHERE b.id = c.broadcast_id "
                f"AND b.ended_at IS NOT NULL AND NOT {_CAPTIONS_KEPT}")
            await c.execute(
                f"DELETE FROM reports r USING broadcasts b WHERE b.id = r.broadcast_id "
                f"AND NOT {_CAPTIONS_KEPT}")

    # ---- 要約と作業報告 ----

    async def claim_report(self) -> dict | None:
        """まとめる通話を1つ選び、作業中にする。APIが複数動いていても、同じものは渡さない。

        この機能を入れる前の通話をまとめて処理しないように、終わって1日以内のものだけにする。
        """
        async with self._pool.connection() as c:
            return await (await c.execute(
                f"""WITH claimed AS (
                      INSERT INTO reports AS r (broadcast_id, state)
                      SELECT b.id, 'working' FROM broadcasts b
                        LEFT JOIN reports r ON r.broadcast_id = b.id
                       WHERE b.ended_at < now() - %s * interval '1 second'
                         AND b.ended_at > now() - interval '1 day'
                         AND {_HAS_CAPTIONS}
                         AND (r.broadcast_id IS NULL OR {_REPORT_RETRY})
                       ORDER BY b.ended_at LIMIT 1
                      ON CONFLICT (broadcast_id) DO UPDATE
                         SET state = 'working', attempts = r.attempts + 1, changed_at = now()
                       WHERE {_REPORT_RETRY}
                      RETURNING r.broadcast_id, r.attempts)
                    SELECT claimed.*, b.broadcaster_id, b.scene,
                           (SELECT array_agg(language ORDER BY first) FROM (
                              SELECT p.language, min(p.joined_at) AS first FROM participants p
                               WHERE p.broadcast_id = b.id AND p.joined_at IS NOT NULL
                               GROUP BY p.language) spoken) AS languages
                      FROM claimed JOIN broadcasts b ON b.id = claimed.broadcast_id""",
                (self._config.report_wait_seconds,))).fetchone()

    async def finish_report(self, broadcast_id: str, attempt: int, content: dict | None,
                            model: str) -> bool:
        """できたまとめを保存する。作っている間に字幕が消されていれば、保存しない。"""
        async with self._pool.connection() as c:
            cur = await c.execute(
                f"""UPDATE reports r SET state = %s, content = %s, model = %s, changed_at = now()
                      FROM broadcasts b
                     WHERE r.broadcast_id = %s AND r.state = 'working' AND r.attempts = %s
                       AND b.id = r.broadcast_id AND {_CAPTIONS_KEPT}""",
                ("saved" if content else "failed", Jsonb(content) if content else None, model,
                 broadcast_id, attempt))
            return cur.rowcount > 0

    async def report(self, broadcast_id: str) -> dict | None:
        """stateは、やり直す予定があるうちは working のまま返す。15分変わらなければ、止まっている。"""
        async with self._pool.connection() as c:
            return await (await c.execute(
                f"""SELECT CASE WHEN state = 'saved' THEN state
                                WHEN state = 'failed' AND attempts >= {MAX_REPORT_ATTEMPTS}
                                     OR changed_at < now() - interval '15 minutes' THEN 'failed'
                                ELSE 'working' END AS state,
                           changed_at, content
                      FROM reports r WHERE broadcast_id = %s""", (broadcast_id,))).fetchone()

    # ---- 履歴 ----

    async def history(self, user: User, broadcast_id: str | None = None) -> list[dict]:
        """参加した通話のうち、録画か字幕が残っているもの。"""
        async with self._pool.connection() as c:
            return await (await c.execute(
                f"""SELECT b.id, b.broadcaster_id, b.broadcaster_name, b.created_at, b.ended_at,
                           b.recording_days, b.captions_days,
                           {_HAS_RECORDING} AS has_recording, {_HAS_CAPTIONS} AS has_captions,
                           (SELECT coalesce(jsonb_agg(jsonb_build_object(
                                'id', p.user_id, 'name', p.name, 'language', p.language,
                                'role', p.role) ORDER BY p.joined_at), '[]')
                              FROM participants p
                             WHERE p.broadcast_id = b.id AND p.joined_at IS NOT NULL) AS people
                      FROM broadcasts b
                      JOIN participants me ON me.broadcast_id = b.id AND me.user_id = %(user)s
                     WHERE b.ended_at IS NOT NULL AND me.joined_at IS NOT NULL
                       AND b.organization_id = %(org)s
                       AND (%(id)s::text IS NULL OR b.id = %(id)s)
                       AND ({_HAS_RECORDING} OR {_HAS_CAPTIONS})
                     ORDER BY b.created_at DESC LIMIT 200""",
                {"user": user.id, "org": user.organization_id, "id": broadcast_id})).fetchall()

    async def recordings(self, broadcast_id: str) -> list[dict]:
        async with self._pool.connection() as c:
            return await (await c.execute(
                "SELECT id, path, state, started_at, seconds FROM recordings "
                "WHERE broadcast_id = %s ORDER BY started_at", (broadcast_id,))).fetchall()

    async def captions(self, broadcast_id: str) -> list[dict]:
        async with self._pool.connection() as c:
            return await (await c.execute(
                "SELECT id, speaker, source_language, language, source, translation, terms, spoken_at "
                "FROM captions WHERE broadcast_id = %s ORDER BY spoken_at, id",
                (broadcast_id,))).fetchall()

    async def change_retention(self, broadcast_id: str, user: User,
                               days: dict[str, int | None]) -> bool:
        """終わった配信の保存期間を変える。変えられるのは配信者だけ。"""
        async with self._pool.connection() as c:
            cur = await c.execute(
                "UPDATE broadcasts SET "
                "recording_days = CASE WHEN %(r)s THEN %(recording)s ELSE recording_days END, "
                "captions_days = CASE WHEN %(c)s THEN %(captions)s ELSE captions_days END "
                "WHERE id = %(id)s AND broadcaster_id = %(user)s AND organization_id = %(org)s "
                "AND ended_at IS NOT NULL",
                {"r": "recording" in days, "recording": days.get("recording"),
                 "c": "captions" in days, "captions": days.get("captions"),
                 "id": broadcast_id, "user": user.id, "org": user.organization_id})
            return cur.rowcount > 0
