#!/usr/bin/env python3
"""tvOS Top Shelf pruefen: Demo-Server, App im tvOS-Simulator koppeln, Mediathek laden, dann `top_shelf_lesen`.

    werkzeuge/topshelf-pruefen.py [--geraet "Engine-Test Apple TV 4K"]      # App vorher bauen und installieren

Prueft: Schnappschuss mit den Eintraegen von Weiterschauen, Poster als Datei, Deep Links (abspielen, anzeigen) mit dem
Schema der App; dann den abspielen-Link des ersten Eintrags ueber link_oeffnen (derselbe Weg wie der Tipp in der Top
Shelf) und `zustand_lesen` (spielt den Titel ab dem Stand des Servers). Was die Erweiterung daraus macht, sieht nur das
Geraet; die Erweiterung liest dieselbe Datei (TopShelfSchnappschuss.swift).
"""
import argparse, importlib.util, json, os, sys, time

HIER = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("voll", os.path.join(HIER, "steuerung-vollstaendig.py"))
voll = importlib.util.module_from_spec(spec)
spec.loader.exec_module(voll)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--geraet", default="Engine-Test Apple TV 4K")
    p.add_argument("--port", type=int, default=47893)
    p.add_argument("--demo-port", type=int, default=8799)
    a = p.parse_args()
    voll.demo_neu(a.demo_port)
    voll.app_neu(a.geraet, a.port, "topshelf")
    time.sleep(2)
    app = voll.App("http://127.0.0.1:%d" % a.port, "topshelf")
    app.lade_routen()
    lauf = voll.Lauf(app, "rest", os.path.join(voll.WURZEL, "build", "demo", "server.log"))
    r = lauf.ruf
    e = r("einstellungen_lesen") or {}
    schema = next((x["wert"] for x in e.get("einstellungen", []) if x["name"] == "app.url_schema"), "?")
    r("server_verbinden", {"adresse": "http://127.0.0.1:%d" % a.demo_port})
    zeilen = len(open(lauf.demo_log, errors="replace").read().splitlines())
    r("server_koppeln", {})
    code = lauf.kopplungscode(zeilen)
    r("server_koppeln", {"code": code}, schritt="server_koppeln (Code)")
    lauf.ansicht(bildschirm="mediathek")
    t = None
    for _ in range(40):
        t = r("top_shelf_lesen", schritt="top_shelf_lesen")
        if t and t.get("eintraege"):
            break
        time.sleep(0.5)
    ein = (t or {}).get("eintraege", [])
    lauf.pruefe("Top Shelf: Eintraege aus Weiterschauen", len(ein) >= 2, json.dumps(t, ensure_ascii=False)[:400])
    lauf.pruefe("Top Shelf: Poster als Datei", ein and all(x.get("bild_bytes", 0) > 1000 for x in ein),
                str([(x.get("titel_id"), x.get("bild"), x.get("bild_bytes")) for x in ein]))
    lauf.pruefe("Top Shelf: Links mit dem Schema der App", ein and all(x["abspielen"].startswith(schema + "://abspielen/")
                and x["anzeigen"].startswith(schema + "://") for x in ein), str([(x["abspielen"], x["anzeigen"]) for x in ein]))
    if ein:
        x = ein[0]
        r("link_oeffnen", {"url": x["abspielen"]}, schritt="link_oeffnen (Top Shelf abspielen)")
        z = r("zustand_lesen")
        lauf.pruefe("Tipp spielt den Titel", z and z.get("titel_id") == x["titel_id"] and z.get("status") in ("spielt", "laedt"), str(z)[:300])
        a2 = r("link_oeffnen", {"url": x["anzeigen"]}, schritt="link_oeffnen (Top Shelf anzeigen)")
        lauf.pruefe("Anzeigen oeffnet Titel oder Serie", a2 and a2.get("bildschirm") in ("titel", "serie"), str(a2)[:200])
    r("server_trennen")
    fehler = [x for x in lauf.ergebnisse if not x[3]]
    for x in lauf.ergebnisse:
        print("%s %-45s %s" % ("ok    " if x[3] else "FEHLER", x[1][:45], x[4][:300]))
    print("%d Schritte, %d Fehler" % (len(lauf.ergebnisse), len(fehler)))
    sys.exit(1 if fehler else 0)


if __name__ == "__main__":
    main()
