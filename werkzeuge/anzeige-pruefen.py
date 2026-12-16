#!/usr/bin/env python3
"""Anzeigemodus in der Diagnose: diagnose_lesen liefert unter "anzeige" Modus, gemessene Bildrate, HDR-Stand und die
Anzeigekriterien, die die App fuer das Video gesetzt hat.

    werkzeuge/anzeige-pruefen.py [--geraet "Engine-Test Apple TV 4K"]     # App vorher bauen und installieren

Gegen den Demo-Server: vor der Wiedergabe (keine Kriterien), waehrend (Kriterien mit Bildrate und Dynamik des Videos),
nach dem Stopp (Kriterien wieder weg). Im Simulator gibt es keinen HDMI-Ausgang: umschaltungen bleibt 0 und
anpassen_erlaubt ist, was der Simulator meldet; am Geraet steht dort die Einstellung "Bildrate anpassen".
Ausgabe: je Abruf das Objekt "anzeige", dann die Pruefungen.
"""
import argparse, importlib.util, json, os, sys, time

HIER = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("voll", os.path.join(HIER, "steuerung-vollstaendig.py"))
voll = importlib.util.module_from_spec(spec)
spec.loader.exec_module(voll)


def anzeige(lauf, schritt):
    d = lauf.ruf("diagnose_lesen", {}, schritt="diagnose_lesen " + schritt) or {}
    a = d.get("anzeige") or {}
    print("%-12s %s" % (schritt, json.dumps(a, sort_keys=True, ensure_ascii=False)))
    return a


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--geraet", default="Engine-Test Apple TV 4K")
    p.add_argument("--port", type=int, default=47897)
    p.add_argument("--demo-port", type=int, default=8799)
    a = p.parse_args()
    voll.demo_neu(a.demo_port)
    voll.app_neu(a.geraet, a.port, "anzeige")
    time.sleep(2)
    app = voll.App("http://127.0.0.1:%d" % a.port, "anzeige")
    app.lade_routen()
    lauf = voll.Lauf(app, "rest", os.path.join(voll.WURZEL, "build", "demo", "server.log"))
    r = lauf.ruf
    vorher = anzeige(lauf, "vorher")
    time.sleep(1.5)
    vorher = anzeige(lauf, "vorher+1,5s")
    lauf.pruefe("Modus mit Breite und Hoehe", (vorher.get("modus") or {}).get("breite", 0) > 0, str(vorher))
    lauf.pruefe("Bildrate gemessen", 20 < (vorher.get("gemessen_hz") or 0) < 130, str(vorher.get("gemessen_hz")))
    lauf.pruefe("HDR-Stand gelesen", "hdr_aktiv" in vorher and "edr_aktuell" in vorher, str(vorher))
    lauf.pruefe("ohne Wiedergabe keine Kriterien", "kriterien" not in vorher, str(vorher.get("kriterien")))

    r("server_verbinden", {"adresse": "http://127.0.0.1:%d" % a.demo_port})
    zeilen = len(open(lauf.demo_log, errors="replace").read().splitlines())
    r("server_koppeln", {})
    r("server_koppeln", {"code": lauf.kopplungscode(zeilen)}, schritt="server_koppeln (Code)")
    r("wiedergabe_starten", {"titel_id": "tit-2104", "datei_id": "dat-2104"})
    time.sleep(2)
    w = anzeige(lauf, "Wiedergabe")
    k = w.get("kriterien") or {}
    lauf.pruefe("Wiedergabe: Kriterien gesetzt", k.get("bildrate", 0) > 0 and k.get("dynamik") in ("sdr", "hdr10", "hlg", "dolby_vision"), str(k))
    lauf.pruefe("Wiedergabe: Kriterien am Display-Manager", w.get("kriterien_gesetzt") is True, str(w.get("kriterien_gesetzt")))
    lauf.pruefe("Wiedergabe: Umschaltung nicht offen", w.get("umschaltung_laeuft") is False, str(w.get("umschaltung_laeuft")))
    r("wiedergabe_steuern", {"befehl": "stopp"})
    time.sleep(1)
    n = anzeige(lauf, "nach Stopp")
    lauf.pruefe("nach Stopp: Kriterien zurueckgenommen", "kriterien" not in n and n.get("kriterien_gesetzt") is False, str(n))
    r("server_trennen")
    fehler = [x for x in lauf.ergebnisse if not x[3]]
    for x in lauf.ergebnisse:
        print("%s %-45s %s" % ("ok    " if x[3] else "FEHLER", x[1][:45], x[4][:300]))
    print("%d Schritte, %d Fehler" % (len(lauf.ergebnisse), len(fehler)))
    sys.exit(1 if fehler else 0)


if __name__ == "__main__":
    main()
