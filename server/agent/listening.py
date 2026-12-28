"""LiveKitの音声や映像を、受け取り続けるための見張り。"""

import asyncio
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
    while True:
        await asyncio.sleep(CHECK_SECONDS)
        silent = {t.sid: t for p in room.remote_participants.values()
                  for t in p.track_publications.values() if wanted(p, t) and not t.subscribed}
        for sid in missing & silent.keys():  # 公開された直後は、受け取り始めるのを待つ
            log.warning("not receiving %s; subscribing again", sid)
            silent[sid].set_subscribed(False)  # 一度戻さないと、要求が送られない
            silent[sid].set_subscribed(True)
        missing = set(silent)
