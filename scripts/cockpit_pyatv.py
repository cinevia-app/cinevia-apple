#!/usr/bin/env python3
"""Real remote keys for the cockpit via the third-party package pyatv (MIT licence, https://pyatv.dev).

Runs only with the Python of the venv build/cockpit-venv (pyatv is installed there; never in the repo, never in the
app or the server). cockpit.py starts this script, nobody else needs to call it:

    cockpit_pyatv.py pair <ip>      # once, in the terminal: the PIN appears on the TV
    cockpit_pyatv.py service <ip>   # holds the connection; one key per line on stdin, one line "ok" or "error …" on stdout

Protocol Companion (keys). The pairing key is stored only in ~/.cinevia-cockpit-pyatv.json (0600) on the Mac and is
never printed. pyatv re-implements Apple protocols; a tvOS update can break it.
"""
import asyncio
import json
import os
import sys

STATE_FILE = os.path.expanduser("~/.cinevia-cockpit-pyatv.json")
KEYS = ["left", "right", "up", "down", "select", "menu", "home", "home_hold", "top_menu", "play_pause"]


def load_state():
    return json.load(open(STATE_FILE)) if os.path.exists(STATE_FILE) else {}


def save_state(z):
    fd = os.open(STATE_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(z, f, indent=1)


async def find(ip):
    import pyatv
    devices = await pyatv.scan(asyncio.get_running_loop(), hosts=[ip], timeout=5)
    if not devices:
        raise RuntimeError("no Apple TV found at %s (switched on? same network?)" % ip)
    return devices[0]


async def pair(ip):
    import pyatv
    from pyatv.const import Protocol
    conf = await find(ip)
    if conf.get_service(Protocol.Companion) is None:
        raise RuntimeError("%s does not offer the Companion protocol" % conf.name)
    k = await pyatv.pair(conf, Protocol.Companion, asyncio.get_running_loop())
    try:
        await k.begin()
        if k.device_provides_pin:
            k.pin(int(input("PIN from the TV (%s): " % conf.name).strip()))
        else:
            k.pin(1234)
            input("Enter the PIN 1234 on the TV, then press Enter here: ")
        await k.finish()
        if not k.has_paired or not k.service.credentials:
            raise RuntimeError("pairing not confirmed (wrong PIN?)")
        z = load_state()
        z[ip] = {"companion": k.service.credentials, "name": conf.name}
        save_state(z)
    finally:
        await k.close()
    print("Paired with %s; key in %s (0600)." % (conf.name, STATE_FILE))


async def service(ip):
    import pyatv
    from pyatv.const import Protocol
    e = load_state().get(ip)
    if not e or not e.get("companion"):
        raise RuntimeError("not paired: scripts/cockpit.py --pyatv-pair %s" % ip)
    conf = await find(ip)
    conf.set_credentials(Protocol.Companion, e["companion"])
    atv = await pyatv.connect(conf, asyncio.get_running_loop(), protocol=Protocol.Companion)
    print("ready %s" % conf.name, flush=True)
    try:
        while True:
            line = await asyncio.get_running_loop().run_in_executor(None, sys.stdin.readline)
            if not line:
                return
            key = line.strip()
            if key not in KEYS:
                print("error unknown key", flush=True)
                continue
            try:
                await asyncio.wait_for(getattr(atv.remote_control, key)(), 8)
                print("ok", flush=True)
            except Exception as f:  # noqa: BLE001 - report every failure as a line, the service keeps running
                print("error %s: %s" % (type(f).__name__, str(f)[:200].replace("\n", " ")), flush=True)
    finally:
        atv.close()


def main():
    if len(sys.argv) == 2 and sys.argv[1] == "version":
        from pyatv import const
        print("pyatv %s" % ".".join(str(x) for x in (const.MAJOR_VERSION, const.MINOR_VERSION, const.PATCH_VERSION)))
        return 0
    if len(sys.argv) != 3 or sys.argv[1] not in ("pair", "service"):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        asyncio.run((pair if sys.argv[1] == "pair" else service)(sys.argv[2]))
    except (RuntimeError, OSError, ValueError, asyncio.TimeoutError) as f:
        print("error %s" % f, flush=True)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
