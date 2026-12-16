#!/usr/bin/env python3
"""Bedienleiste in der Wiedergabe: blendet nach einigen Sekunden ohne Eingabe aus und kommt mit einer Eingabe zurueck.

    werkzeuge/bedienleiste-pruefen.py [--geraet "Engine-Test Apple TV 4K"]     # App vorher bauen und installieren

Zwei Starts gegen den Demo-Server: (1) ueber die Steuerung (wiedergabe_starten), (2) mit dem Startargument
`-titel tit-2102` (wie -oeffnen ohne Steuerung). Gelesen wird das Element `bedienleiste_sichtbar` aus ansicht_lesen
(Text ja/nein, details: "blendet aus in … s"). Eine Eingabe ist hier `einblenden: bedienung` (derselbe Weg wie Wischen,
Klick oder Play/Pause der Fernbedienung, Oberflaeche.eingabe). Pause haelt die Leiste, Weiter blendet wieder aus.
"""
import argparse, importlib.util, os, subprocess, sys, time

HIER = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("voll", os.path.join(HIER, "steuerung-vollstaendig.py"))
voll = importlib.util.module_from_spec(spec)
spec.loader.exec_module(voll)


def leiste(lauf, schritt):
    a = lauf.ruf("ansicht_lesen", schritt=schritt) or {}
    e = lauf.element(a, "bedienleiste_sichtbar") or {}
    return e.get("text"), e.get("details") or "", a


def pruefe_ausblenden(lauf, wie):
    t, d, _ = leiste(lauf, "%s: kurz nach dem Start" % wie)
    lauf.pruefe("%s: Leiste sichtbar, Ausblenden geplant" % wie, t == "ja" and "blendet aus" in d, "%s %s" % (t, d))
    time.sleep(6.5)
    t, d, a = leiste(lauf, "%s: nach 6,5 s" % wie)
    z = lauf.ruf("zustand_lesen", schritt="%s: Zustand" % wie) or {}
    lauf.pruefe("%s: nach 6,5 s ausgeblendet" % wie, t == "nein" and "bedienung" not in (a.get("eingeblendet") or []),
                "%s %s %s; %s bei %s von %s" % (t, d, a.get("eingeblendet"), z.get("status"), z.get("position"), z.get("dauer")))


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--geraet", default="Engine-Test Apple TV 4K")
    p.add_argument("--port", type=int, default=47896)
    p.add_argument("--demo-port", type=int, default=8799)
    a = p.parse_args()
    voll.demo_neu(a.demo_port)
    voll.app_neu(a.geraet, a.port, "leiste")
    time.sleep(2)
    app = voll.App("http://127.0.0.1:%d" % a.port, "leiste")
    app.lade_routen()
    lauf = voll.Lauf(app, "rest", os.path.join(voll.WURZEL, "build", "demo", "server.log"))
    r = lauf.ruf
    r("server_verbinden", {"adresse": "http://127.0.0.1:%d" % a.demo_port})
    zeilen = len(open(lauf.demo_log, errors="replace").read().splitlines())
    r("server_koppeln", {})
    r("server_koppeln", {"code": lauf.kopplungscode(zeilen)}, schritt="server_koppeln (Code)")
    # (1) Start ueber die Steuerung; tit-2201 ist laenger als die Folgen (Demo-Medien je ~10 s, Ende vor dem Ausblenden vermeiden)
    r("wiedergabe_starten", {"titel_id": "tit-2104", "datei_id": "dat-2104"})
    pruefe_ausblenden(lauf, "Steuerung")
    lauf.ansicht(einblenden=["bedienung"])
    t, d, _ = leiste(lauf, "nach Eingabe")
    lauf.pruefe("Eingabe holt die Leiste zurueck", t == "ja" and "blendet aus" in d, "%s %s" % (t, d))
    r("wiedergabe_steuern", {"befehl": "pause"})
    time.sleep(1)
    t, d, _ = leiste(lauf, "in der Pause")
    lauf.pruefe("Pause: Leiste bleibt", t == "ja" and "bleibt" in d, "%s %s" % (t, d))
    r("wiedergabe_steuern", {"befehl": "stopp"})
    # (2) Start mit -titel (ohne Steuerung gestartet, die Steuerung liest nur)
    subprocess.run(["xcrun", "simctl", "terminate", a.geraet, voll.BUNDLE], stderr=subprocess.DEVNULL)
    subprocess.run(["xcrun", "simctl", "launch", a.geraet, voll.BUNDLE, "-steuerung-port", str(a.port), "-steuerung-token",
                    "leiste", "-titel", "tit-2104", "-datei", "dat-2104", "-AppleLanguages", "(de)"], check=True, stdout=subprocess.DEVNULL)
    for _ in range(80):
        z = None
        try:
            z = app.http("GET", "/api/v1/zustand")[1]
        except Exception:
            pass
        if isinstance(z, dict) and z.get("status") == "spielt":
            break
        time.sleep(0.25)
    # -titel setzt am Weiterschauen-Stand des ersten Starts fort; das Demo-Medium ist nur 10 s lang. Ein Sprung ueber die
    # Steuerung ist keine Eingabe (die Leiste plant dabei nicht neu).
    r("wiedergabe_steuern", {"befehl": "springen", "position": 0}, schritt="-titel: an den Anfang")
    pruefe_ausblenden(lauf, "-titel")
    r("wiedergabe_steuern", {"befehl": "stopp"})
    r("server_trennen")
    fehler = [x for x in lauf.ergebnisse if not x[3]]
    for x in lauf.ergebnisse:
        print("%s %-45s %s" % ("ok    " if x[3] else "FEHLER", x[1][:45], x[4][:300]))
    print("%d Schritte, %d Fehler" % (len(lauf.ergebnisse), len(fehler)))
    sys.exit(1 if fehler else 0)


if __name__ == "__main__":
    main()
