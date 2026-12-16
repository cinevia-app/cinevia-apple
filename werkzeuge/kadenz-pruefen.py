#!/usr/bin/env python3
"""Kadenz der Wiedergabe pruefen (docs/offen.md 0s (1), Lauf AL): spielt ueber die Steuerung, liest diagnose_lesen und prueft Schwellen.

    # Mac-App oder Simulator mit -steuerung-port 47896 -steuerung-token t, Testdatei ueber werkzeuge/range-server.py:
    werkzeuge/kadenz-pruefen.py --adresse http://127.0.0.1:47896 --token t --datei http://127.0.0.1:8642/pal_film.vob
    # Geraet im LAN (Token gemerkt oder Kopplung per PIN wie geraetetest-steuerung.py), Titel vom Server:
    werkzeuge/kadenz-pruefen.py --adresse https://192.168.178.127:47812 --fingerabdruck <sha256> --titel tit-215 --ab 600
    werkzeuge/kadenz-pruefen.py … --titel tit-215 --fassung dat-215     # bestimmte Fassung (etwa das DVD-Original)

Ablauf: HUD an (diagnose_anzeige_setzen, nur fuer diesen Start), Wiedergabe ab --ab, 8 s Anlauf, dann --sekunden
lang alle 5 s diagnose_lesen. Gezaehlt wird ueber die Messzeit: verworfene Bilder des Renderers (Zaehler, nicht die
Rate), gezeigte Bilder je Sekunde, Streuung der Darstellungsabstaende (Kadenz aus dem HUD, 5 s Fenster) und ob die
Anzeige ein Vielfaches der Inhaltsrate faehrt. Am Ende HUD aus und Wiedergabe beenden (--weiterspielen laesst sie).

Schwellen (aendern mit --max-verworfen, --max-streuung-ms):
- verworfen je Sekunde ueber die Messzeit hoechstens 0,1 (ein Bild in 10 s; Anlauf und Spulen zaehlen nicht)
- gezeigt je Sekunde bei Ausgaberate +-3 %
- Schub: hoechstens 2 verworfene Bilder je halbe Sekunde (ein Aussetzer, Befund Lauf AL: 6 auf einmal)
- Hauptthread: kein Haenger ueber 100 ms (Ruckel-Protokoll der App, `ruckeln` in diagnose_lesen)
- Streuung: passt die Anzeige (ganze Takte je Bild), hoechstens 2 ms (der gezeigte Puffer wird einen halben Takt nach
  dem Takt gelesen, abseits des Hauptthreads; ein einzelnes Bild einen Takt zu spaet in 5 s ergibt bei 50 Hz schon
  2,5 ms). Dazu das Soll aus der Timebase (`soll_*`): ist es sauber und die Messung nicht, zeigt der Renderer zu spaet; sonst nur
  gemeldet, mit dem erwarteten Wert aus dem Muster (25 an 120 Hz: 3,3 ms; 25 an 60 Hz: 8,2 ms)
Glaettung waehrend der Wiedergabe (Befund des Owners: Anzeige blieb auf dem Modus fuer 23,976, Position danach 751 statt
um 6020 s): --glaettung hoheQualitaet schaltet nach --glaettung-nach Sekunden der Messung um (glaettung_setzen) und prueft
- die Anzeige folgt der neuen Ausgaberate (`kadenz.anzeige_folgt_ausgabe`; im Vollbild umgeschalteter Modus mit ganzem
  Vielfachen der Ausgabe, `bildrate_anpassen.modus.jetzt_hz`), 3 s nach dem Umschalten
- die Position bleibt (erste Abfrage danach: Stelle vorher plus vergangene Zeit, +-5 s) und der Neustart nennt die Glaettung
Die Schwellen der Kadenz gelten dann ab 10 s nach dem Umschalten. Kommt die Glaettung nicht an (VM: kein Frame-Prozessor),
stehen die Pruefungen als info da.

    werkzeuge/kadenz-pruefen.py … --titel tit-30 --ab 6020 --sekunden 60 --glaettung hoheQualitaet --glaettung-nach 15
Ohne Ton (Tonsystem kaputt, Auftrag Engine 23): --ton-aus schaltet vor dem Start den Testbetrieb ohne Ton ein
(`app.ton_aus`, nur Debug und Release-Test; gleich wirkt das Startargument -ton aus). Das Ergebnis nennt den Tonweg in
jedem Fall ("Ton": mit Ton oder "aus (Testbetrieb, Quelle …)"), damit der Befund vermerkt, dass ohne Ton gemessen wurde.
Lauf-Profile (Auftrag Engine 23, Punkt 4): --profil setzt Titel, Fassung, Start und Dauer und prueft die Soll-Felder
des Laufs (Inhalt, Ausgabe mit Glaettung, Anzeige als ganzes Vielfaches mit gleichmaessigen Takten je Bild, Deinterlacer,
Schnitte), dazu --pause (Speicher und Pools in der Pause, Anlauf danach). Ausdruecklich angegebene Werte gehen vor.
    werkzeuge/kadenz-pruefen.py --adresse … --profil blade-runner      # tit-30 ab 1500 s, 24p -> 59,94, 120 Hz: 2 Takte
    werkzeuge/kadenz-pruefen.py --adresse … --profil running-man       # tit-215 dat-1025 ab 600 s, 25p -> 50, 100 Hz: 2 Takte
    werkzeuge/kadenz-pruefen.py --adresse … --profil running-man-dvd   # tit-215 dat-215 (DVD-ISO, nur Mac) ab 600 s
Verdeckt (Auftrag Engine 24, Punkt 2): ist das Fenster verdeckt, der Bildschirm aus oder die App im Hintergrund, ruht
der Wandler (`glaettungSchonungRuht`, Grund `glaettungSchonungGrund`) und laeuft beim Sichtbarwerden ohne Neustart an.
Geprueft in jeder Abfrage ("Verdeckt -> Glaettung ruht"); mit --verdecken SEK blendet das Werkzeug die App (nur auf
diesem Mac, System Events) nach --verdecken-nach Sekunden der Messung so lange aus und prueft danach "Sichtbar ->
Wiederanlauf ohne Neustart" (Ruhe vorbei, keine neuen Neustarts, Zwischenbilder wachsen wieder). Kadenz und verworfen
zaehlen dann ab 10 s nach dem Sichtbarwerden (sonst vor dem Verdecken); --sekunden lang genug waehlen (etwa 60).
    werkzeuge/kadenz-pruefen.py --adresse http://127.0.0.1:47896 --token t --datei … --sekunden 60 --verdecken 15
Ergebnis als Tabelle und mit --json als Datei. Exit 1, wenn eine Schwelle reisst.
"""
import subprocess
import argparse, importlib.util, json, math, os, sys, time

HIER = os.path.dirname(os.path.abspath(__file__))

