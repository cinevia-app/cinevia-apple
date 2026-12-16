#!/usr/bin/env python3
"""Neue optionale Felder aus Server-Sitzung 65 in der laufenden App (Auftrag Engine 44, Punkt 1), ueber die Steuerung.

Vorher:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/bilder-quellen-attrappe.py &                        # Port 8792: nicht_lesbar, Laufzeit-Hinweise
    werkzeuge/hinweise-pruefen.py [--mac <Cinevia.app>] [--sim <udid>] [--bild <png>]

Prueft:
- Server-Seite: die erste Quelle zeigt `nicht_lesbar` (143) mit dem Hinweis auf die Rechte, in `ansicht_lesen`
  (`nicht_lesbar:<id>`) und in `quellen_lesen` (`nicht_lesbar`, `nicht_lesbar_text`); die anderen Quellen nicht.
- Detailseite tit-2006: Laufzeit-Beleg ohne Urteil mit `laufzeit_andere_fassung`, der Text nennt die Minuten und die
  Fassung ("Längere Fassung: super duper cut"), Werte in Minuten (102 min gegen 90 min).
- Detailseite tit-2008: Laufzeit-Beleg passt, `laufzeit_teile`: "2 Teile laufen zusammen 90 min", der Wert dieser
  Datei (45 min) gegen 90 min.
- Detailseite tit-2001 und tit-2002: `hintergrund_nachweis` (Server-Sitzung 66) als `bildnachweis_hintergrund`
  (Commons mit Urheber und Lizenz, TMDB mit `nennung`); tit-2003 ohne Hintergrund ohne die Zeile.
- Gegen den Demo-Server direkt (ohne die Attrappe): kein `nicht_lesbar:*`, kein Laufzeit-Hinweis (Server davor).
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
a.add_argument("--attrappe", default="http://127.0.0.1:8792", help="bilder-quellen-attrappe.py")
a.add_argument("--demo", default="http://127.0.0.1:8799")
a.add_argument("--port", default="47898")
a.add_argument("--token", default="t")
a.add_argument("--bild", help="Bild der Detailseite tit-2006 (Endpunkt der App)")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
APP = "software.juergenkoller.cinevia"
NICHT_LESBAR = ("143 Dateien für den Server nicht lesbar: Der Dienst braucht Leserecht auf jeder Datei "
                "(Betriebsanleitung, „Rechte der Quellen“).")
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
        # Erst beenden und warten, bis der Port frei ist: startet die neue Instanz, waehrend die alte ihn noch haelt,
        # lauscht ihre Steuerung erst, wenn der Port frei wird (seit Build 11 neuer Versuch jede Sekunde, bis 10 s)
        subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
        for _ in range(40):
            if st("GET", "/server/stand")[0] == 0:
                break
            time.sleep(0.25)
        time.sleep(1)
        subprocess.run(["xcrun", "simctl", "launch", args.sim, APP] + start, capture_output=True)
    else:
        subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
        time.sleep(1)
        subprocess.run(["open", "-n", "-a", os.path.abspath(args.mac), "--args"] + start, check=True)
    for _ in range(60):
        if st("GET", "/server/stand")[0] == 200:
            break
        time.sleep(0.5)
    for _ in range(60):
        if st("GET", "/ansicht")[1].get("bildschirm") == "mediathek":
            break
        time.sleep(0.5)


def elemente(bedingung, sekunden=15):
    """Elemente der Ansicht, sobald bedingung(e) gilt (oder nach der Zeitgrenze)"""
    ende = time.time() + sekunden
    while True:
        e = {x.get("id"): x for x in st("GET", "/ansicht")[1].get("elemente", [])}
        if bedingung(e) or time.time() > ende:
            return e
        time.sleep(0.3)


def laufzeit_beleg(e):
    for k, x in e.items():
        if k and k.startswith("beleg:") and x.get("text") == "laufzeit":
            return x
    return None


def detail(titel_id):
    s, z = st("POST", "/ansicht", {"titel_id": titel_id})
    pruefe(f"Detailseite {titel_id} geoeffnet", s == 200, f"{s} {z}")
    return elemente(lambda e: laufzeit_beleg(e) is not None and "zuordnung" in e)


def quellen_seite():
    s, z = st("POST", "/ansicht", {"bildschirm": "server_stand"})
    pruefe("server_stand geoeffnet", s == 200, f"{s} {z}")


for ziel in (args.attrappe, args.demo):
    if anfrage(ziel + "/api/v1/server", token="demo")[0] != 200:
        sys.exit(f"{ziel} nicht erreichbar (demo-server.sh --hintergrund, bilder-quellen-attrappe.py)")

# 1. Mit der Attrappe
starte(args.attrappe)
quellen_seite()
e = elemente(lambda e: any(k.startswith("nicht_lesbar:") for k in e if k))
nl = {k: x for k, x in e.items() if k and k.startswith("nicht_lesbar:")}
pruefe("genau eine Quelle mit nicht_lesbar", len(nl) == 1, ", ".join(nl))
x = next(iter(nl.values()), {})
pruefe("Text mit Zahl und Rechte-Hinweis", x.get("text") == NICHT_LESBAR, x.get("text"))
pruefe("details nicht_lesbar 143", x.get("details") == "nicht_lesbar 143", x.get("details"))
q = st("GET", "/server/quellen")[1].get("eintraege", [])
mit = [y for y in q if "nicht_lesbar" in y]
pruefe("quellen_lesen: nicht_lesbar 143 nur an der ersten Quelle",
       len(mit) == 1 and mit[0].get("nicht_lesbar") == 143 and q and q[0] is mit[0], json.dumps(mit)[:200])
pruefe("quellen_lesen: nicht_lesbar_text", bool(mit) and mit[0].get("nicht_lesbar_text") == NICHT_LESBAR)

e = detail("tit-2006")
b = laufzeit_beleg(e) or {}
d = b.get("details") or ""
pruefe("tit-2006: Laufzeit ohne Vergleich", d.startswith("ohne Vergleich"), d)
pruefe("tit-2006: Werte in Minuten (102 gegen 90)", "wert 102 min gegen 90 min" in d, d)
pruefe("tit-2006: laufzeit_andere_fassung mit Minuten und Prozent",
       "hinweis laufzeit_andere_fassung" in d and "12 min (13 %)" in d, d)
pruefe("tit-2006: Fassung im Text", "Längere Fassung: super duper cut" in d, d)
if args.bild:
    st("POST", "/ansicht", {"fokus": next(k for k, v in e.items() if v is b) if b else "zuordnung"})
    time.sleep(1.5)
    s, png = anfrage(B + "/bildschirmfoto", token=args.token, roh=True)
    if s == 200 and isinstance(png, bytes):
        os.makedirs(os.path.dirname(os.path.abspath(args.bild)), exist_ok=True)
        open(args.bild, "wb").write(png)
        print(f"Bild {os.path.relpath(args.bild)}")

e = detail("tit-2008")
b = laufzeit_beleg(e) or {}
d = b.get("details") or ""
pruefe("tit-2008: Laufzeit passt", d.startswith("passt"), d)
pruefe("tit-2008: diese Datei 45 min gegen 90 min", "wert 45 min gegen 90 min" in d, d)
pruefe("tit-2008: Teile-Summe lesbar", "hinweis laufzeit_teile" in d and "2 Teile laufen zusammen 90 min" in d, d)

# Hintergrund-Nachweis (Server-Sitzung 66, Submodul b0b6f07; der Demo-Katalog nennt ihn an tit-2001 und tit-2002)
for tid, erwartet in (("tit-2001", "Hintergrund: Mara Beispiel · CC BY-SA 4.0 · Wikimedia Commons"),
                      ("tit-2002", "Hintergrund: TMDB · This product uses the TMDB API but is not endorsed or certified by TMDB.")):
    st("POST", "/ansicht", {"titel_id": tid})
    e = elemente(lambda e: "bildnachweis_hintergrund" in e and "zuordnung" in e)
    x = e.get("bildnachweis_hintergrund") or {}
    pruefe(f"{tid}: bildnachweis_hintergrund", x.get("text") == erwartet, json.dumps(x, ensure_ascii=False)[:300])
st("POST", "/ansicht", {"titel_id": "tit-2003"})
e = elemente(lambda e: "zuordnung" in e)
pruefe("tit-2003 (ohne Hintergrund): kein bildnachweis_hintergrund", "zuordnung" in e and "bildnachweis_hintergrund" not in e)

# 2. Demo-Server direkt (kennt beides nicht)
starte(args.demo)
quellen_seite()
e = elemente(lambda e: any(k.startswith("quelle:") for k in e if k))
pruefe("Demo-Server: Quellen geladen", any(k.startswith("quelle:") for k in e if k))
pruefe("Demo-Server: kein nicht_lesbar", not any(k.startswith("nicht_lesbar:") for k in e if k))
e = detail("tit-2006")
d = (laufzeit_beleg(e) or {}).get("details") or ""
pruefe("Demo-Server: tit-2006 Laufzeit in Minuten, ohne Hinweis", "wert 90 min" in d and "hinweis" not in d, d)

# Instanz beenden: sie haelt sonst den Steuerungs-Port, und ein spaeterer Lauf (PfadTests, gleicher Port 47898; der
# Simulator teilt das Loopback des Macs) redet mit ihr statt mit seiner App (docs/offen.md 1w (1))
if args.sim:
    subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
else:
    subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)

print(f"\n{gezaehlt[0]} Pruefungen, {len(fehler)} Fehler")
sys.exit(1 if fehler else 0)
