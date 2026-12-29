"""運営者が組織を管理するコマンド。

    python -m api.admin add 株式会社サンプル    組織を作り、招待コードを出す
    python -m api.admin invite <組織ID>        招待コードを作り直す（前のコードは使えなくなる）
    python -m api.admin remove <利用者ID>      組織から外す
    python -m api.admin assist-on <組織ID>     支援者が、映像の1枚をAIに送って質問できるようにする
    python -m api.admin assist-off <組織ID>    同じく、できないようにする
    python -m api.admin list                   組織と所属している人
"""

import asyncio
import os
import sys

from .organizations import Organizations
from .store import open_pool


async def main(command: str, value: str) -> str:
    pool = await open_pool(os.environ["DATABASE_URL"])
    try:
        organizations = Organizations(pool)
        if command == "add" and value:
            id, invite = await organizations.create(value)
            return f"組織ID: {id}\n招待コード: {invite}（いま一度だけ表示します）"
        if command == "invite" and value:
            invite = await organizations.renew_invite(value)
            return f"招待コード: {invite}（いま一度だけ表示します）" if invite else "その組織はありません"
        if command == "remove" and value:
            return "外しました" if await organizations.remove_member(value) else "その利用者はいません"
        if command in ("assist-on", "assist-off") and value:
            on = command == "assist-on"
            return (f"「AIに聞く」を{'使える' if on else '使えない'}ようにしました"
                    if await organizations.set_assist(value, on) else "その組織はありません")
        if command == "list":
            return "\n".join(f"{r['id']}  {r['organization']}  {r['user_id'] or '-'}  {r['name'] or '-'}"
                             f"{'  AIに聞く' if r['assist'] else ''}"
                             for r in await organizations.everyone()) or "組織はまだありません"
        return __doc__
    finally:
        await pool.close()


if __name__ == "__main__":
    print(asyncio.run(main(*(sys.argv[1:] + ["", ""])[:2])))
