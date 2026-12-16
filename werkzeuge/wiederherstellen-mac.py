#!/usr/bin/env python3
"""Zustand wiederherstellen auf dem Mac pruefen (Auftrag Engine 29, Punkt 3): Suche, Filter, Sortierung, Rollposition.

Das macOS-UI-Testziel laeuft in der VM nicht (docs/offen.md), daher startet dieses Skript die gebaute App selbst, zweimal:
erst mit `-wiederherstellen aus` (schreibt nur), dann mit `-wiederherstellen an`. Gerollt wird ueber die Steuerung
(`ansicht_navigieren rollen`, rollt die AppKit-Rollansicht wie eine Hand), geprueft ueber `diagnose_lesen`
(`wiederherstellung`) und `ansicht_lesen`.

    DEMO_SYNTHETISCH=1600 DEMO_PORT=8781 werkzeuge/demo-server.sh --hintergrund
    xcodebuild … -scheme Cinevia-macOS -derivedDataPath build/dd-mac build
    werkzeuge/wiederherstellen-mac.py [--server http://127.0.0.1:8781]

Der vorhandene Stand (Container-Caches/Katalog/zustand.json) wird vorher gesichert und am Ende zurueckgelegt.

Faelle:
1. Filter filme, Sortierung jahr, gerollt: gemerkt mit `oben`; nach dem Neustart dieselben Werte, `roll_ergebnis`
   "gerollt <oben>". Unabhaengig davon: ein kurzes Rollen um wenige Punkte merkt die Stelle aus der echten Sichtbarkeit
   neu; sie liegt hoechstens eine Zeile neben der gemerkten Kachel (das Raster steht also wirklich dort).
2. Suche "Winter" mit Filter filme: nach dem Neustart steht die Suche im Feld, dieselben Treffer, kein Rollziel.

Ende 0 = alles wie erwartet.
"""
import argparse, json, os, shutil, signal, subprocess, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--server", default="http://127.0.0.1:8781")
a.add_argument("--server-token", default="demo")
a.add_argument("--port", default="47889")
a.add_argument("--app", default="build/dd-mac/Build/Products/Debug/Cinevia.app/Contents/MacOS/Cinevia")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
ZUSTAND = os.path.expanduser("~/Library/Containers/software.juergenkoller.cinevia/Data/Library/Caches/Katalog/zustand.json")
fehler = []
app = None


def pruefe(ok, text):
    print(("OK    " if ok else "FEHLER") + " " + text)
    if not ok:
        fehler.append(text)


def st(m, pfad, k=None, frist=60):
    r = urllib.request.Request(B + pfad, method=m, data=json.dumps(k).encode() if k is not None else None,
                               headers={"Content-Type": "application/json", "Authorization": "Bearer t"})
    try:
        with urllib.request.urlopen(r, timeout=frist) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def wh():
    return st("GET", "/diagnose")[1].get("wiederherstellung") or {}


def elemente():
    return {e.get("id"): e for e in st("GET", "/ansicht")[1].get("elemente") or []}


def kacheln():
    return sorted(i for i in elemente() if i and (i.startswith("titel:") or i.startswith("serie:")))


