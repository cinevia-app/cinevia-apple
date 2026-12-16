#!/usr/bin/env python3
"""tvOS: `ansicht_lesen.fokus` nach `aktivieren` (docs/offen.md 1t (3), 1u (7); Auftrag Engine 44, Punkt 3).

Aktivieren ueber die Steuerung bewegt die Fokus-Engine nicht. Bis Build 9 nannte `fokus` danach das aktivierte
Element, und ein Fokuswunsch, der nicht ankam, blieb ohne Hinweis. Nur im tvOS-Simulator.

Vorher:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/bilder-quellen-attrappe.py &                        # Port 8792: die erste Quelle hat Links
    werkzeuge/fokus-ehrlich-pruefen.py --sim <udid> [--bild <png>]

Prueft auf der Server-Seite (server_stand):
- `aktivieren quelle_links:<id>` klappt auf, `fokus` bleibt, was es vorher war (nicht der Knopf).
- Ein Fokuswunsch auf eine Textzeile (`links:<id>`, nicht fokussierbar) meldet "Fokus auf … nicht gesetzt".
- Ein Fokuswunsch auf den Knopf kommt an (ohne Hinweis, `fokus` = Knopf); danach `aktivieren` desselben Knopfs laesst
  `fokus` dort, und ein Wunsch auf eine Textzeile meldet wieder den Hinweis mit dem Knopf als Fokus.
"""
import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--sim", required=True, help="tvOS-Simulator")
a.add_argument("--attrappe", default="http://127.0.0.1:8792")
a.add_argument("--port", default="47899")
a.add_argument("--token", default="t")
a.add_argument("--bild", help="Bild nach dem Fokuswunsch auf den Knopf (Endpunkt der App)")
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


if anfrage(args.attrappe + "/api/v1/server", token="demo")[0] != 200:
    sys.exit("Attrappe nicht erreichbar: werkzeuge/bilder-quellen-attrappe.py")
subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
time.sleep(1.5)
subprocess.run(["xcrun", "simctl", "launch", args.sim, APP, "-server", args.attrappe, "-server-token", "demo",
                "-steuerung-port", args.port, "-steuerung-token", args.token, "-einrichtung-hinweise", "aus",
                "-profilwahl", "aus"], capture_output=True)
for _ in range(120):
    if st("GET", "/ansicht")[1].get("bildschirm") == "mediathek":
        break
    time.sleep(0.5)
s, v = st("POST", "/ansicht", {"bildschirm": "server_stand"})
pruefe("server_stand", s == 200, f"{s}")
q = None
for _ in range(40):
    q = next((x for x in st("GET", "/server/quellen")[1].get("eintraege", []) if x.get("links")), None)
    if q:
        break
    time.sleep(0.5)
if not q:
    sys.exit("keine Quelle mit Links (Attrappe?)")
knopf, zeile = f"quelle_links:{q['id']}", f"links:{q['id']}"
time.sleep(1)
vorher = st("GET", "/ansicht")[1].get("fokus")
print(f"Fokus vorher: {vorher}")

s, v = st("POST", "/ansicht", {"aktivieren": knopf})
offen = any(e.get("id") == knopf and e.get("text") == "Links ausblenden" for e in v.get("elemente", []))
pruefe("aktivieren klappt auf", s == 200 and offen, f"{s} {v.get('fehler')}")
pruefe("fokus nach aktivieren ist nicht der aktivierte Knopf", v.get("fokus") != knopf or vorher == knopf, str(v.get("fokus")))
pruefe("fokus nach aktivieren wie vorher", v.get("fokus") == vorher, f"{v.get('fokus')} statt {vorher}")

s, v = st("POST", "/ansicht", {"fokus": zeile})
h = v.get("hinweis") or ""
pruefe("Fokuswunsch auf Textzeile: Hinweis nicht gesetzt", s == 200 and h.startswith(f"Fokus auf {zeile} nicht gesetzt"), h)

s, v = st("POST", "/ansicht", {"fokus": knopf})
pruefe("Fokuswunsch auf den Knopf kommt an", s == 200 and v.get("fokus") == knopf and not v.get("hinweis"),
       f"{v.get('fokus')} {v.get('hinweis')}")
if args.bild:
    s, png = anfrage(B + "/bildschirmfoto", token=args.token, roh=True)
    if s == 200 and isinstance(png, bytes):
        os.makedirs(os.path.dirname(os.path.abspath(args.bild)), exist_ok=True)
        open(args.bild, "wb").write(png)
        print(f"Bild {os.path.relpath(args.bild)}")

s, v = st("POST", "/ansicht", {"aktivieren": knopf})
pruefe("aktivieren des fokussierten Knopfs: fokus bleibt dort", s == 200 and v.get("fokus") == knopf, str(v.get("fokus")))
s, v = st("POST", "/ansicht", {"fokus": zeile})
h = v.get("hinweis") or ""
pruefe("danach Textzeile: Hinweis mit dem Knopf als Fokus", h == f"Fokus auf {zeile} nicht gesetzt (nicht fokussierbar); Fokus ist {knopf}.", h)

print(f"\n{gezaehlt[0]} Pruefungen, {len(fehler)} Fehler")
sys.exit(1 if fehler else 0)
