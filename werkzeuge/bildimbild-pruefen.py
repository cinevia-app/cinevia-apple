#!/usr/bin/env python3
"""Bild-in-Bild pruefen, gegen die Mac-App (der iOS-Simulator kann kein Bild-in-Bild; iPhone: docs/geraetetest.md).

    werkzeuge/bildimbild-pruefen.py [--app build/dd-mac/Build/Products/Debug/Cinevia.app]   # App vorher bauen

Ablauf: Demo-Server, Mac-App neu (-ohne-server, Steuerung mit Token), koppeln, Titel abspielen, dann
bild_im_bild_lesen/_setzen (an, aus), Knopf bild_im_bild in der Ansicht, diagnose_lesen (Glaettung ruht waehrend
Bild-in-Bild), Pause im Bild-in-Bild-Fenster spiegelt sich im Zustand. Die App wird am Ende beendet.
"""
import argparse, importlib.util, json, os, subprocess, sys, time, urllib.request

HIER = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("voll", os.path.join(HIER, "steuerung-vollstaendig.py"))
voll = importlib.util.module_from_spec(spec)
spec.loader.exec_module(voll)


def beende_mac_app():
    # Nur die Mac-App (nach Pfad); "pkill -x Cinevia" traefe auch die App im iOS-Simulator
    subprocess.run(["pkill", "-f", "/Debug/Cinevia.app/Contents/MacOS/Cinevia"], stderr=subprocess.DEVNULL)


def mac_app_neu(pfad, port, token):
    beende_mac_app()
    time.sleep(1)
    # Direkt gestartet, damit das Protokoll der App (stdout) in build/bildimbild-app.log landet
    log = open(os.path.join(voll.WURZEL, "build", "bildimbild-app.log"), "w")
    subprocess.Popen([os.path.join(pfad, "Contents", "MacOS", "Cinevia"), "-ohne-server", "-steuerung-port", str(port),
                      "-steuerung-token", token, "-AppleLanguages", "(de)"], stdout=log, stderr=subprocess.STDOUT)
    for _ in range(60):
        try:
            urllib.request.urlopen("http://127.0.0.1:%d/api/v1/gesundheit" % port, timeout=2)
            break
        except Exception:
            time.sleep(0.5)
    else:
        sys.exit("Mac-App antwortet nicht auf Port %d" % port)
    # Bild-in-Bild braucht die Display-Layer in einem Fenster; die App oeffnet es auch bei Startargumenten selbst
    # (App.fensterSicherstellen)
    time.sleep(2)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--app", default=os.path.join(voll.WURZEL, "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
    p.add_argument("--port", type=int, default=47894)
    p.add_argument("--demo-port", type=int, default=8798)
    a = p.parse_args()
    voll.demo_neu(a.demo_port)
    mac_app_neu(a.app, a.port, "bildimbild")
    app = voll.App("http://127.0.0.1:%d" % a.port, "bildimbild")
    app.lade_routen()
    lauf = voll.Lauf(app, "rest", os.path.join(voll.WURZEL, "build", "demo", "server.log"))
    r = lauf.ruf
    try:
        r("server_verbinden", {"adresse": "http://127.0.0.1:%d" % a.demo_port})
        zeilen = len(open(lauf.demo_log, errors="replace").read().splitlines())
        r("server_koppeln", {})
        r("server_koppeln", {"code": lauf.kopplungscode(zeilen)}, schritt="server_koppeln (Code)")
        b = r("bild_im_bild_lesen", schritt="bild_im_bild_lesen ohne Wiedergabe")
        lauf.pruefe("Mac: unterstuetzt, ohne Wiedergabe nicht moeglich", b and b.get("unterstuetzt") and not b.get("moeglich"), str(b))
        r("bild_im_bild_setzen", {"an": True}, erwartet=(409,), schritt="bild_im_bild_setzen ohne Wiedergabe (409)")
        r("wiedergabe_starten", {"titel_id": "tit-2102", "datei_id": "dat-2102"})
        for _ in range(40):
            b = r("bild_im_bild_lesen", schritt="bild_im_bild_lesen (warten auf moeglich)")
            if b and b.get("moeglich"):
                break
            time.sleep(0.25)
        lauf.pruefe("Mac: moeglich, sobald das Video laeuft", b and b.get("moeglich"), str(b))
        a1 = lauf.ansicht()
        lauf.pruefe("Element bild_im_bild", lauf.element(a1, "bild_im_bild") is not None, str(lauf.ids(a1))[:300])
        b = r("bild_im_bild_setzen", {"an": True}, schritt="bild_im_bild_setzen an")
        lauf.pruefe("Bild-in-Bild an", b and b.get("aktiv"), str(b))
        d = r("diagnose_lesen", schritt="diagnose waehrend Bild-in-Bild")
        lauf.pruefe("Glaettung ruht oder ist aus", d is not None and ("Bild-in-Bild" in json.dumps(d, ensure_ascii=False)
                    or "aus" in json.dumps((d or {}).get("glaettung", "aus"), ensure_ascii=False)), json.dumps(d, ensure_ascii=False)[:300])
        a1 = lauf.ansicht()
        lauf.pruefe("Element zeigt aktiv", (lauf.element(a1, "bild_im_bild") or {}).get("details") == "aktiv", str(lauf.element(a1, "bild_im_bild")))
        r("wiedergabe_steuern", {"befehl": "pause"})
        z = r("zustand_lesen", schritt="zustand nach Pause im Bild-in-Bild")
        lauf.pruefe("Pause waehrend Bild-in-Bild", z and z.get("status") == "pausiert", str(z)[:200])
        r("wiedergabe_steuern", {"befehl": "weiter"})
        b = r("bild_im_bild_setzen", {"an": False}, schritt="bild_im_bild_setzen aus")
        lauf.pruefe("Bild-in-Bild aus", b and not b.get("aktiv"), str(b))
        lauf.ansicht(aktivieren="bild_im_bild")
        b = r("bild_im_bild_lesen", schritt="bild_im_bild_lesen nach Knopf")
        lauf.pruefe("Knopf bild_im_bild schaltet an", b and b.get("aktiv"), str(b))
        r("wiedergabe_steuern", {"befehl": "stopp"}, schritt="stopp beendet auch Bild-in-Bild")
        time.sleep(1.5)
        b = r("bild_im_bild_lesen", schritt="bild_im_bild_lesen nach stopp")
        lauf.pruefe("Nach stopp kein Bild-in-Bild", b and not b.get("aktiv"), str(b))
        r("server_trennen")
    finally:
        beende_mac_app()
    fehler = [x for x in lauf.ergebnisse if not x[3]]
    for x in lauf.ergebnisse:
        print("%s %-45s %s" % ("ok    " if x[3] else "FEHLER", x[1][:45], x[4][:300]))
    print("%d Schritte, %d Fehler" % (len(lauf.ergebnisse), len(fehler)))
    sys.exit(1 if fehler else 0)


if __name__ == "__main__":
    main()