def starte(an):
    global app
    app = subprocess.Popen([args.app, "-server", args.server, "-server-token", args.server_token,
                            "-einrichtung-hinweise", "aus", "-steuerung-port", args.port, "-steuerung-token", "t",
                            "-wiederherstellen", "an" if an else "aus"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    ende = time.time() + 60
    while time.time() < ende:
        try:
            s, v = st("GET", "/ansicht", frist=5)
            if s == 200 and v.get("bildschirm") == "mediathek" and kacheln():
                return
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(0.5)
    raise SystemExit("App nicht bereit (Mediathek ohne Kacheln)")


def beende():
    global app
    if app:
        time.sleep(1)  # Schreiben im Hintergrund
        app.send_signal(signal.SIGTERM)
        try:
            app.wait(10)
        except subprocess.TimeoutExpired:
            app.kill()
        app = None


def warte(bedingung, sekunden=20):
    ende = time.time() + sekunden
    while time.time() < ende:
        v = bedingung()
        if v:
            return v
        time.sleep(0.5)
    return None


sicherung = ZUSTAND + ".sicherung-pruefung"
hatte = os.path.exists(ZUSTAND)
if hatte:
    shutil.copy2(ZUSTAND, sicherung)
try:
    # 1. Filter, Sortierung, Rollposition
    starte(False)
    st("POST", "/ansicht", {"aktivieren": "filter"})  # alle -> filme
    mit_sortierung = "sortierung" in elemente()
    if mit_sortierung:
        st("POST", "/ansicht", {"aktivieren": "sortierung"})
    time.sleep(5)  # neu sortierte Liste geladen
    # Ein Auftrag genuegt: der Abbruch "nach einer Zeile" (Engine 29) war ein Haenger des Hauptthreads in diagnose_lesen
    # (AVPlayer.eligibleForHDRPlayback, Engine 30); der Auftrag nennt jetzt grund und ende (laengste Luecke)
    st("POST", "/ansicht", {"rollen": 3000, "rollen_sekunden": 2})
    rs = warte(lambda: (lambda r: r if r.get("laeuft") is False else None)(
        (st("GET", "/diagnose")[1].get("mediathek_last") or {}).get("rollen") or {}), 15) or {}
    gesamt = rs.get("punkte") or 0
    rs["gesamt"] = gesamt
    time.sleep(1)
    pruefe(gesamt > 3000, f"gerollt: {rs}")
    g = warte(lambda: (wh().get("gespeicherte_mediathek") or {}).get("oben") and wh()["gespeicherte_mediathek"], 15) \
        or wh().get("gespeicherte_mediathek") or {}
    oben = g.get("oben")
    d = st("GET", "/diagnose")[1]
    reihe = [x.get("id") for x in st("GET", "/ansicht")[1].get("elemente") or []
             if (x.get("id") or "").startswith(("titel:", "serie:"))]
    print(f"      gerollt {((d.get('mediathek_last') or {}).get('rollen') or {})}, sichtbar "
          f"{(d.get('wiederherstellung') or {}).get('sichtbare_kacheln')} Kacheln, oben Index "
          f"{reihe.index(oben) if oben in reihe else '-'} von {len(reihe)}")
    pruefe(bool(oben), f"Rollposition gemerkt: {g}")
    pruefe(g.get("filter") == "filme", f"Filter gemerkt: {g.get('filter')}")
    sortierung = g.get("sortierung")
    if mit_sortierung:
        pruefe(sortierung == "jahr", f"Sortierung gemerkt: {sortierung}")
    beende()
    try:
        datei = json.load(open(ZUSTAND)).get("mediathek") or {}
    except (OSError, ValueError):
        datei = {}
    pruefe(datei.get("oben") == oben and datei.get("filter") == "filme", f"auf der Platte: {datei}")

    starte(True)
    w = warte(lambda: wh().get("roll_ergebnis") and wh(), 20) or {}
    wieder = w.get("mediathek_wiederhergestellt") or {}
    pruefe(wieder.get("filter") == "filme" and wieder.get("oben") == oben, f"wiederhergestellt: {wieder}")
    if mit_sortierung:
        pruefe(wieder.get("sortierung") == sortierung, f"Sortierung wiederhergestellt: {wieder.get('sortierung')}")
    erg = w.get("roll_ergebnis") or ""
    pruefe(erg.startswith(f"gerollt {oben}"), f"roll_ergebnis: {erg}")
    e = elemente()
    pruefe((e.get("filter") or {}).get("text") == "filme", f"Filter in der Ansicht: {(e.get('filter') or {}).get('text')}")
    # Unabhaengig: wenige Punkte rollen, die Stelle aus der echten Sichtbarkeit neu merken
    time.sleep(1)
    st("POST", "/ansicht", {"rollen": 20, "rollen_sekunden": 0.5})
    time.sleep(2)
    neu = (wh().get("gespeicherte_mediathek") or {}).get("oben")
    pruefe(neu is not None, f"nach kurzem Rollen gemerkt: {neu}")
    # Abstand in der Reihenfolge der Kacheln (ansicht_lesen): hoechstens zwei Zeilen (Spalten <= 8 auf dem Mac)
    reihe = [x.get("id") for x in st("GET", "/ansicht")[1].get("elemente") or []
             if (x.get("id") or "").startswith(("titel:", "serie:"))]
    if neu in reihe and oben in reihe:
        pruefe(abs(reihe.index(neu) - reihe.index(oben)) <= 16, f"Raster steht an der Kachel: {oben} -> {neu}")
    else:
        pruefe(False, f"Kacheln nicht in der Ansicht: {oben} {neu} ({len(reihe)} Kacheln)")
    beende()

    # 2. Suche
    starte(False)
    st("POST", "/ansicht", {"suche": "Winter"})
    g = warte(lambda: (wh().get("gespeicherte_mediathek") or {}).get("suche") == "Winter" and wh()["gespeicherte_mediathek"], 15) or {}
    pruefe(g.get("suche") == "Winter", f"Suche gemerkt: {g}")
    st("POST", "/ansicht", {"aktivieren": "filter"})  # Start mit aus: alle -> filme
    g = warte(lambda: (wh().get("gespeicherte_mediathek") or {}).get("filter") == "filme" and wh()["gespeicherte_mediathek"], 15) or {}
    pruefe(g.get("filter") == "filme" and g.get("suche") == "Winter", f"Suche und Filter gemerkt: {g}")
    pruefe(g.get("oben") is None, f"andere Liste beginnt oben: {g.get('oben')}")
    time.sleep(2)
    vorher = kacheln()
    pruefe(len(vorher) > 0, f"Treffer: {len(vorher)}")
    beende()
    starte(True)
    e = warte(lambda: (elemente().get("suche") or {}).get("text") == "Winter" and elemente(), 20) or {}
    pruefe((e.get("suche") or {}).get("text") == "Winter", "Suche im Feld")
    nachher = warte(lambda: kacheln() == vorher and vorher, 15)
    pruefe(nachher == vorher, f"dieselben Treffer ({len(vorher)})")
    pruefe(wh().get("roll_ziel") is None, "kein Rollziel")
    beende()
finally:
    beende()
    if hatte:
        shutil.move(sicherung, ZUSTAND)
    elif os.path.exists(ZUSTAND):
        os.remove(ZUSTAND)

print("ERGEBNIS", "alles wie erwartet" if not fehler else f"{len(fehler)} Fehler")
sys.exit(1 if fehler else 0)