# Lauf-Profile fuer den Mac-Lauf (Pi-Katalog, Stand 11.11.2026). Running Man: die DVD-Umwandlung hiess bis zum
# 09.11. dat-995 (am Pi geloescht), jetzt dat-1025 (MKV, H.264 25p progressiv, AC-3); dat-215 ist das DVD-Abbild
# (MPEG-2 im Zeilensprung, nur am Mac). zeilensprung: False = Quelle progressiv, kein Deinterlacer; "vorrang" = Quelle
# im Zeilensprung, mit Glaettung arbeitet der Wandler auf den gewebten Bildern (Deinterlacer aus), ohne Glaettung
# webt der Deinterlacer Film zu 25p.
# ausgabe_panel (Befund iPad 9): auf iPhone und iPad faehrt das Panel nur feste Stufen (iPad Pro 120, 60, 40, 30, 24 Hz;
# 100 und 50 Hz gibt es nicht), die Glaettung rechnet 25 Bilder/s dort auf 60/s (120 Hz: 2 Takte je Bild). Die App nennt
# die Stufen in `bildrate_anpassen.panel_hz`; dann gilt ausgabe_panel statt ausgabe.
PROFILE = {
    "blade-runner": {"titel": "tit-30", "ab": 1500, "sekunden": 160, "pause": 15, "inhalt": 23.976, "ausgabe": 59.94,
                     "zeilensprung": False, "text": "Blade Runner 2049, 24p mit Glaettung auf 59,94/s (120 Hz: 2 Takte je Bild)"},
    "running-man": {"titel": "tit-215", "fassung": "dat-1025", "ab": 600, "sekunden": 160, "pause": 15, "inhalt": 25,
                    "ausgabe": 50, "ausgabe_panel": 60, "zeilensprung": False,
                    "text": "Running Man, DVD-Umwandlung (frueher dat-995) 25p mit Glaettung auf 50/s (100 Hz: 2 Takte je Bild), "
                            "auf iPhone und iPad auf 60/s (120 Hz: 2 Takte je Bild)"},
    "running-man-dvd": {"titel": "tit-215", "fassung": "dat-215", "ab": 600, "sekunden": 160, "pause": 15, "inhalt": 25,
                        "ausgabe": 50, "zeilensprung": "vorrang",
                        "text": "Running Man, DVD-Abbild (MPEG-2 im Zeilensprung, nur Mac) mit Glaettung auf 50/s"},
}


def takte_anteil(muster, n):
    """Anteil der Bilder mit n Takten aus dem Muster des HUD ("2:60 3:59": Takte:Anzahl)"""
    zaehler = {}
    for teil in str(muster or "").split():
        try:
            t, c = teil.split(":")
            zaehler[int(t)] = zaehler.get(int(t), 0) + int(c)
        except ValueError:
            continue
    gesamt = sum(zaehler.values())
    return (zaehler.get(n, 0) / gesamt if gesamt else None), zaehler
spec = importlib.util.spec_from_file_location("geraetetest", os.path.join(HIER, "geraetetest-steuerung.py"))
gt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gt)


