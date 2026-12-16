#!/usr/bin/env python3
"""TMDB-Abschnitt der Server-Seite (Auftrag Engine 43, Punkt 2) in der laufenden App, ueber die Steuerung.

Vorher:
    werkzeuge/demo-server.sh --hintergrund                        # kennt tmdb_schluessel seit Submodul 26959f1
    werkzeuge/umwandeln-attrappe.py --ohne-tmdb --port 8794 &     # Server vor Sitzung 65
    werkzeuge/tmdb-pruefen.py [--mac <Cinevia.app>] [--sim <udid>]

Prueft:
- Gegen die Attrappe --ohne-tmdb (Server ohne die Einstellung): kein tmdb_* auf server_stand, die Seite wie bisher.
- Gegen den Demo-Server: tmdb_stand "leer", tmdb_speichern nur auf dem Bildschirm (409, nichts gesetzt),
  tmdb_entfernen fehlt; nach einem Schluessel von aussen (PATCH am Demo-Server) und Neuladen "gesetzt" mit herkunft
  api, tmdb_entfernen entfernt ihn (danach am Server nicht gesetzt, in der App wieder "leer"). Bild der Seite.
"""
import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

HIER = os.path.dirname(os.path.abspath(__file__))
a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--mac", default=os.path.join(HIER, "..", "build", "dd-47", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS- oder tvOS-Simulator statt der Mac-App")
a.add_argument("--attrappe", default="http://127.0.0.1:8794", help="umwandeln-attrappe.py --ohne-tmdb")
a.add_argument("--demo", default="http://127.0.0.1:8799")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--bild", default=os.path.join(HIER, "..", "build", "pruefung-47", "tmdb.png"))
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
APP = "software.juergenkoller.cinevia"
fehler = []
gezaehlt = [0]


def anfrage(url, m="GET", k=None, token=None, roh=False):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=30) as x:
            d = x.read()
            return x.status, (d if roh else json.loads(d or b"{}"))
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, ConnectionError, TimeoutError):
        return 0, {}


def st(m, p, k=None):
    return anfrage(B + p, m, k, args.token)


def pruefe(text, ok, extra=""):
    gezaehlt[0] += 1
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def starte(server):
    start = ["-server", server, "-server-token", "demo", "-steuerung-port", args.port, "-steuerung-token", args.token,
             "-einrichtung-hinweise", "aus", "-profilwahl", "aus"]
    if args.sim:
        subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP] + start, capture_output=True)
    else:
        subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
        time.sleep(1)
        subprocess.run(["open", "-n", "-a", os.path.abspath(args.mac), "--args"] + start, check=True)
    for _ in range(60):
        if st("GET", "/server/stand")[0] == 200:
            break
        time.sleep(0.5)


def elemente(warten_auf=None, nicht=False, sekunden=10):
    """Elemente von server_stand; mit warten_auf bis die Kennung (nicht) da ist"""
    ende = time.time() + sekunden
    while True:
        e = {x.get("id"): x for x in st("GET", "/ansicht")[1].get("elemente", [])}
        if warten_auf is None or ((warten_auf in e) != nicht) or time.time() > ende:
            return e
        time.sleep(0.3)


def server_seite():
    s, z = st("POST", "/ansicht", {"bildschirm": "server_stand"})
    pruefe("server_stand geoeffnet", s == 200, f"{s} {z}")


def demo_gesetzt():
    return anfrage(args.demo + "/api/v1/einstellungen", token="demo")[1].get("tmdb_schluessel_gesetzt")


# 1. Server ohne die Einstellung (Attrappe --ohne-tmdb): nichts davon
if anfrage(args.attrappe + "/api/v1/einstellungen", token="demo")[0] != 200:
    sys.exit("Attrappe nicht erreichbar: werkzeuge/umwandeln-attrappe.py --ohne-tmdb --port 8794")
starte(args.attrappe)
server_seite()
e = elemente("sicherung_taeglich")
pruefe("Server ohne TMDB: Sicherung da (Einstellungen gelesen)", "sicherung_taeglich" in e, ", ".join(sorted(e))[:300])
pruefe("Server ohne TMDB: kein tmdb_*", not any(k.startswith("tmdb") for k in e), ", ".join(k for k in e if k.startswith("tmdb")))

# 2. Demo-Server (Sitzung 65)
if demo_gesetzt():
    anfrage(args.demo + "/api/v1/einstellungen", "PATCH", {"tmdb_schluessel": None}, "demo")
starte(args.demo)
server_seite()
e = elemente("tmdb_stand")
pruefe("tmdb_stand leer", e.get("tmdb_stand", {}).get("text") == "leer", json.dumps(e.get("tmdb_stand")))
pruefe("tmdb_speichern da, nicht aktiv (nur Bildschirm)", e.get("tmdb_speichern", {}).get("aktiv") is False,
       json.dumps(e.get("tmdb_speichern")))
pruefe("tmdb_entfernen fehlt ohne Schluessel", "tmdb_entfernen" not in e)
s, z = st("POST", "/ansicht", {"aktivieren": "tmdb_speichern"})
pruefe("aktivieren tmdb_speichern: 409, nichts gesetzt", s == 409 and demo_gesetzt() is False, f"{s} {z}")


def bild():
    """Bild der App (eigener Endpunkt). tvOS rollt zum Fokus; Mac zeigt nur das Hauptfenster, iOS den Anfang der Seite."""
    st("POST", "/ansicht", {"fokus": "tmdb_entfernen"})
    time.sleep(1.5)
    s, png = anfrage(B + "/bildschirmfoto", token=args.token, roh=True)
    if s == 200 and isinstance(png, bytes):
        os.makedirs(os.path.dirname(args.bild), exist_ok=True)
        open(args.bild, "wb").write(png)
        print(f"Bild {os.path.relpath(args.bild)}")


# Schluessel von aussen (wie die Einrichtung im Browser), dann neu laden
s, _ = anfrage(args.demo + "/api/v1/einstellungen", "PATCH", {"tmdb_schluessel": "0123456789abcdef0123456789abcdef"}, "demo")
pruefe("Demo-Server: Schluessel gesetzt (PATCH von aussen)", s == 200 and demo_gesetzt() is True, str(s))
st("POST", "/ansicht", {"bildschirm": "einstellungen"})
time.sleep(0.5)
server_seite()
e = elemente("tmdb_entfernen")
pruefe("tmdb_stand gesetzt, herkunft api", e.get("tmdb_stand", {}).get("text") == "gesetzt"
       and "api" in (e.get("tmdb_stand", {}).get("details") or ""), json.dumps(e.get("tmdb_stand")))
pruefe("tmdb_entfernen da und aktiv", e.get("tmdb_entfernen", {}).get("aktiv") is True, json.dumps(e.get("tmdb_entfernen")))
bild()
s, z = st("POST", "/ansicht", {"aktivieren": "tmdb_entfernen"})
pruefe("aktivieren tmdb_entfernen 200", s == 200, f"{s} {z}")
pruefe("Demo-Server: danach nicht gesetzt", demo_gesetzt() is False, str(demo_gesetzt()))
e = elemente("tmdb_entfernen", nicht=True)
pruefe("danach tmdb_stand leer, tmdb_entfernen weg", e.get("tmdb_stand", {}).get("text") == "leer" and "tmdb_entfernen" not in e,
       json.dumps(e.get("tmdb_stand")))

print(f"\n{gezaehlt[0]} Pruefungen, {len(fehler)} Fehler")
sys.exit(1 if fehler else 0)
