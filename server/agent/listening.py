"""LiveKitの音声や映像を、受け取り続けるための見張り。"""

import asyncio
import contextlib
import logging
from collections.abc import Callable

from livekit import rtc

log = logging.getLogger("listening")

CHECK_SECONDS = 2


async def keep_subscribed(
        room: rtc.Room,
        wanted: Callable[[rtc.RemoteParticipant, rtc.RemoteTrackPublication], bool]) -> None:
    """受け取れているかを確かめ、受け取れていなければ要求し直す。

    つなぎ直しの最中に出した要求は、LiveKitのSDKが捨ててしまい、再送しない。放っておくと、
    つながっているのに、音声や映像が届かないままになる。
    """
    missing: set[str] = set()
    back = asyncio.Event()
    room.on("reconnected", lambda *_: back.set())
    while True:
        with contextlib.suppress(TimeoutError):
            async with asyncio.timeout(CHECK_SECONDS):
                await back.wait()
        silent = {t.sid: t for p in room.remote_participants.values()
                  for t in p.track_publications.values() if wanted(p, t) and not t.subscribed}
        # 公開された直後は、受け取り始めるのを待つ。つなぎ直した直後は、捨てられているので待たない
        for sid in silent if back.is_set() else missing & silent.keys():
            log.warning("not receiving %s; subscribing again", sid)
            silent[sid].set_subscribed(False)  # 一度戻さないと、要求が送られない
            silent[sid].set_subscribed(True)
        back.clear()
        missing = set(silent)
