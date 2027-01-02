#!/usr/bin/env python3
"""TCP proxy that makes a line worse, for checking the performance check (scripts/performance/acceptance.sh).

  throttle.py LISTEN_PORT TARGET_PORT [--mbit N] [--gap SECONDS --every SECONDS] [--delay MS] [--after MB]
"""
import argparse, asyncio, time

p = argparse.ArgumentParser()
p.add_argument("listen", type=int); p.add_argument("target", type=int)
p.add_argument("--mbit", type=float, default=0); p.add_argument("--gap", type=float, default=0)
p.add_argument("--every", type=float, default=4); p.add_argument("--delay", type=float, default=0)
p.add_argument("--after", type=float, default=0, help="slow only after this many MB")
a = p.parse_args()
start, free, passed = time.monotonic(), 0.0, 0


async def pipe(r, w, slow):
    """One bucket for all connections, like a real line."""
    global free, passed
    try:
        while d := await r.read(16384):
            if slow and a.delay:
                await asyncio.sleep(a.delay / 1000)
            passed += len(d) if slow else 0
            if slow and a.mbit and passed > a.after * 1e6:
                now = time.monotonic()
                free = max(free, now) + len(d) * 8 / a.mbit / 1e6
                await asyncio.sleep(max(0, free - now))
            if slow and a.gap:
                t = (time.monotonic() - start) % a.every
                if t < a.gap:
                    await asyncio.sleep(a.gap - t)
            w.write(d)
            await w.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        w.close()


async def client(r, w):
    try:
        r2, w2 = await asyncio.open_connection("127.0.0.1", a.target, limit=65536)
    except OSError:
        return w.close()
    await asyncio.gather(pipe(r, w2, False), pipe(r2, w, True))


async def main():
    s = await asyncio.start_server(client, "127.0.0.1", a.listen, limit=65536)
    async with s:
        await s.serve_forever()

asyncio.run(main())
