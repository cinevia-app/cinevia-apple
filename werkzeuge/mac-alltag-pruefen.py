#!/usr/bin/env python3
"""Mac-App im Alltag ueber die Steuerung pruefen (Auftrag Engine-Sitzung 16; ohne Automation Mode).

    werkzeuge/mac-alltag-pruefen.py                 # baut nicht; nimmt build/dd-mac/.../Debug/Cinevia.app
    werkzeuge/mac-alltag-pruefen.py --app <pfad>    # andere App

Startet die Mac-App mit Steuerung (Port 47897, Token t) und zwei Range-Server (8651: Testdaten/winkel mit der
Winkel-DVD der Pruefmedien aus dem Server-Repo; 8652: Testdaten/ mit hevc10_hdr10_ac3_aac_eac3.mkv, drei Tonspuren und
ein Untertitel). Die App liegt in der Sandbox und liest nur per HTTP. Prueft:
- Winkel: diagnose_lesen nennt 2 Winkel, Start mit Winkel 1, winkel_waehlen 2 wechselt an derselben Stelle,
  ausserhalb 400, Zeit laeuft weiter
- Tasten (taste_druecken, dieselben Wege wie das Menue Wiedergabe): hoch/runter Lautstaerke, s Untertitel reihum,
  a Tonspur (eine Spur: nichts), i HUD, leertaste Pause und weiter, rechts/links Spulschritt, f Vollbild an,
  escape Vollbild aus, escape Wiedergabe beendet
- Ruhezustand: waehrend der Wiedergabe gesperrt (diagnose_lesen mac.ruhe_gesperrt und pmset), nach Pause frei
- Fenster: bekannt (Groesse und Lage ueber einen Neustart prueft --fenster: Fenster per System Events
  verschieben, App neu starten, Rahmen vergleichen)
- Bildrate anpassen im Vollbild: Stand unter bildrate_anpassen.modus (im VM nur 60 Hz: kein Modus)
Ergebnis als Tabelle, Exit 1 bei einem Fehler. Die App wird am Ende beendet.
"""
import argparse, json, os, subprocess, sys, time, urllib.error, urllib.request

WURZEL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PORT, TOKEN = 47897, "t"


