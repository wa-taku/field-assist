"""仮想端末とAPIの間に入る中継。止める（SIGSTOP）と、電波が切れたときと同じく、APIから返事が来なくなる。

仮想端末は、APIにはUSBと同じ道（adb）でつながる。この道は、機内モードにしても切れない。
使い方: relay.py 受ける番号 つなぐ番号
"""

import asyncio
import sys


async def main(port, target):
    async def carry(reader, writer):
        try:
            while data := await reader.read(65536):
                writer.write(data)
                await writer.drain()
        except ConnectionError:
            pass
        finally:
            writer.close()

    async def connected(reader, writer):
        back, forth = await asyncio.open_connection("127.0.0.1", target)
        await asyncio.gather(carry(reader, forth), carry(back, writer))

    async with await asyncio.start_server(connected, "127.0.0.1", port) as server:
        await server.serve_forever()


asyncio.run(main(*map(int, sys.argv[1:])))
