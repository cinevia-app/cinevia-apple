#!/usr/bin/env python3
"""Zustand wiederherstellen im tvOS-Simulator pruefen: Beenden und Neustart per simctl, Pruefung ueber die Steuerung.

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/wiederherstellen-pruefen.py [--geraet <UDID>] [--app build/dd-tv/.../Cinevia.app]

Ablauf: App starten (-wiederherstellen an), Detailseite tit-2005 oeffnen, tit-2002 abspielen, bei 6 s anhalten,
App beenden (wie tvOS, das sie aus dem Speicher wirft), neu starten: Pfad Mediathek > tit-2005 wieder da, Karte
"Weiterschauen bei 0:06?", Fortsetzen spielt tit-2002 ab 6 s. Zweiter Neustart nach Fortsetzen und Zurueck: keine Karte.
Dritter Durchgang: Karte, "Mediathek" schliesst sie, die Ansicht bleibt.
"""
import argparse, json, subprocess, sys, time, urllib.request

BUNDLE = "software.juergenkoller.cinevia"
PORT, TOKEN = 47895, "t"
fehler = []


def ruf(methode, pfad, daten=None):
    r = urllib.request.Request("http://127.0.0.1:%d/api/v1%s" % (PORT, pfad), method=methode,
                               data=json.dumps(daten).encode() if daten is not None else None,
                               headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=40) as a:
            return json.loads(a.read() or b"{}")
    except urllib.error.HTTPError as e:
        return {"status": e.code, "fehler": e.read().decode()[:200]}


def pruefe(name, ok, detail=""):
    print(("ok    " if ok else "FEHLER") + " " + name + ("" if ok else "  " + str(detail)[:300]))
    if not ok:
        fehler.append(name)


def starte(a):
    subprocess.run(["xcrun", "simctl", "terminate", a.geraet, BUNDLE], capture_output=True)
    subprocess.run(["xcrun", "simctl", "launch", a.geraet, BUNDLE, "-server", a.server, "-server-token", "demo",
                    "-steuerung-port", str(PORT), "-steuerung-token", TOKEN, "-einrichtung-hinweise", "aus",
                    "-wiederherstellen", "an"], check=True, capture_output=True)
    for _ in range(60):
        time.sleep(0.5)
        try:
            ruf("GET", "/ansicht")
            break
        except Exception:
            pass
    time.sleep(3)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--geraet", default="booted")
    p.add_argument("--server", default="http://127.0.0.1:8799")
    p.add_argument("--app", default="build/dd-tv/Build/Products/Debug-appletvsimulator/Cinevia.app")
    # Grosse Mediathek (Engine 33, Punkt 3): gegen DEMO_SYNTHETISCH=10000 mit --server http://127.0.0.1:8780
    # --titel tit-s8000 (Detailseite tief im Katalog) --spielen tit-0001
    p.add_argument("--titel", default="tit-2005", help="Detailseite, die wiederkommen soll")
    p.add_argument("--spielen", default="tit-2002", help="Titel, der bei 6 s anhaelt")
    a = p.parse_args()
    subprocess.run(["xcrun", "simctl", "install", a.geraet, a.app], check=True)

    # 1. Zustand herstellen
    starte(a)
    ruf("POST", "/ansicht", {"bildschirm": "mediathek"})
    time.sleep(1)
    an = ruf("POST", "/ansicht", {"titel_id": a.titel})
    pruefe("Detailseite", an.get("bildschirm") == "titel", an.get("pfad"))
    z = ruf("POST", "/wiedergabe", {"titel_id": a.spielen})
    pruefe("Wiedergabe Spieltitel", z.get("status") == "spielt", z)
    ruf("POST", "/befehle", {"befehl": "springen", "position": 6})
    ruf("POST", "/befehle", {"befehl": "pause"})
    time.sleep(6.5)
    w = ruf("GET", "/diagnose").get("wiederherstellung", {})
    g = w.get("gespeicherte_wiedergabe") or {}
    pruefe("gespeichert: Spieltitel bei 6 s, Pfad mit Detailseite", g.get("titel_id") == a.spielen and 5 <= g.get("position", 0) <= 7
           and "titel:" + a.titel in w.get("gespeicherter_pfad", w.get("gespeichert_pfad", [])), w)

    # 2. Beenden (wie tvOS) und neu starten
    starte(a)
    an = ruf("GET", "/ansicht")
    pruefe("Neustart: Karte Weiterschauen bei 0:06?", an.get("bildschirm") == "wiederherstellen"
           and any(e["id"] == "wiederherstellen" and "0:06" in e.get("text", "") for e in an.get("elemente", [])), an)
    w = ruf("GET", "/diagnose").get("wiederherstellung", {})
    pruefe("Neustart: Pfad Mediathek > Detailseite wiederhergestellt", w.get("wiederhergestellt") == ["mediathek", "titel:" + a.titel], w)
    an = ruf("POST", "/ansicht", {"aktivieren": "wiederherstellen_fortsetzen"})
    time.sleep(2)
    z = ruf("GET", "/zustand")
    pruefe("Fortsetzen: Spieltitel ab 6 s", z.get("titel_id") == a.spielen and 5 <= z.get("position", 0) <= 9, z)
    ruf("POST", "/befehle", {"befehl": "stopp"})
    time.sleep(1.5)

    # 3. Nach dem Schliessen (Zurueck): keine Karte, Ansicht wieder da
    starte(a)
    an = ruf("GET", "/ansicht")
    pruefe("geschlossen, dann Neustart: keine Karte, Detailseite", an.get("bildschirm") == "titel"
           and an.get("pfad", [])[-1:] == ["titel:" + a.titel], an.get("bildschirm") or an)

    # 4. Unterbrochen, Karte, "Mediathek"
    ruf("POST", "/wiedergabe", {"titel_id": a.spielen})
    ruf("POST", "/befehle", {"befehl": "springen", "position": 7})
    ruf("POST", "/befehle", {"befehl": "pause"})
    time.sleep(6.5)
    starte(a)
    an = ruf("POST", "/ansicht", {"aktivieren": "wiederherstellen_mediathek"})
    time.sleep(1)
    an = ruf("GET", "/ansicht")
    pruefe("Mediathek: Karte zu, Ansicht bleibt (Detailseite)", an.get("bildschirm") == "titel", an.get("bildschirm") or an)
    starte(a)
    an = ruf("GET", "/ansicht")
    pruefe("nach Mediathek und Neustart: keine Karte mehr", an.get("bildschirm") != "wiederherstellen", an.get("bildschirm"))

    print("%d Fehler" % len(fehler))
    sys.exit(1 if fehler else 0)


if __name__ == "__main__":
    main()
