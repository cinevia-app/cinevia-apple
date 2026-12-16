#!/usr/bin/env python3
"""Echte Fernbedienungstasten fuer das Cockpit ueber das Fremdpaket pyatv (MIT-Lizenz, https://pyatv.dev).

Laeuft nur mit dem Python der venv build/cockpit-venv (dort ist pyatv installiert; nie im Repo, nie in App oder
Server). cockpit.py startet dieses Skript, niemand sonst muss es aufrufen:

    cockpit_pyatv.py koppeln <ip>   # einmal, im Terminal: die PIN erscheint am Fernseher
    cockpit_pyatv.py dienst <ip>    # haelt die Verbindung; je Zeile auf stdin eine Taste, je Zeile auf stdout "ok" oder "fehler …"

Protokoll Companion (Tasten). Der Schluessel der Kopplung steht nur in ~/.filmhort-cockpit-pyatv.json (0600) am Mac
und wird nie ausgegeben. pyatv baut Apple-Protokolle nach; ein tvOS-Update kann es brechen.
"""
import asyncio
import json
import os
import sys

ZUSTAND = os.path.expanduser("~/.filmhort-cockpit-pyatv.json")
TASTEN = ["left", "right", "up", "down", "select", "menu", "home", "home_hold", "top_menu", "play_pause"]


def zustand():
    return json.load(open(ZUSTAND)) if os.path.exists(ZUSTAND) else {}


def speichere(z):
    fd = os.open(ZUSTAND, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(z, f, indent=1)


async def finde(ip):
    import pyatv
    geraete = await pyatv.scan(asyncio.get_running_loop(), hosts=[ip], timeout=5)
    if not geraete:
        raise RuntimeError("kein Apple TV unter %s gefunden (an? gleiches Netz?)" % ip)
    return geraete[0]


async def koppeln(ip):
    import pyatv
    from pyatv.const import Protocol
    konf = await finde(ip)
    if konf.get_service(Protocol.Companion) is None:
        raise RuntimeError("%s bietet das Protokoll Companion nicht an" % konf.name)
    k = await pyatv.pair(konf, Protocol.Companion, asyncio.get_running_loop())
    try:
        await k.begin()
        if k.device_provides_pin:
            k.pin(int(input("PIN vom Fernseher (%s): " % konf.name).strip()))
        else:
            k.pin(1234)
            input("Am Fernseher die PIN 1234 eingeben, dann hier Enter: ")
        await k.finish()
        if not k.has_paired or not k.service.credentials:
            raise RuntimeError("Kopplung nicht bestaetigt (PIN falsch?)")
        z = zustand()
        z[ip] = {"companion": k.service.credentials, "name": konf.name}
        speichere(z)
    finally:
        await k.close()
    print("Gekoppelt mit %s; Schluessel in %s (0600)." % (konf.name, ZUSTAND))


async def dienst(ip):
    import pyatv
    from pyatv.const import Protocol
    e = zustand().get(ip)
    if not e or not e.get("companion"):
        raise RuntimeError("nicht gekoppelt: werkzeuge/cockpit.py --pyatv-koppeln %s" % ip)
    konf = await finde(ip)
    konf.set_credentials(Protocol.Companion, e["companion"])
    atv = await pyatv.connect(konf, asyncio.get_running_loop(), protocol=Protocol.Companion)
    print("bereit %s" % konf.name, flush=True)
    try:
        while True:
            zeile = await asyncio.get_running_loop().run_in_executor(None, sys.stdin.readline)
            if not zeile:
                return
            taste = zeile.strip()
            if taste not in TASTEN:
                print("fehler unbekannte Taste", flush=True)
                continue
            try:
                await asyncio.wait_for(getattr(atv.remote_control, taste)(), 8)
                print("ok", flush=True)
            except Exception as f:  # noqa: BLE001 - jede Stoerung als Zeile melden, der Dienst laeuft weiter
                print("fehler %s: %s" % (type(f).__name__, str(f)[:200].replace("\n", " ")), flush=True)
    finally:
        atv.close()


def main():
    if len(sys.argv) == 2 and sys.argv[1] == "version":
        from pyatv import const
        print("pyatv %s" % ".".join(str(x) for x in (const.MAJOR_VERSION, const.MINOR_VERSION, const.PATCH_VERSION)))
        return 0
    if len(sys.argv) != 3 or sys.argv[1] not in ("koppeln", "dienst"):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        asyncio.run((koppeln if sys.argv[1] == "koppeln" else dienst)(sys.argv[2]))
    except (RuntimeError, OSError, ValueError, asyncio.TimeoutError) as f:
        print("fehler %s" % f, flush=True)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0


if __name__ == "__main__":
    sys.exit(main())