def erwartete_streuung_ms(hz, rate):
    """Streuung, die schon das Raster ergibt (Bilder auf ganze Takte gelegt), in ms"""
    if not hz or not rate:
        return None
    n = 600
    zeiten = [math.ceil(i / rate * hz - 1e-9) / hz for i in range(n)]
    a = [(b - c) * 1000 for b, c in zip(zeiten[1:], zeiten)]
    m = sum(a) / len(a)
    return math.sqrt(sum((x - m) ** 2 for x in a) / len(a))


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--adresse", required=True, help="Steuerung der App: http://127.0.0.1:<port> oder https://<ip>:47812")
    p.add_argument("--fingerabdruck")
    p.add_argument("--token")
    p.add_argument("--zustand", default=os.path.expanduser("~/.filmhort-geraetetest.json"))
    p.add_argument("--pin-befehl")
    p.add_argument("--geraet-name", default="Kadenzpruefung")
    p.add_argument("--profil", choices=sorted(PROFILE), help="Lauf-Profil: Titel, Fassung, Start, Dauer, Pause und Soll-Felder")
    p.add_argument("--pause", type=float, help="nach der Messung so viele Sekunden pausieren: Speicher und Pools in der Pause, "
                   "Anlauf danach (Profile: 15)")
    quelle = p.add_mutually_exclusive_group()
    quelle.add_argument("--datei", help="Adresse einer Datei (http/file), ohne Server")
    quelle.add_argument("--titel", help="Titel-ID am verbundenen Server")
    p.add_argument("--fassung", help="datei_id einer bestimmten Fassung (sonst handelt die App aus)")
    p.add_argument("--ab", type=float, help="Startposition in Sekunden (Standard 0)")
    p.add_argument("--sekunden", type=float, help="Messdauer (Standard 60)")
    p.add_argument("--max-verworfen", type=float, default=0.1, help="verworfen je Sekunde ueber die Messzeit")
    p.add_argument("--max-streuung-ms", type=float, default=2.0, help="Streuung, wenn die Anzeige passt")
    p.add_argument("--max-schub", type=int, default=2, help="hoechstens so viele verworfene Bilder in einem Schub (0,5 s)")
    p.add_argument("--max-hauptthread-ms", type=float, default=100, help="laengster Haenger des Hauptthreads")
    p.add_argument("--json", help="Ergebnis als JSON-Datei")
    p.add_argument("--weiterspielen", action="store_true")
    p.add_argument("--fenster", action="store_true", help="Mac: im Fenster messen; sonst setzt ein Profil-Lauf Vollbild (Taste f), "
                   "weil der Mac den Anzeigemodus nur im Vollbild umschaltet (Befund afd5091-5), und verlaesst es am Ende")
    p.add_argument("--export", help="am Ende diagnose_exportieren holen und als Datei hier speichern (Ruckel-Protokoll, Kadenz, "
                   "Hoertest, Feedback-Anhang in einer Datei; App ab Engine-Sitzung 19)")
    p.add_argument("--glaettung", help="waehrend der Messung auf diesen Modus schalten (hoheQualitaet, niedrigeLatenz, aus)")
    p.add_argument("--glaettung-nach", type=float, default=15, help="so viele Sekunden nach Messbeginn umschalten")
    p.add_argument("--ton-aus", action="store_true", help="vorher Testbetrieb ohne Ton einschalten (app.ton_aus, bleibt bis "
                   "zum Ende der App; nur Debug und Release-Test)")
    p.add_argument("--verdecken", type=float, help="App waehrend der Messung so viele Sekunden ausblenden (nur dieser Mac, "
                   "System Events): Glaettung ruht, danach Wiederanlauf ohne Neustart")
    p.add_argument("--verdecken-nach", type=float, default=20, help="so viele Sekunden nach Messbeginn ausblenden")
    p.add_argument("--prozess", default="Cinevia", help="Prozessname der App fuer --verdecken")
    a = p.parse_args()
    profil = PROFILE.get(a.profil) or {}
    if not a.datei and not a.titel:
        a.titel = profil.get("titel")
        if a.fassung is None:
            a.fassung = profil.get("fassung")
    if not a.datei and not a.titel:
        p.error("--datei, --titel oder --profil noetig")
    # Start des Profils gilt fuer seinen Titel, nicht fuer eine eigene --datei
    a.ab = a.ab if a.ab is not None else (0 if a.datei else profil.get("ab", 0))
    a.sekunden = a.sekunden if a.sekunden is not None else profil.get("sekunden", 60)
    a.pause = a.pause if a.pause is not None else profil.get("pause", 0)
    if profil:
        print("Profil %s: %s; %s ab %s s, %s s, Pause %s s" % (a.profil, profil["text"], a.datei or "%s %s" % (a.titel, a.fassung or ""),
                                                            a.ab, a.sekunden, a.pause))

    st = gt.Steuerung(a.adresse, a.fingerabdruck)
    gt.token_besorgen(st, a)
    s, _ = st.json("PATCH", "/diagnose/anzeige", {"an": True})
    if s != 200:
        raise gt.Abbruch("HUD einschalten: Status %s" % s)
    if a.ton_aus:
        s, e = st.json("PATCH", "/einstellungen", {"name": "app.ton_aus", "wert": True})
        if s != 200:
            raise gt.Abbruch("Ton aus (app.ton_aus): Status %s %s (Release-Build? Nur Debug und Release-Test kennen ihn)" % (s, e))
        print("Ton: aus (Testbetrieb, app.ton_aus)")
    koerper = {"position": a.ab}
    if a.datei:
        koerper["adresse"] = a.datei
    else:
        koerper["titel_id"] = a.titel
        if a.fassung:
            koerper["datei_id"] = a.fassung
    s, z = st.json("POST", "/wiedergabe", koerper)
    if s != 200 or (z or {}).get("status") not in ("spielt", "laedt", "pausiert"):
        raise gt.Abbruch("Wiedergabe starten: Status %s %s" % (s, z))
    print("Wiedergabe: %s, Fassung %s, Dauer %s s" % (z.get("status"), z.get("datei_id") or "-", z.get("dauer")))
    # Mac: Profil-Lauf im Vollbild (Bildrate anpassen schaltet den Anzeigemodus nur dort um). vollbild = Stand danach;
    # None: kein Mac (tvOS/iPad antworten 409 bzw. ohne Feld)
    vollbild, vollbild_gesetzt = None, False
    if profil and not a.fenster:
        s, t = st.json("POST", "/taste", {"taste": "f"})
        if s == 200 and (t or {}).get("vollbild") is not None:
            if t["vollbild"] is False:
                # war schon im Vollbild, f hat es verlassen: zurueck
                s, t = st.json("POST", "/taste", {"taste": "f"})
            vollbild = bool((t or {}).get("vollbild"))
            vollbild_gesetzt = vollbild
            print("Vollbild: %s" % ("an" if vollbild else "nicht moeglich (%s)" % (t or {}).get("wirkung")))
    elif a.fenster:
        vollbild = False
    time.sleep(8)

    reihe = []
    beginn = None  # Uhr der App bei der ersten Abfrage: was davor liegt, ist Anlauf
    ruckeln = {}   # Eintraege des Ruckel-Protokolls nach (t, art), ueber alle Abfragen gesammelt
    ende = time.time() + a.sekunden
    messbeginn = time.time()
    umschalten = None  # {"t", "zeit_vorher", "antwort"} nach glaettung_setzen
    verdecken = None   # {"von", "bis", "neustarts_vorher"} mit --verdecken
    def sichtbar_setzen(an):
        r = subprocess.run(["osascript", "-e", 'tell application "System Events" to set visible of process "%s" to %s'
                            % (a.prozess, "true" if an else "false")], capture_output=True, text=True, timeout=10)
        if an:
            subprocess.run(["osascript", "-e", 'tell application "%s" to activate' % a.prozess], capture_output=True, timeout=10)
        return r.returncode, (r.stderr or "").strip()
    while True:
        if a.verdecken and verdecken is None and time.time() - messbeginn >= a.verdecken_nach:
            _, d0 = st.json("GET", "/diagnose")
            rc, fehler = sichtbar_setzen(False)
            verdecken = {"von": round(time.time(), 2), "bis": None, "rc": rc, "fehler": fehler,
                         "neustarts_vorher": len((d0 or {}).get("restartReasons") or [])}
            print("  App ausgeblendet (%s s)%s" % (a.verdecken, (" Fehler: %s" % fehler) if rc else ""))
        if verdecken and verdecken["bis"] is None and time.time() >= verdecken["von"] + a.verdecken:
            sichtbar_setzen(True)
            verdecken["bis"] = round(time.time(), 2)
            print("  App wieder sichtbar")
        if a.glaettung and umschalten is None and time.time() - messbeginn >= a.glaettung_nach:
            _, z0 = st.json("GET", "/zustand")
            t0 = time.time()
            s, g = st.json("POST", "/glaettung", {"modus": a.glaettung})
            umschalten = {"t": round(t0, 2), "zeit_vorher": (z0 or {}).get("position"), "status": s, "antwort": g,
                          "dauer_s": round(time.time() - t0, 2)}
            print("  Glaettung %s: Status %s, aktiv %s%s (Stelle vorher %s, Antwort nach %.1f s)" % (
                a.glaettung, s, (g or {}).get("aktiv"), (" Problem: %s" % g["problem"]) if (g or {}).get("problem") else "",
                umschalten["zeit_vorher"], umschalten["dauer_s"]))
            time.sleep(3)
        s, d = st.json("GET", "/diagnose")
        if s == 200 and d:
            k = d.get("kadenz") or {}
            h = d.get("hud") or {}
            reihe.append({"t": round(time.time(), 2), "zeit": d.get("time"), "state": d.get("state"), "kadenz": k,
                          "renderer_angenommen": h.get("renderer_angenommen"), "fassungswahl": d.get("fassungswahl"),
                          "bildrate_anpassen": {x: y for x, y in (d.get("bildrate_anpassen") or {}).items() if x != "ereignisse"},
                          "videoFormat": d.get("videoFormat"), "bildformat": h.get("bildformat"),
                          "glaettungAktiv": d.get("glaettungAktiv"), "restartReasons": d.get("restartReasons"),
                          "glaettung_zahlen": d.get("glaettung_zahlen"), "ton_aus": d.get("ton_aus"),
                          "tonAus": d.get("tonAus"), "tonProblem": d.get("tonProblem"), "zeilensprung": d.get("zeilensprung"),
                          "speicher": d.get("speicher"), "mac": d.get("mac"),
                          "schonung_ruht": d.get("glaettungSchonungRuht"), "schonung_grund": d.get("glaettungSchonungGrund"),
                          "anzeige_verborgen": (d.get("glaettungSchonung") or {}).get("anzeige")})
            print("  t=%6.1f %-8s Anzeige %5s Hz, Ziel %5s, Ausgabe %4s/s, verworfen %s (%s/s), gezeigt %s/s, Streuung %s ms, Takte %s" % (
                d.get("time") or 0, d.get("state"), k.get("anzeige_hz"), k.get("ziel_hz"), k.get("ausgabe_bilder_s"),
                k.get("verworfen"), k.get("verworfen_bilder_s"), k.get("gezeigt_bilder_s"), k.get("streuung_ms"), k.get("muster")))
            if k.get("soll_muster"):
                # Soll aus der Timebase (App ab Engine-Sitzung 19): sauber hier, aber nicht gemessen = Renderer oder Messung
                print("           Soll (Timebase) Takte %s, Streuung %s ms; Versatz gemessen-Soll %s; Abstand zur Taktgrenze >= %s ms" % (
                    k.get("soll_muster"), k.get("soll_streuung_ms"), k.get("soll_versatz"), k.get("soll_grenze_min_ms")))
            # Ruckel-Protokoll (App ab Engine-Sitzung 16, docs/offen.md 0t): neue Eintraege dieser Abfrage zeigen
            r = d.get("ruckeln") or {}
            if beginn is None and r.get("jetzt") is not None:
                beginn = r["jetzt"]
            for e in r.get("eintraege") or []:
                if beginn is None or e.get("t", 0) < beginn:
                    continue
                schluessel = (round(e.get("t", 0), 2), e.get("art"))
                if schluessel in ruckeln:
                    continue
                ruckeln[schluessel] = e
                if e.get("art") in ("verworfen", "hauptthread") or (e.get("ms") or 0) >= 20:
                    print("           %-11s Pos %7s  %6s ms  %s" % (e.get("art"), e.get("position"), e.get("ms", "-"), e.get("detail", "")))
        if time.time() >= ende and not (verdecken and verdecken["bis"] is None):
            break
        time.sleep(5)
    if verdecken and verdecken["bis"] is None:
        sichtbar_setzen(True)
        verdecken["bis"] = round(time.time(), 2)

    # Pause (Mac-Lauf Engine 22): nach 1,5 s ohne Zugriff leert der Wandler die Pools, der Fussabdruck sinkt nach 1-3 s;
    # danach kalter Anlauf ohne neue Spitzen ausser der kalten
    pause = None
    if a.pause and a.pause > 0:
        def speicher_stand(d):
            gz = (d or {}).get("glaettung_zahlen") or {}
            sp = gz.get("speicher") or {}
            br = sp.get("bereiche") or ((d or {}).get("speicher") or {}).get("bereiche") or {}
            return {"footprint_mb": br.get("footprint_mb"), "pools_geleert": sp.get("pools_geleert"),
                    "grund": sp.get("pools_geleert_grund"), "kalt_anlaeufe": gz.get("kalt_anlaeufe"),
                    "glaettungAktiv": (d or {}).get("glaettungAktiv"), "state": (d or {}).get("state"),
                    "spitzen_gesamt": gz.get("spitzen_gesamt")}
        _, d0 = st.json("GET", "/diagnose")
        s0, _ = st.json("POST", "/befehle", {"befehl": "pause"})
        time.sleep(a.pause)
        _, d1 = st.json("GET", "/diagnose")
        s1, _ = st.json("POST", "/befehle", {"befehl": "weiter"})
        time.sleep(10)
        _, d2 = st.json("GET", "/diagnose")
        pause = {"sekunden": a.pause, "status": [s0, s1], "vorher": speicher_stand(d0), "in_der_pause": speicher_stand(d1),
                 "danach": speicher_stand(d2)}
        print("Pause %s s: vorher %s, in der Pause %s, 10 s danach %s" % (a.pause, pause["vorher"], pause["in_der_pause"], pause["danach"]))

    alle = reihe
    def im_verdecken(r):
        return bool(verdecken) and verdecken["von"] - 1 <= r["t"] <= (verdecken["bis"] or r["t"]) + 10
    if verdecken:
        # Kadenz und verworfen ohne das Fenster des Verdeckens: die Zaehler sind fortlaufend, darum nur ein zusammenhaengender
        # Abschnitt, bevorzugt ab 10 s nach dem Sichtbarwerden, sonst der vor dem Verdecken
        danach = [r for r in reihe if r["t"] > (verdecken["bis"] or 0) + 10]
        davor = [r for r in reihe if r["t"] < verdecken["von"] - 1]
        if len(danach) >= 2:
            reihe = danach
        elif len(davor) >= 2:
            reihe = davor
    if umschalten:
        # Kadenz erst ab 10 s nach dem Umschalten (Neustart und Moduswechsel davor zaehlen nicht)
        danach = [r for r in reihe if r["t"] >= umschalten["t"] + 10]
        if len(danach) >= 2:
            reihe = danach
    erst, letzt = reihe[0], reihe[-1]
    k = letzt["kadenz"]
    dauer = max(1e-3, (letzt["zeit"] or 0) - (erst["zeit"] or 0))
    v0, v1 = erst["kadenz"].get("verworfen"), k.get("verworfen")
    verworfen_s = (v1 - v0) / dauer if v0 is not None and v1 is not None else None
    rate = k.get("ausgabe_bilder_s") or k.get("inhalt_bilder_s")
    hz = k.get("anzeige_hz")
    passt = bool(hz and rate and abs(hz / rate - round(hz / rate)) < hz / rate * 0.005)
    erwartet = erwartete_streuung_ms(hz, rate)
    gezeigt = [r["kadenz"].get("gezeigt_bilder_s") for r in reihe[1:] if r["kadenz"].get("gezeigt_bilder_s")]
    streuung = [r["kadenz"].get("streuung_ms") for r in reihe[1:] if r["kadenz"].get("streuung_ms") is not None]

    pruefungen = []
    def pruefe(name, ok, detail):
        pruefungen.append({"pruefung": name, "ok": ok, "detail": detail})
    pruefe("Messung laeuft (HUD)", k.get("messung") == "hud", "messung %s" % k.get("messung"))
    # Befund 556e014-4: waehrend der Wiedergabe keine Abtastung des Anzeigetakts (anzeige_hz fehlt), Renderer
    # verwirft 7-8/s. Im VM nachgestellt: Fenster ausgeblendet -> 5,4/s verworfen, anzeige_hz bleibt aber stehen. Deshalb
    # zaehlt auch die Sichtbarkeit (mac.fenster_sichtbar, nur macOS); sonst sind Kadenz und verworfen nicht aussagekraeftig
    takt = [r["kadenz"].get("anzeige_hz") for r in reihe if r["kadenz"].get("anzeige_hz")]
    verdeckt = [r for r in reihe if (r.get("mac") or {}).get("fenster_sichtbar") is False and not im_verdecken(r)]
    mac = letzt.get("mac") or {}
    pruefe("Anzeige sichtbar und liefert Takte", bool(takt) and not verdeckt,
           "%s von %s Abfragen mit anzeige_hz, %s verdeckt%s" % (len(takt), len(reihe), len(verdeckt), "" if takt and not verdeckt else
           "; Fenster verdeckt oder ausgeblendet, Bildschirm aus/gesperrt oder WindowServer haengt (fenster_sichtbar %s, "
           "app_aktiv %s): Kadenz und verworfen nicht aussagekraeftig" % (mac.get("fenster_sichtbar"), mac.get("app_aktiv"))))
    # Auftrag Engine 24, Punkt 2: verdeckt (Fenster, Bildschirm, Hintergrund) ruht der Wandler; Abfragen in der ersten
    # Sekunde nach dem Verdecken zaehlen nicht (die App wartet 1 s, ein kurzer Blick soll keinen kalten Anlauf kosten)
    def verborgen(r):
        return (r.get("mac") or {}).get("fenster_sichtbar") is False or bool(r.get("anzeige_verborgen"))
    mit_wandler = [r for r in alle if verborgen(r) and (r.get("glaettungAktiv") or "aus") != "aus"
                   and not (verdecken and r["t"] < verdecken["von"] + 2)]
    if mit_wandler:
        if all(r.get("schonung_ruht") is None for r in mit_wandler):
            pruefungen.append({"pruefung": "Verdeckt -> Glaettung ruht", "ok": None,
                               "detail": "App ohne Schonung (glaettungSchonungRuht fehlt, aelter als Engine 24)"})
        else:
            ruhen = [r for r in mit_wandler if r.get("schonung_ruht")]
            pruefe("Verdeckt -> Glaettung ruht", len(ruhen) == len(mit_wandler),
                   "%s von %s verdeckten Abfragen mit Glaettung ruhen; Grund %s" % (
                       len(ruhen), len(mit_wandler), sorted({r.get("schonung_grund") for r in mit_wandler if r.get("schonung_grund")})))
    elif verdecken:
        pruefungen.append({"pruefung": "Verdeckt -> Glaettung ruht", "ok": None,
                           "detail": "keine verdeckte Abfrage mit Glaettung (VM ohne Frame-Prozessor? ausblenden rc %s %s)" % (
                               verdecken.get("rc"), verdecken.get("fehler") or "")})
    if verdecken and verdecken["bis"]:
        nachher = [r for r in alle if r["t"] >= verdecken["bis"] + 3]
        an_vorher = any((r.get("glaettungAktiv") or "aus") != "aus" for r in alle if r["t"] < verdecken["von"])
        if nachher and an_vorher:
            def interp(r):
                return ((r.get("glaettung_zahlen") or {}).get("interpoliert")) or 0
            neustarts = len(nachher[-1].get("restartReasons") or []) - verdecken["neustarts_vorher"]
            waechst = len(nachher) >= 2 and interp(nachher[-1]) > interp(nachher[0])
            pruefe("Sichtbar -> Wiederanlauf ohne Neustart",
                   not nachher[-1].get("schonung_ruht") and neustarts == 0 and waechst,
                   "ruht danach %s, %s neue Neustarts %s, Zwischenbilder %s -> %s" % (
                       nachher[-1].get("schonung_ruht"), neustarts, (nachher[-1].get("restartReasons") or [])[-2:],
                       interp(nachher[0]), interp(nachher[-1])))
        else:
            pruefungen.append({"pruefung": "Sichtbar -> Wiederanlauf ohne Neustart", "ok": None,
                               "detail": "Glaettung vorher nicht aktiv oder keine Abfrage danach (Messzeit zu kurz?)"})
    pruefe("verworfen je s <= %.2f" % a.max_verworfen, verworfen_s is not None and verworfen_s <= a.max_verworfen,
           "%s in %.0f s (%s/s)" % (None if v0 is None else v1 - v0, dauer, None if verworfen_s is None else round(verworfen_s, 3)))
    if gezeigt and rate:
        mittel = sum(gezeigt) / len(gezeigt)
        pruefe("gezeigt je s = Ausgaberate +-3 %", abs(mittel - rate) <= rate * 0.03, "%.2f/s bei %s/s" % (mittel, rate))
    if streuung:
        s_mittel = sum(streuung) / len(streuung)
        # Befund iPad 8: Anzeige 119,93 Hz, Ziel 119,88: die Phase wandert alle ~20 s durch die Taktgrenzen, schon das
        # Soll aus der Timebase streut 1,4 ms. Besser als das Soll kann die Messung nicht sein; die Grenze ist deshalb
        # Soll + 1 ms, mindestens --max-streuung-ms (Soll sauber: wie bisher 2 ms).
        soll = [r["kadenz"].get("soll_streuung_ms") for r in reihe[1:] if r["kadenz"].get("soll_streuung_ms") is not None]
        soll_mittel = sum(soll) / len(soll) if soll else None
        grenze = max(a.max_streuung_ms, (soll_mittel or 0) + 1.0)
        if passt:
            pruefe("Streuung <= %.1f ms (Anzeige passt%s)" % (grenze, ", Soll %.2f + 1" % soll_mittel if grenze > a.max_streuung_ms else ""),
                   s_mittel <= grenze, "%.2f ms, %s Takte je Bild%s" % (
                       s_mittel, round(hz / rate, 2), "" if soll_mittel is None else ", Soll aus der Timebase %.2f ms" % soll_mittel))
            # Still uebergangene Bilder: gezeigt unter der Ausgaberate, Renderer meldet nichts (zwei Bilder im selben Takt,
            # der Layer zeigt nur das spaetere). Haltungen ueber die Takte je Bild hinaus, die das Soll nicht hat.
            je = round(hz / rate)
            def lange(muster):
                n = 0
                for teil in (muster or "").split():
                    t, _, c = teil.partition(":")
                    if t.isdigit() and c.isdigit() and int(t) >= 2 * je:
                        n += int(c)
                return n
            gemessen_lang = sum(lange(r["kadenz"].get("muster")) for r in reihe[1:])
            soll_lang = sum(lange(r["kadenz"].get("soll_muster")) for r in reihe[1:])
            if gezeigt:
                fehlt = rate - sum(gezeigt) / len(gezeigt)
                pruefungen.append({"pruefung": "Still uebergangene Bilder (nur gemeldet)", "ok": None,
                                   "detail": "%.2f/s nicht gezeigt bei 0 verworfen; Haltungen ab %s Takten: gemessen %s, Soll %s" % (
                                       max(0, fehlt), 2 * je, gemessen_lang, soll_lang)})
        else:
            pruefungen.append({"pruefung": "Streuung (Anzeige kein Vielfaches, nur gemeldet)", "ok": None,
                               "detail": "%.2f ms, aus dem Raster erwartet %.2f ms (%s Hz / %s)" % (s_mittel, erwartet or 0, hz, rate)})
    # Aussetzer: Schuebe verworfener Bilder und Haenger des Hauptthreads, mit der naechsten Arbeit (+-1 s)
    eintraege = sorted(ruckeln.values(), key=lambda e: e.get("t", 0))
    if (umschalten or verdecken) and reihe is not alle and erst.get("zeit") is not None:
        # wie die Kadenz: Aussetzer erst ab der ersten Abfrage 10 s nach dem Umschalten bzw. nur im ausgewerteten Abschnitt
        # ausserhalb des Verdeckens
        eintraege = [e for e in eintraege if erst["zeit"] <= (e.get("position") or 0) <= (letzt.get("zeit") or 1e12) + 5]
    if eintraege:
        def anzahl(e):
            try:
                return int(str(e.get("detail", "0")).split()[0])
            except ValueError:
                return 0
        schuebe = [e for e in eintraege if e.get("art") == "verworfen"]
        haupt = [e for e in eintraege if e.get("art") == "hauptthread"]
        groesster = max([anzahl(e) for e in schuebe] or [0])
        pruefe("Schub verworfener Bilder <= %d" % a.max_schub, groesster <= a.max_schub,
               "%d Schuebe, groesster %d Bilder" % (len(schuebe), groesster))
        laengster = max([e.get("ms") or 0 for e in haupt] or [0])
        pruefe("Hauptthread-Haenger <= %.0f ms" % a.max_hauptthread_ms, laengster <= a.max_hauptthread_ms,
               "%d Haenger ueber 50 ms, laengster %.0f ms" % (len(haupt), laengster))
        for e in schuebe + [h for h in haupt if (h.get("ms") or 0) > a.max_hauptthread_ms]:
            nah = [x for x in eintraege if x is not e and x.get("art") != "verworfen" and (x.get("ms") is None or x["ms"] >= 5) and abs(x.get("t", 0) - e.get("t", 0)) <= 1.0]
            pruefungen.append({"pruefung": "Aussetzer bei Pos %s" % e.get("position"), "ok": None,
                               "detail": "%s %s; daneben: %s" % (e.get("art"), e.get("detail") or "%s ms" % e.get("ms"),
                                   ", ".join("%s%s %+.2f s" % (x.get("detail") or x.get("art"), " %s ms" % x["ms"] if x.get("ms") else "",
                                                               x.get("t", 0) - e.get("t", 0)) for x in nah) or "nichts")})
    else:
        pruefungen.append({"pruefung": "Ruckel-Protokoll", "ok": None, "detail": "keins (App vor Engine-Sitzung 16)"})
    # Antwortfrist der Steuerung (W20): 503 app_antwortet_nicht heisst, der Hauptthread stand 5 s (mit Zeitpunkt)
    pruefe("App antwortet (kein 503 app_antwortet_nicht/app_haengt)", not st.haenger,
           "%d Mal App haengt: %s" % (len(st.haenger), st.haenger_text()) if st.haenger else "keine 503")
    if k.get("soll_muster") is not None:
        pruefungen.append({"pruefung": "Soll aus der Timebase", "ok": None,
                           "detail": "Takte %s (Streuung %s ms), Versatz %s, Abstand zur Taktgrenze >= %s ms" % (
                               k.get("soll_muster"), k.get("soll_streuung_ms"), k.get("soll_versatz"), k.get("soll_grenze_min_ms"))})
    if umschalten:
        g = umschalten["antwort"] or {}
        an = g.get("aktiv") == a.glaettung
        pruefungen.append({"pruefung": "Glaettung umgeschaltet", "ok": None if not an else True,
                           "detail": "%s -> aktiv %s%s" % (a.glaettung, g.get("aktiv"), (", Problem: %s" % g["problem"]) if g.get("problem") else "")})
        nach = [r for r in alle if r["t"] >= umschalten["t"] + 3]
        folgt = [r["kadenz"].get("anzeige_folgt_ausgabe") for r in nach]
        def modus(r):
            m = (r.get("bildrate_anpassen") or {}).get("modus") or {}
            return m.get("jetzt_hz") if m.get("umgeschaltet") else None
        vielfach = [(modus(r), r["kadenz"].get("ausgabe_bilder_s")) for r in nach if modus(r)]
        schlecht = [(hz, aus) for hz, aus in vielfach if not (aus and abs(hz / aus - round(hz / aus)) < hz / aus * 0.002)]
        pruefe("Anzeige folgt der Ausgaberate" if an else "Anzeige folgt der Ausgaberate (Glaettung nicht aktiv)",
               bool(folgt) and all(folgt) and not schlecht,
               "anzeige_folgt_ausgabe %s; Modus/Ausgabe %s" % (folgt, sorted(set(vielfach)) or "kein Moduswechsel"))
        if nach and umschalten["zeit_vorher"] is not None:
            r = nach[0]
            erwartet = umschalten["zeit_vorher"] + (r["t"] - umschalten["t"])
            pruefe("Position bleibt beim Umschalten (+-5 s)", r["zeit"] is not None and abs(r["zeit"] - erwartet) <= 5,
                   "vorher %.1f s, danach %.1f s, erwartet %.1f s; Neustarts %s" % (
                       umschalten["zeit_vorher"], r["zeit"] or 0, erwartet, (r.get("restartReasons") or [])[-3:]))
            if an:
                pruefe("Neustart nennt die Glaettung", any("Glaettung" in x for x in (r.get("restartReasons") or [])),
                       "%s" % (r.get("restartReasons") or [])[-3:])
    gz = letzt.get("glaettung_zahlen")
    if gz:
        # Schnitterkennung der Glaettung (App ab Engine-Sitzung 19): an Schnitten das alte Bild statt eines Mischbildes
        pruefungen.append({"pruefung": "Glaettung: Schnitte", "ok": None,
                           "detail": "%s erkannt, %s Helligkeitsspruenge, %s wiederholt, %s interpoliert, letzter bei %s s" % (
                               gz.get("schnitte_erkannt"), gz.get("helligkeitsspruenge"), gz.get("wiederholt"),
                               gz.get("interpoliert"), gz.get("letzter_schnitt_s"))})
        # Sicherheitsnetz (Befund 8051163: Glaettung schaltete sich im Anlauf ab) und Rechenzeit der Signatur
        sn = gz.get("sicherheitsnetz") or {}
        pruefungen.append({"pruefung": "Glaettung: Signatur je Bild", "ok": None,
                           "detail": "Mittel %s us, hoechstens %s us" % (gz.get("signatur_us"), gz.get("signatur_us_max"))})
        if sn:
            pruefe("Glaettung bleibt an (Sicherheitsnetz)", sn.get("urteil") not in ("abgeschaltet", "wuerde_abschalten")
                   and gz.get("wandler_aktiv") is not False,
                   "%s (Modus %s, %s Meldungen); im Anlauf (%s) %s zu spaet, Fenster %s von %s, hoechster Anteil %s%s" % (
                       sn.get("urteil"), sn.get("modus"), sn.get("meldungen"), sn.get("anlauf_grund"), sn.get("zu_spaet_im_anlauf"),
                       sn.get("fenster_zu_spaet"), sn.get("fenster_ausgegeben"), sn.get("hoechster_anteil"),
                       ("; " + sn["grund"]) if sn.get("grund") else ""))
            # Renderer-Sicht und Pipeline-Latenz getrennt (Befund 36bca63)
            pruefungen.append({"pruefung": "Glaettung: Renderer und Pipeline", "ok": None,
                               "detail": "Renderer verwarf %s (Zaehler %s); Pipeline beim Einreihen: %s nach ihrer Zeit (%s ueber ein Bild), "
                                         "Verspaetung im Mittel %s ms, hoechstens %s ms; Vorsprung im Mittel %s ms, kleinster %s ms" % (
                                   sn.get("renderer_verworfen"), sn.get("renderer_zaehler"), sn.get("pipeline_spaet_eingereiht"),
                                   sn.get("pipeline_spaet_ueber_ein_bild"), sn.get("pipeline_verspaetung_ms_mittel"),
                                   sn.get("pipeline_verspaetung_ms_max"), sn.get("pipeline_vorsprung_ms_mittel"),
                                   sn.get("pipeline_vorsprung_ms_min"))})
        pruefungen.append({"pruefung": "Glaettung: Latenzgrenze", "ok": None,
                           "detail": "%s Paare uebersprungen (%s Bilder, %s Aufholphasen), Prozessor %s ms (max %s, Schaetzung %s), "
                                     "Latenz %s ms, Vorsprung zuletzt %s ms, kleinster %s ms" % (
                               gz.get("uebersprungene_paare"), gz.get("uebersprungene_bilder"), gz.get("aufhol_phasen"),
                               gz.get("prozessor_ms_mittel"), gz.get("prozessor_ms_max"), gz.get("prozessor_ms_schaetzung"),
                               gz.get("latenz_ms_mittel"), gz.get("vorsprung_ms_letzter"), gz.get("vorsprung_ms_min"))})
        sp = gz.get("speicher") or {}
        if sp:
            halter = sp.get("halter") or {}
            # Rest = Prozess - vor dem Wandler - Bildpuffer. Negativ (Befund afd5091-5: -225,7 MB), wenn der Stand vor dem
            # Wandler hoeher lag als der Prozess jetzt (Speicher seitdem frei: Lauf davor, Pause mit geleerten Pools,
            # fluechtige Puffer); dann ist er keine Zahl, sondern unsicher
            def rest(x):
                return "unsicher (%s; vor dem Wandler lag der Prozess hoeher, seitdem frei geworden)" % x \
                    if isinstance(x, (int, float)) and x < 0 else "%s MB" % x
            pruefungen.append({"pruefung": "Glaettung: Speicher je Halter", "ok": None,
                               "detail": "Prozess %s MB (footprint %s MB, vor dem Wandler %s, Einrichtung %s), Bildpuffer %s Stueck "
                                         "%s MB, Rest %s; %s" % (
                                   sp.get("prozess_mb"), ((letzt.get("speicher") or {}).get("bereiche") or {}).get("footprint_mb"),
                                   sp.get("grund_mb"), sp.get("einrichtung_mb"), sp.get("bildpuffer_anzahl"),
                                   sp.get("bildpuffer_mb"), rest(sp.get("rest_mb")),
                                   ", ".join("%s %s/%s MB (%s)" % (n, h.get("anzahl"), h.get("mb"), h.get("formate") or "-")
                                             for n, h in sorted(halter.items())))})
            pools = sp.get("pools") or {}
            if pools:
                # Befund f657137: Rest 608 MB; die Pools zeigen, was davon im Umlauf der Glaettung liegt
                # Engine 22: lebende Flaechen je Pool, davon frei, Neuanlagen; Leeren im Leerlauf und in der Ruhe
                pruefungen.append({"pruefung": "Glaettung: Pools", "ok": None,
                                   "detail": "Halter und Pools %s MB, Rest ohne Pools %s, geleert %s (%s); %s" % (
                                       sp.get("mit_pools_mb"), rest(sp.get("rest_ohne_pools_mb")), sp.get("pools_geleert", "-"),
                                       sp.get("pools_geleert_grund") or "-",
                                       ", ".join("%s %s/%s MB frei %s/%s fluechtig %s/%s neu %s (%s)" % (
                                           n, h.get("anzahl"), h.get("mb"), h.get("frei", "-"), h.get("frei_mb", "-"),
                                           h.get("fluechtig", "-"), h.get("fluechtig_mb", "-"),
                                           h.get("neu", "-"), h.get("formate") or "-")
                                                 for n, h in sorted(pools.items())))})
                # Engine 24, Punkt 3: freie Puffer der eigenen Pools fluechtig (zaehlen nicht im Fussabdruck)
                fl = sp.get("pools_fluechtig")
                if fl:
                    pruefungen.append({"pruefung": "Glaettung: Pools fluechtig", "ok": None,
                                       "detail": "an %s, jetzt %s MB fluechtig; %s gesetzt, %s wieder fest, %s vom Kernel geleert" % (
                                           fl.get("an"), fl.get("mb"), fl.get("gesetzt"), fl.get("fest"), fl.get("vom_kernel_geleert"))})
            br = sp.get("bereiche") or {}
            if br:
                # Engine 22 Punkt 2: Speicher je Bereich (Ledger und Regionen nach Tag); Ziel unter 800 MB bei 1080p
                reg = br.get("regionen") or {}
                pruefungen.append({"pruefung": "Speicher unter 800 MB (Prozess)", "ok": (br.get("footprint_mb") or 0) < 800,
                                   "detail": "footprint %s MB (Spitze %s): intern %s, grafik %s, medien %s, neural %s, purgeable %s; "
                                             "Regionen %s" % (
                                       br.get("footprint_mb"), br.get("footprint_spitze_mb"), br.get("intern_mb"),
                                       br.get("grafik_mb"), br.get("medien_mb"), br.get("neural_mb"), br.get("purgeable_mb"),
                                       ", ".join("%s %s" % (n, r.get("mb")) for n, r in
                                                 sorted(reg.items(), key=lambda x: -(x[1].get("mb") or 0))[:8]))})
        an = gz.get("anlauf") or {}
        if gz.get("kalt_anlaeufe") is not None:
            pruefungen.append({"pruefung": "Glaettung: Anlauf nach Luecke (Pause, Ruhe)", "ok": None,
                               "detail": "%s Anlaeufe; zuletzt %s nach %s s: erster Aufruf %s ms, %s Quellbilder" % (
                                   gz.get("kalt_anlaeufe"), an.get("modus"), an.get("nach_luecke_s"), an.get("erster_aufruf_ms"),
                                   an.get("quellbilder"))})
        if gz.get("ueberfaellige_aufrufe") is not None:
            # Befund f657137-2: ein Aufruf ueber der Grenze (500 ms) darf den Takt nicht anhalten; Notlauf, dann Ruhe
            pruefungen.append({"pruefung": "Glaettung: kein Prozessor-Aufruf ueber %s ms" % gz.get("aufruf_grenze_ms"),
                               "ok": gz.get("ueberfaellige_aufrufe") == 0,
                               # Der Prozessor-Waechter (nicht der Takt-Queue-Zaehler "Takt-Aufrufe ueberfaellig" im
                               # Haenger-Protokoll); prozessor_ms_max ist die echte Dauer des laengsten Aufrufs
                               "detail": "Prozessor-Waechter: %s Aufrufe ueberfaellig (zuletzt %s ms, laengster %s ms), %s Paare im "
                                         "Notlauf%s" % (
                                   gz.get("ueberfaellige_aufrufe"), gz.get("letzter_ueberfaelliger_aufruf_ms", "-"),
                                   gz.get("prozessor_ms_max", "-"), gz.get("notlauf_paare"),
                                   ", dann Ruhe" if gz.get("ueberfaellige_aufrufe") and gz.get("ruhe") else "")})
        ko = gz.get("kompakt") or {}
        if ko:
            pruefungen.append({"pruefung": "Glaettung: kompakte Ausgabe", "ok": None,
                               "detail": "aktiv %s, %s, %s Bilder, %s ms im Mittel, hoechstens %s ms, Fehler %s%s" % (
                                   ko.get("aktiv"), ko.get("format", "-"), ko.get("bilder"), ko.get("ms_mittel"), ko.get("ms_max"),
                                   ko.get("fehler"), ("; " + ko["grund"]) if ko.get("grund") else "")})
        ei = gz.get("eingang") or {}
        if ei:
            pruefungen.append({"pruefung": "Glaettung: kompakter Eingang", "ok": None if not ei.get("aktiv") else ei.get("fehler", 0) == 0,
                               "detail": "aktiv %s, Decoder %s, %s Bilder gewandelt, %s wiederverwendet, %s ms im Mittel, hoechstens %s ms, "
                                         "Fehler %s%s" % (ei.get("aktiv"), ei.get("decoder_format", "-"), ei.get("bilder"),
                                                          ei.get("wiederverwendet"), ei.get("ms_mittel"), ei.get("ms_max"), ei.get("fehler"),
                                                          ("; " + ei["grund"]) if ei.get("grund") else "")})
        # Start und Spulen (Auftrag Engine 20, Punkt 3): Ziel unter 1 s bis zum ersten Bild am Mac bei 1080p
        for st in (letzt.get("wiedergabestart") or [])[-4:]:
            an = st.get("anlauf") or {}
            g = st.get("gezeigt_ms")
            pruefungen.append({"pruefung": "Start %s %s s" % (st.get("art"), st.get("ziel_s")), "ok": None if g is None else g < 1000,
                               "detail": "%s; bereit %s, Vorrat %s, Takt %s, Bild %s, Zwischenbild %s ms; Anlauf %s: erster Aufruf %s ms ab %s ms, %s Quellbilder, %s versteckt" % (
                                   st.get("weg"), st.get("bereit_ms"), [a.get("vorrat_ms") for a in st.get("aufsetzen") or []], st.get("spielen_ms"),
                                   g, st.get("zwischenbild_gezeigt_ms"), an.get("modus", "-"), an.get("erster_aufruf_ms"),
                                   an.get("erster_aufruf_beginn_ms"), an.get("quellbilder"), an.get("versteckt"))})
            zg = st.get("zwischenbild_gezeigt_ms")
            if str(st.get("weg", "")).startswith("glaettung"):
                # Ziel Engine 21: erstes Zwischenbild unter 1,2 s auch beim Weiterschauen; Quellbilder im Anlauf hoechstens
                # 4 (Preroll), mehr nur, wenn das Vorwaermen bei laufendem Takt dauert
                pruefungen.append({"pruefung": "Start %s %s s: erstes Zwischenbild" % (st.get("art"), st.get("ziel_s")),
                                   "ok": None if zg is None else zg < 1200,
                                   "detail": "gezeigt %s ms, %s Quellbilder im Anlauf, gewartet ab %s ms" % (
                                       zg, an.get("quellbilder"), an.get("warten_ab_ms"))})
        if gz.get("spitzen_gesamt") is not None:
            pruefungen.append({"pruefung": "Glaettung: Prozessor-Spitzen", "ok": None,
                               "detail": "%s ueber 80 ms, %s Aufrufe nicht fortlaufend; zuletzt: %s" % (
                                   gz.get("spitzen_gesamt"), gz.get("nicht_fortlaufend"),
                                   "; ".join("%s ms %s bei %s s (Vorsprung %s ms, %s MB)" % (x.get("ms"), x.get("art"), x.get("pts"),
                                             x.get("vorsprung_ms"), x.get("speicher_mb")) for x in (gz.get("spitzen") or [])[-5:]) or "-")})
        verlauf = gz.get("verlauf") or []
        if verlauf:
            print("\nVerlauf des Wandlers (je 10 s):")
            print("%7s %6s %6s %6s %8s %8s %8s %8s %8s %4s %4s %4s %8s" % ("t", "paare", "interp", "uebers", "proz_ms", "proz_max",
                  "latenz", "sig_us", "vorspr", "wP", "wA", "dek", "MB") + " %8s %4s" % ("bildMB", "rend"))
            for p in verlauf:
                print("%7.0f %6s %6s %6s %8s %8s %8s %8s %8s %4s %4s %4s %8s" % (p.get("t", 0), p.get("paare"), p.get("interpoliert"),
                      p.get("uebersprungen"), p.get("prozessor_ms"), p.get("prozessor_ms_max"), p.get("latenz_ms"),
                      p.get("signatur_us"), p.get("vorsprung_ms_min"), p.get("wartend_paare"), p.get("wartend_ausgabe"),
                      p.get("decodes"), p.get("speicher_mb")) + " %8s %4s" % (p.get("bildpuffer_mb", "-"), p.get("renderer_bilder", "-")))
    ba = letzt.get("bildrate_anpassen") or {}
    pruefungen.append({"pruefung": "Bildrate anpassen", "ok": None,
                       "detail": "Einstellung %s, Ziel %s Hz, %s" % (ba.get("einstellung"), ba.get("ziel_hz"), ba.get("grund"))})
    if letzt.get("fassungswahl"):
        pruefungen.append({"pruefung": "Fassung", "ok": None, "detail": letzt["fassungswahl"]})
    if pause:
        v, i, n = pause["vorher"], pause["in_der_pause"], pause["danach"]
        if v["pools_geleert"] is not None:
            pruefe("Pause: Pools geleert (leerlauf)", (i["pools_geleert"] or 0) > (v["pools_geleert"] or 0) and i["grund"] == "leerlauf",
                   "geleert %s -> %s, Grund %s" % (v["pools_geleert"], i["pools_geleert"], i["grund"]))
        if v["footprint_mb"] is not None and i["footprint_mb"] is not None:
            pruefe("Pause: Speicher sinkt", i["footprint_mb"] < v["footprint_mb"],
                   "footprint %s -> %s MB (10 s danach %s MB)" % (v["footprint_mb"], i["footprint_mb"], n["footprint_mb"]))
        pruefe("Nach der Pause: spielt%s" % (" mit Glaettung" if v["glaettungAktiv"] not in (None, "aus") else ""),
               n["state"] == "playing" and n["glaettungAktiv"] == v["glaettungAktiv"],
               "%s, Glaettung %s (vorher %s), kalte Anlaeufe %s -> %s, Spitzen %s -> %s" % (
                   n["state"], n["glaettungAktiv"], v["glaettungAktiv"], v["kalt_anlaeufe"], n["kalt_anlaeufe"],
                   v["spitzen_gesamt"], n["spitzen_gesamt"]))
    if profil:
        # Soll-Felder des Lauf-Profils (Auftrag Engine 23, Punkt 4)
        inhalt, ausgabe_soll = profil["inhalt"], profil["ausgabe"]
        panel = (letzt.get("bildrate_anpassen") or {}).get("panel_hz")
        if panel and profil.get("ausgabe_panel"):
            ausgabe_soll = profil["ausgabe_panel"]
            print("info   Profil: Anzeige mit festen Stufen %s Hz, Ausgabe-Soll %s/s statt %s/s" % (
                ", ".join("%g" % x for x in panel), ausgabe_soll, profil["ausgabe"]))
        ir, ar = k.get("inhalt_bilder_s"), k.get("ausgabe_bilder_s")
        pruefe("Profil: Inhalt %s/s" % inhalt, ir is not None and abs(ir - inhalt) < 0.05, "%s/s" % ir)
        gl = letzt.get("glaettungAktiv")
        pruefe("Profil: Glaettung an, Ausgabe %s/s" % ausgabe_soll, gl not in (None, "aus") and ar is not None and abs(ar - ausgabe_soll) < 0.1,
               "Glaettung %s, Ausgabe %s/s" % (gl, ar))
        hz = k.get("anzeige_hz")
        n = hz / ausgabe_soll if hz else None
        ganz = n is not None and abs(n - round(n)) < 0.01 * n
        detail = "%s Hz / %s = %s Takte je Bild" % (hz, ausgabe_soll, None if n is None else round(n, 2))
        if vollbild is False and not ganz:
            # Im Fenster schaltet der Mac den Anzeigemodus nicht um: keine Pruefung, nur Auskunft
            pruefungen.append({"pruefung": "Profil: Anzeige ganzes Vielfaches von %s" % ausgabe_soll, "ok": None,
                               "detail": detail + " (Fenster: der Mac schaltet den Anzeigemodus nur im Vollbild um)"})
            print("info   Profil: Anzeige ganzes Vielfaches von %s: %s (Fenster)" % (ausgabe_soll, detail))
        else:
            pruefe("Profil: Anzeige ganzes Vielfaches von %s" % ausgabe_soll, ganz,
                   detail + ("" if ganz else " (kein Vielfaches: Bildrate anpassen an?%s)" % ("" if vollbild else " Vollbild?")))
        if ganz:
            anteil, z = takte_anteil(k.get("muster"), int(round(n)))
            pruefe("Profil: Kadenz %d:%d (gleichmaessig, >= 95 %%)" % (round(n), round(n)), anteil is not None and anteil >= 0.95,
                   "Anteil %s, Takte %s" % (None if anteil is None else round(anteil, 3), z or k.get("muster")))
        zs, kz = letzt.get("zeilensprung"), k.get("zeilensprung")
        if profil["zeilensprung"] is False:
            pruefe("Profil: kein Deinterlacer (Quelle progressiv)", not zs and not kz, "zeilensprung %s, kadenz %s" % (zs, kz))
        else:
            mit_glaettung = gl not in (None, "aus")
            pruefe("Profil: Deinterlacer %s" % ("aus, Wandler hat Vorrang" if mit_glaettung else "an (Film -> 25p)"),
                   (not zs) if mit_glaettung else bool(zs), "Glaettung %s, zeilensprung %s, kadenz %s %s" % (
                       gl, json.dumps(zs)[:160] if zs else None, kz, k.get("zeilensprung_verfahren")))
        g0, g1 = (erst.get("glaettung_zahlen") or {}).get("schnitte_erkannt"), (letzt.get("glaettung_zahlen") or {}).get("schnitte_erkannt")
        pruefe("Profil: Schnitte erkannt (Messzeit)", g1 is not None and g1 > (g0 or 0),
               "%s -> %s, wiederholt %s" % (g0, g1, (letzt.get("glaettung_zahlen") or {}).get("wiederholt")))
    # Tonweg: ohne Ton gemessen (Testbetrieb oder Waechter) gehoert in den Befund
    if alle:
        t = alle[-1]
        ta = t.get("ton_aus") or {}
        if ta.get("testbetrieb"):
            ton = "aus (Testbetrieb, Quelle %s)" % ta.get("quelle")
        elif t.get("tonAus"):
            ton = "aus: %s%s" % (t["tonAus"], " (%s)" % t["tonProblem"] if t.get("tonProblem") else "")
        else:
            ton = "mit Ton"
        pruefungen.append({"pruefung": "Ton", "ok": None, "detail": ton})
    if k.get("zeilensprung"):
        pruefungen.append({"pruefung": "Zeilensprung", "ok": None,
                           "detail": "%s, %s" % (k.get("zeilensprung"), k.get("zeilensprung_verfahren"))})

    print()
    for x in pruefungen:
        print("%-5s %-45s %s" % ({True: "gut", False: "FEHL", None: "info"}[x["ok"]], x["pruefung"], x["detail"]))
    if a.json:
        with open(a.json, "w") as f:
            json.dump({"pruefungen": pruefungen, "reihe": alle, "ruckeln": eintraege, "glaettung_umschalten": umschalten, "verdecken": verdecken,
                       "profil": a.profil, "pause": pause}, f,
                      indent=1, ensure_ascii=False)
    if a.export:
        s, e = st.json("POST", "/diagnose/export", {})
        if s == 200 and (e or {}).get("inhalt") is not None:
            with open(a.export, "w") as f:
                json.dump(e["inhalt"], f, indent=1, ensure_ascii=False)
            print("Diagnose-Export: %s (%s Bytes in der App, Name dort %s)" % (a.export, e.get("bytes"), e.get("datei_name")))
        else:
            print("Diagnose-Export: Status %s %s" % (s, str(e)[:200]))
    st.json("PATCH", "/diagnose/anzeige", {"an": False})
    if vollbild_gesetzt and not a.weiterspielen:
        st.json("POST", "/taste", {"taste": "f"})
    if not a.weiterspielen:
        st.json("POST", "/befehle", {"befehl": "stopp"})
    return 1 if any(x["ok"] is False for x in pruefungen) else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except gt.Abbruch as e:
        print("Abbruch: %s" % e)
        sys.exit(2)