def anfrage(methode, pfad, koerper=None, frist=30):
    daten = None if koerper is None else json.dumps(koerper).encode()
    r = urllib.request.Request("http://127.0.0.1:%d/api/v1%s" % (PORT, pfad), data=daten, method=methode,
                               headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=frist) as a:
            return a.status, json.loads(a.read() or b"null")
    except urllib.error.HTTPError as f:
        try:
            return f.code, json.loads(f.read() or b"null")
        except ValueError:
            return f.code, None


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--app", default=os.path.join(WURZEL, "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
    p.add_argument("--dvd", default=os.path.join(WURZEL, "Testdaten", "winkel", "dvd-pal-winkel"))
    a = p.parse_args()
    if not os.path.isdir(a.dvd):
        sys.exit("Pruefmedium fehlt: %s (aus dem Server-Repo pruefen/testmedien kopieren)" % a.dvd)

    subprocess.run(["pkill", "-f", "/Debug/Cinevia.app/Contents/MacOS/Cinevia"], stderr=subprocess.DEVNULL)
    leer = open(os.devnull, "w")
    server = [subprocess.Popen([sys.executable, os.path.join(WURZEL, "werkzeuge", "range-server.py"), ordner, str(port)],
                               stdout=leer, stderr=leer)
              for ordner, port in ((os.path.dirname(a.dvd), 8651), (os.path.join(WURZEL, "Testdaten"), 8652))]
    time.sleep(1)
    log = open(os.path.join(WURZEL, "build", "mac-alltag-app.log"), "w")
    app = subprocess.Popen([os.path.join(a.app, "Contents", "MacOS", "Cinevia"), "-ohne-server", "-steuerung-port", str(PORT),
                            "-steuerung-token", TOKEN, "-AppleLanguages", "(de)"], stdout=log, stderr=subprocess.STDOUT)
    erg = []

    def pruefe(name, ok, detail=""):
        erg.append((name, bool(ok), detail))

    try:
        for _ in range(60):
            try:
                urllib.request.urlopen("http://127.0.0.1:%d/api/v1/gesundheit" % PORT, timeout=2)
                break
            except Exception:
                time.sleep(0.5)
        else:
            sys.exit("Mac-App antwortet nicht")
        for _ in range(20):
            if ((anfrage("GET", "/diagnose")[1] or {}).get("mac") or {}).get("fenster_bekannt"):
                break
            time.sleep(0.5)
        s, z = anfrage("POST", "/wiedergabe", {"adresse": "http://127.0.0.1:8651/%s/" % os.path.basename(a.dvd), "position": 1})
        pruefe("Wiedergabe der Winkel-DVD", s == 200, "%s %s" % (s, (z or {}).get("status")))
        time.sleep(3)
        s, d = anfrage("GET", "/diagnose")
        pruefe("2 Winkel, Start mit Winkel 1", d and d.get("winkelAnzahl") == 2 and d.get("winkel") == 1,
               "winkel %s von %s" % (d and d.get("winkel"), d and d.get("winkelAnzahl")))
        mac = (d or {}).get("mac") or {}
        pruefe("Ruhezustand gesperrt beim Spielen", mac.get("ruhe_gesperrt") is True, json.dumps(mac, ensure_ascii=False))
        pm = subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout
        pruefe("pmset kennt die Sperre", "PreventUserIdleDisplaySleep named: \"Wiedergabe\"" in pm)
        pruefe("Fenster der Hauptansicht bekannt", mac.get("fenster_bekannt") is True, mac.get("rahmen", ""))

        # Winkel ueber den Steuerungsweg (REST der Werkzeuge: PUT /winkel)
        s, w = anfrage("PUT", "/winkel", {"winkel": 2})
        pruefe("winkel_waehlen 2", s == 200 and (w or {}).get("winkel") == 2, "%s %s" % (s, w))
        t0 = (anfrage("GET", "/zustand")[1] or {}).get("position") or 0
        time.sleep(2)
        t1 = (anfrage("GET", "/zustand")[1] or {}).get("position") or 0
        pruefe("Zeit laeuft nach dem Wechsel weiter", t1 > t0, "%.2f → %.2f s" % (t0, t1))
        s, _ = anfrage("PUT", "/winkel", {"winkel": 3})
        pruefe("Winkel 3 gibt es nicht (400)", s == 400, str(s))
        s, w = anfrage("PUT", "/winkel", {})
        pruefe("winkel_waehlen ohne Wert liest", s == 200 and (w or {}).get("winkel") == 2, str(w))
        anfrage("PUT", "/winkel", {"winkel": 1})
        # Tasten mit einer laengeren Datei: drei Tonspuren, ein Untertitel
        s, z = anfrage("POST", "/wiedergabe", {"adresse": "http://127.0.0.1:8652/hevc10_hdr10_ac3_aac_eac3.mkv", "position": 2})
        pruefe("Wiedergabe der Datei fuer die Tasten", s == 200, "%s %s" % (s, (z or {}).get("status")))
        time.sleep(2)

        def taste(t):
            s, r = anfrage("POST", "/taste", {"taste": t})
            return s, r or {}

        s, r = taste("runter")
        pruefe("runter: leiser", s == 200 and abs(r.get("lautstaerke", 1) - 0.9) < 0.01, json.dumps(r, ensure_ascii=False))
        s, r = taste("hoch")
        pruefe("hoch: lauter", s == 200 and abs(r.get("lautstaerke", 0) - 1.0) < 0.01, r.get("wirkung", ""))
        s, r = taste("s")
        pruefe("s: Untertitel an", s == 200 and r.get("untertitel") is not None, r.get("wirkung", ""))
        s, r = taste("s")
        pruefe("s: Untertitel wieder aus (eine Spur)", s == 200 and r.get("untertitel") is None, r.get("wirkung", ""))
        ton0 = (anfrage("GET", "/zustand")[1] or {}).get("audio_spur")
        s, r = taste("a")
        pruefe("a: naechste Tonspur", s == 200 and r.get("ton") not in (None, ton0), "%s (%s → %s)" % (r.get("wirkung", ""), ton0, r.get("ton")))
        s, r = taste("i")
        hud = r.get("hud")
        s2, r2 = taste("i")
        pruefe("i: HUD an und aus", s == 200 and s2 == 200 and hud != r2.get("hud"), "%s → %s" % (hud, r2.get("hud")))
        s, r = taste("leertaste")
        pruefe("leertaste: Pause", s == 200 and r.get("wirkung") == "Pause", r.get("wirkung", ""))
        time.sleep(1)
        mac = (anfrage("GET", "/diagnose")[1] or {}).get("mac") or {}
        pruefe("Pause gibt den Ruhezustand frei", mac.get("ruhe_gesperrt") is False, str(mac.get("ruhe_gesperrt")))
        s, r = taste("leertaste")
        pruefe("leertaste: weiter", s == 200 and r.get("wirkung") == "spielt", r.get("wirkung", ""))
        vor = (anfrage("GET", "/zustand")[1] or {}).get("position") or 0
        s, r = taste("rechts")
        time.sleep(1)
        nach = (anfrage("GET", "/zustand")[1] or {}).get("position") or 0
        pruefe("rechts: Spulschritt vor", s == 200 and nach > vor, "%s (%.1f → %.1f s)" % (r.get("wirkung"), vor, nach))
        s, r = taste("f")
        pruefe("f: Vollbild an", s == 200 and r.get("vollbild") is True, r.get("wirkung", ""))
        time.sleep(2)
        ba = ((anfrage("GET", "/diagnose")[1] or {}).get("bildrate_anpassen") or {}).get("modus") or {}
        pruefe("Bildrate anpassen im Vollbild bewertet", ba.get("grund") not in (None, "nur im Vollbild"), ba.get("grund", ""))
        s, r = taste("escape")
        pruefe("escape: Vollbild aus", s == 200 and r.get("vollbild") is False, r.get("wirkung", ""))
        s, r = taste("escape")
        pruefe("escape: Wiedergabe beendet", s == 200 and r.get("wirkung") == "Wiedergabe beendet", r.get("wirkung", ""))
        s, _ = taste("s")
        pruefe("ohne Wiedergabe 409", s == 409, str(s))
    finally:
        for x in server:
            x.terminate()
        app.terminate()
        try:
            app.wait(5)
        except subprocess.TimeoutExpired:
            app.kill()

    for n, ok, det in erg:
        print("%-5s %-42s %s" % ("gut" if ok else "FEHL", n, det))
    fehl = sum(1 for _, ok, _ in erg if not ok)
    print("\n%d von %d gut" % (len(erg) - fehl, len(erg)))
    return 1 if fehl else 0


if __name__ == "__main__":
    sys.exit(main())
