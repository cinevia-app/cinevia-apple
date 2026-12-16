#!/usr/bin/env python3
"""Untertiteldateien als Spuren ab 10001 in der laufenden App (Auftrag Engine 25, Punkt 2), gegen die Attrappe.

Vorher:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/untertiteldateien-attrappe.py &          # 8786 vor dem Demo-Server
    werkzeuge/untertiteldateien-pruefen.py [--mac <Cinevia.app>] [--sim <udid>] [--titel tit-2001]

Prueft ueber die Steuerung (REST, Port 47896, Token t):
- Spurwahl: die vier Dateien mit Nummer, Sprache, quelle datei, erzwungen, sdh, erkannt, Dateiname; beim Oeffnen kein Abruf ausser
  der automatisch gewaehlten erzwungenen Datei (Vorgabe wie bei eingebetteten Spuren).
- Wiedergabe: Text zur Zeit aus WebVTT (SRT 10001, ASS 10003 vom Server gewandelt) und aus dem Original (10004 WebVTT
  nur roh), Versatz, kein zweiter Abruf beim erneuten Waehlen, Sprache waehlt die ganze Spur vor der erzwungenen.
- Ohne Liste (Server ohne `GET /dateien/{id}/untertitel`): die Dateien aus dem Aushandeln (Weg datei, Original SRT).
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
a.add_argument("--mac", default=os.path.join(HIER, "..", "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS- oder tvOS-Simulator statt der Mac-App")
a.add_argument("--attrappe", default="http://127.0.0.1:8786")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--titel", default="tit-2007", help="Demo-Titel; tit-2007 hat keine eigenen Untertitel")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
APP = "software.juergenkoller.cinevia"
fehler = []
gezaehlt = [0]


def anfrage(url, m="GET", k=None, token=None):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=70) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, ConnectionError, TimeoutError):
        return 0, {}


def st(m, p, k=None):
    return anfrage(B + p, m, k, args.token)


def attrappe(pfad, k=None):
    return anfrage(args.attrappe + pfad, "POST" if k is not None else "GET", k)[1]


def pruefe(text, ok, extra=""):
    gezaehlt[0] += 1
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def untertitelspuren():
    return [s for s in st("GET", "/spuren")[1].get("spuren", []) if s.get("art") == "untertitel"]


def dateispuren():
    return {s["nummer"]: s for s in untertitelspuren() if s.get("quelle") == "datei"}


def untertitel_text():
    d = st("GET", "/diagnose")[1]
    return d.get("subtitleText"), d


def warte_text(soll, sekunden=8):
    t = None
    for _ in range(int(sekunden * 10)):
        t, d = untertitel_text()
        if t == soll:
            return t
        time.sleep(0.1)
    return t


def springe(p):
    st("POST", "/befehle", {"befehl": "springen", "position": p})
    for _ in range(50):
        if abs((st("GET", "/diagnose")[1].get("time") or -9) - p) < 0.3:
            return
        time.sleep(0.1)


def waehle(spur):
    return st("POST", "/untertitel", {"spur": spur} if spur is not None else {"aus": True})


def starte():
    s, z = st("POST", "/wiedergabe", {"titel_id": args.titel, "autoplay": False})
    pruefe(f"wiedergabe_starten {args.titel}", s == 200, f"{s} {z}")
    for _ in range(100):
        if st("GET", "/diagnose")[1].get("state") in ("paused", "ready"):
            break
        time.sleep(0.1)
    time.sleep(1)


# App gegen die Attrappe starten
start = ["-server", args.attrappe, "-server-token", "demo", "-steuerung-port", args.port, "-steuerung-token", args.token,
         "-einrichtung-hinweise", "aus", "-profilwahl", "aus"]
attrappe("/attrappe/zuruecksetzen", {"ohne_liste": False})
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
time.sleep(2)

print("\n--- Liste und Aushandeln (Server ab Sitzung 40) ---", flush=True)
starte()
sp = dateispuren()
pruefe("vier Untertiteldateien in der Spurwahl (10001 bis 10004)", sorted(sp) == [10001, 10002, 10003, 10004], str(sorted(sp)))
if sp:
    pruefe("10001: ger, Datei Film.de.srt, nicht erzwungen, kein SDH",
           sp.get(10001, {}).get("sprache") == "ger" and sp[10001].get("datei") == "Film.de.srt"
           and sp[10001].get("erzwungen") is False and sp[10001].get("sdh") is False, json.dumps(sp.get(10001)))
    pruefe("10002: eng, erzwungen", sp.get(10002, {}).get("sprache") == "eng" and sp[10002].get("erzwungen") is True,
           json.dumps(sp.get(10002)))
    pruefe("10003: ASS, SDH", sp.get(10003, {}).get("codec") == "ASS" and sp[10003].get("sdh") is True, json.dumps(sp.get(10003)))
    pruefe("alle abspielbar", all(s.get("abspielbar") for s in sp.values()))
    # Feld `erkannt` der Liste (Server-Sitzung 64) zaehlt auch ohne ".ocr." im Namen; die anderen bleiben ohne
    pruefe("10004: erkannt (Feld der Liste), 10001 bis 10003 nicht",
           sp.get(10004, {}).get("erkannt") is True and all(sp.get(n, {}).get("erkannt") is not True for n in (10001, 10002, 10003)),
           json.dumps({n: sp.get(n, {}).get("erkannt") for n in sorted(sp)}))
stand = attrappe("/attrappe/stand")
alle = untertitelspuren()
eigene = [s for s in alle if s.get("quelle") == "container"]
eigene_erzwungen = [s["nummer"] for s in eigene if s.get("erzwungen") and s.get("abspielbar")]
gewaehlt = [s["nummer"] for s in alle if s.get("gewaehlt")]
print(f"       eigene Untertitel des Mediums: {[(s['nummer'], s['sprache'], s.get('erzwungen')) for s in eigene]}", flush=True)
if eigene_erzwungen:
    # wie bei eingebetteten Spuren: eine erzwungene Spur des Mediums geht vor (Engine beim Oeffnen)
    pruefe("Vorgabe: erzwungene Spur des Mediums vor der erzwungenen Datei", gewaehlt == eigene_erzwungen[:1], str(gewaehlt))
    pruefe("beim Oeffnen keine Datei geholt", stand.get("abrufe") == {}, json.dumps(stand.get("abrufe")))
    waehle(10002)
else:
    pruefe("Vorgabe: die erzwungene Datei 10002 automatisch gewaehlt", gewaehlt == [10002], str(gewaehlt))
    pruefe("beim Oeffnen nur die gewaehlte erzwungene Datei geholt", stand.get("abrufe") == {"10002 webvtt": 1},
           json.dumps(stand.get("abrufe")))
pruefe("eine Liste, ein Aushandeln", stand.get("listen") == 1 and stand.get("aushandeln") == 1, json.dumps(stand))
springe(0.5)
pruefe("erzwungene Datei: Text bei 0,5 s", warte_text("Datei 10002 Sekunde 0") == "Datei 10002 Sekunde 0")
springe(1.5)
pruefe("erzwungene Datei (nur jede zehnte Sekunde): kein Text bei 1,5 s", warte_text(None, 2) is None)

s, w = waehle(10001)
pruefe("untertitel_waehlen 10001", s == 200 and (w.get("spur") or {}).get("quelle") == "datei", f"{s} {w}")
springe(5.5)
pruefe("SRT als WebVTT: Text bei 5,5 s", warte_text("Datei 10001 Sekunde 5") == "Datei 10001 Sekunde 5")
_, d = untertitel_text()
pruefe("Diagnose: Quelle Datei vom Server, 600 Cues", d.get("subtitleSource") == "Datei vom Server"
       and (d.get("serverSubtitleFile") or {}).get("cues") == 600, json.dumps({k: d.get(k) for k in ("subtitleSource", "serverSubtitleFile")}))
s, v = st("PATCH", "/wiedergabe/versatz", {"untertitel_ms": 1000})
pruefe("Versatz +1 s: Text der Sekunde davor", warte_text("Datei 10001 Sekunde 4") == "Datei 10001 Sekunde 4")
st("PATCH", "/wiedergabe/versatz", {"untertitel_ms": 0})

waehle(10003)
springe(7.5)
pruefe("ASS vom Server als WebVTT: Text bei 7,5 s", warte_text("Datei 10003 Sekunde 7") == "Datei 10003 Sekunde 7")
waehle(10004)
springe(8.5)
pruefe("WebVTT im Original (nur roh): Text bei 8,5 s", warte_text("Datei 10004 Sekunde 8") == "Datei 10004 Sekunde 8")
waehle(10001)
s, w = st("POST", "/untertitel", {"sprache": "de"})
soll = next((e["nummer"] for e in eigene if e["sprache"] in ("ger", "deu", "de") and not e.get("erzwungen")), 10001)
pruefe(f"Sprache de: {soll} (Spur des Mediums vor Datei, ganze vor erzwungener, Reihenfolge vor SDH)",
       s == 200 and (w.get("spur") or {}).get("nummer") == soll, f"{s} {w}")
stand = attrappe("/attrappe/stand")
pruefe("jede Datei einmal geholt (10001, 10003 WebVTT; 10004 roh)",
       stand.get("abrufe") == {"10001 webvtt": 1, "10002 webvtt": 1, "10003 webvtt": 1, "10004 roh": 1},
       json.dumps(stand.get("abrufe")))
waehle(None)
pruefe("aus: kein Text", warte_text(None, 2) is None)

print("\n--- Ohne Liste (nur das Aushandeln, Weg datei) ---", flush=True)
attrappe("/attrappe/zuruecksetzen", {"ohne_liste": True})
starte()
sp = dateispuren()
pruefe("aus dem Angebot: 10001 und 10002 (SRT, Weg datei; ASS und WebVTT kann die App nicht im Original)",
       sorted(sp) == [10001, 10002], str(sorted(sp)))
waehle(10001)
springe(3.5)
pruefe("SRT im Original: Text bei 3,5 s", warte_text("Datei 10001 Sekunde 3") == "Datei 10001 Sekunde 3")
stand = attrappe("/attrappe/stand")
pruefe("Original geholt (format=roh)", stand.get("abrufe", {}).get("10001 roh") == 1, json.dumps(stand.get("abrufe")))
attrappe("/attrappe/zuruecksetzen", {"ohne_liste": False})
st("DELETE", "/wiedergabe")

print(f"\n{gezaehlt[0]} Pruefungen, {len(fehler)} Fehler", flush=True)
sys.exit(1 if fehler else 0)
