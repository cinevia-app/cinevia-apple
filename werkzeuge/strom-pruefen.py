#!/usr/bin/env python3
"""Energie am Geraet messen (Auftrag Engine 26, Punkt 4; Lauf AP in docs/geraetetest.md, Teil Energie).

Spielt denselben Abschnitt zweimal, erst mit der Automatik der Glaettung, dann mit Glaettung aus, und liest dabei jede
Minute `diagnose_lesen` (`strom`): Akkustand, Netz, Thermik, ob die Glaettung rechnet. Am Ende der Verbrauch in Prozent
je Minute mit und ohne Glaettung (zwischen der ersten und der letzten Akkustufe jedes Abschnitts), der Mehrverbrauch, die
Laufzeit, die das fuer einen vollen Akku bedeutet, und die Thermik ueber die Zeit.

    werkzeuge/strom-pruefen.py --adresse https://<ipad>:47812 --fingerabdruck <sha256> --titel tit-30 --ab 1500 \\
        [--minuten 20] [--json ~/Testdaten/ipad-strom.json]

Vorher am Geraet: Netzteil ab, Akku zwischen 30 und 90 %, Helligkeit fest (Auto-Helligkeit und True Tone aus, sonst
misst man das Licht im Raum), Stromsparmodus aus, keine andere App im Vordergrund. 20 Minuten je Abschnitt geben bei
0,2 bis 0,4 %/min vier bis acht Akkustufen; unter 5 Minuten zwischen zwei Stufen gibt es keine Zahl.

Das Skript stellt den Wunsch der Glaettung am Ende zurueck und beendet die Wiedergabe. Es aendert nichts am Server.
Kopplung und Token wie `geraetetest-steuerung.py` (gemerkt in ~/.filmhort-geraetetest.json).

Ende 0 = Messung vollstaendig (beide Abschnitte mit Zahl), 1 = unvollstaendig oder ein FEHL.
"""
import argparse, importlib.util, json, os, sys, time

HIER = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("geraetetest", os.path.join(HIER, "geraetetest-steuerung.py"))
gt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gt)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--adresse", required=True, help="Steuerung der App: https://<ip>:47812 oder http://127.0.0.1:<port>")
    p.add_argument("--fingerabdruck")
    p.add_argument("--token")
    p.add_argument("--zustand", default=os.path.expanduser("~/.filmhort-geraetetest.json"))
    p.add_argument("--pin-befehl")
    p.add_argument("--geraet-name", default="Strompruefung")
    p.add_argument("--titel", required=True, help="Titel-ID am verbundenen Server")
    p.add_argument("--fassung", help="datei_id einer bestimmten Fassung")
    p.add_argument("--ab", type=float, default=0, help="Startposition in Sekunden (beide Abschnitte beginnen dort)")
    p.add_argument("--minuten", type=float, default=20, help="Dauer je Abschnitt")
    p.add_argument("--trotz-netz", action="store_true", help="auch am Netz laufen (dann nur Thermik, kein Verbrauch)")
    p.add_argument("--json", help="Ergebnis als JSON-Datei")
    a = p.parse_args()
    befunde = []

    def pruefe(text, ok, detail=""):
        print("%-5s %-46s %s" % ("gut" if ok else "FEHL", text, detail), flush=True)
        if not ok:
            befunde.append(text)

    st = gt.Steuerung(a.adresse, a.fingerabdruck)
    gt.token_besorgen(st, a)

    def strom():
        s, d = st.json("GET", "/diagnose")
        return (d or {}).get("strom") or {}, d or {}

    s0, _ = strom()
    jetzt = s0.get("jetzt") or {}
    if not s0:
        raise gt.Abbruch("diagnose_lesen ohne strom: App vor Engine-Sitzung 26?")
    print("Geraet: Akku %s %%, am Netz %s, Stromsparmodus %s, Thermik %s" % (
        jetzt.get("akku_prozent"), jetzt.get("am_netz"), jetzt.get("stromsparen"), jetzt.get("thermik")))
    v0 = s0.get("verbrauch") or {}
    print("Gelernt bisher: mit %s, ohne %s, gilt %s" % (json.dumps(v0.get("mit")), json.dumps(v0.get("ohne")), v0.get("gilt")))
    if jetzt.get("am_netz") is not False and not a.trotz_netz:
        raise gt.Abbruch("Das Geraet haengt am Netz oder nennt keinen Akku (am_netz %s): Netzteil abziehen, oder --trotz-netz "
                         "fuer die Thermik allein" % jetzt.get("am_netz"))
    if jetzt.get("stromsparen"):
        raise gt.Abbruch("Stromsparmodus ist an: dort ruht die Glaettung ohnehin; ausschalten")
    s, g0 = st.json("GET", "/glaettung")
    wunsch = (g0 or {}).get("modus") or "automatisch"
    print("Glaettung: Wunsch %s" % wunsch)

    reihe = []
    proben_vorher = s0.get("proben") or 0

    def abschnitt(name, modus):
        s, g = st.json("POST", "/glaettung", {"modus": modus})
        if s != 200:
            raise gt.Abbruch("glaettung_setzen %s: Status %s %s" % (modus, s, g))
        koerper = {"titel_id": a.titel, "position": a.ab}
        if a.fassung:
            koerper["datei_id"] = a.fassung
        s, z = st.json("POST", "/wiedergabe", koerper)
        if s != 200 or (z or {}).get("status") not in ("spielt", "laedt", "pausiert"):
            raise gt.Abbruch("Wiedergabe starten: Status %s %s" % (s, z))
        print("\nAbschnitt %s: Glaettung %s, %s ab %s s, %s min" % (name, modus, a.titel, a.ab, a.minuten), flush=True)
        ende = time.time() + a.minuten * 60
        beginn = time.time()
        aktiv = set()
        while True:
            time.sleep(min(60, max(1, ende - time.time())))
            st_, d = strom()
            j = st_.get("jetzt") or {}
            gl = d.get("glaettungAktiv")
            z = (st.json("GET", "/zustand")[1] or {})
            aktiv.add(str(gl))
            zeile = {"abschnitt": name, "t_min": round((time.time() - beginn) / 60, 1), "akku_prozent": j.get("akku_prozent"),
                     "am_netz": j.get("am_netz"), "thermik": j.get("thermik"), "glaettung": gl, "status": z.get("status"),
                     "ruht_reichweite": (st_.get("reichweite") or {}).get("ruht")}
            reihe.append(zeile)
            print("  t=%5.1f min  Akku %3s %%  Thermik %-8s Glaettung %-14s %s" % (
                zeile["t_min"], zeile["akku_prozent"], zeile["thermik"], gl, z.get("status")), flush=True)
            if z.get("status") in ("fehler", "leer", "beendet"):
                pruefe("Abschnitt %s: Wiedergabe laeuft durch" % name, False, json.dumps(z)[:160])
                break
            if time.time() >= ende:
                break
        return aktiv

    try:
        mit = abschnitt("mit", "automatisch")
        ohne = abschnitt("ohne", "aus")
    finally:
        st.json("POST", "/glaettung", {"modus": wunsch})
        st.json("POST", "/befehle", {"befehl": "stopp"})

    s1, _ = strom()
    lauf = s1.get("lauf") or {}
    m, o = lauf.get("mit"), lauf.get("ohne")
    print("\nAbschnitte (Verlauf der App, %s Proben, davon %s neu):" % (s1.get("proben"), (s1.get("proben") or 0) - proben_vorher))
    for x in s1.get("abschnitte") or []:
        print("  ab %5s s  %5.1f min  %-5s Netz %-5s Akku %3s -> %3s %%  %s" % (
            x.get("beginn_s"), x.get("minuten") or 0, "glatt" if x.get("glatt") else "ohne", x.get("am_netz"), x.get("akku_von"),
            x.get("akku_bis"), "%.3f %%/min ueber %.1f min" % (x["prozent_je_minute"], x["mess_minuten"])
            if x.get("prozent_je_minute") is not None else "keine Zahl (am Netz, zu kurz oder keine zwei Stufen)"))
    th = s1.get("thermik") or {}
    print("Thermik: mit Glaettung %s min, ohne %s min; Wechsel %s" % (
        json.dumps(th.get("minuten_mit")), json.dumps(th.get("minuten_ohne")),
        ", ".join("%s s %s" % (w.get("t_s"), w.get("thermik")) for w in th.get("wechsel") or [])))
    print()
    pruefe("Abschnitt mit: Glaettung hat gerechnet", any(x not in ("aus", "None") for x in mit), "Modi %s" % sorted(mit))
    pruefe("Abschnitt ohne: Glaettung aus", ohne <= {"aus", "None"}, "Modi %s" % sorted(ohne))
    heiss = [w for w in th.get("wechsel") or [] if w.get("thermik") in ("serious", "critical")]
    pruefe("Thermik bleibt unter serious", not heiss, "serious/critical bei %s" % [w.get("t_s") for w in heiss] if heiss else
           "hoechstens fair")
    ergebnis = {"geraet": jetzt, "reihe": reihe, "strom": s1, "minuten": a.minuten, "titel": a.titel, "ab": a.ab}
    if jetzt.get("am_netz") is False:
        pruefe("Verbrauch mit Glaettung gemessen", m is not None, json.dumps(m))
        pruefe("Verbrauch ohne Glaettung gemessen", o is not None, json.dumps(o))
        if m and o:
            mehr = m["prozent_je_minute"] - o["prozent_je_minute"]
            h_mit, h_ohne = 95 / m["prozent_je_minute"] / 60, 95 / o["prozent_je_minute"] / 60
            ergebnis["auswertung"] = {"mit_prozent_je_minute": m["prozent_je_minute"], "ohne_prozent_je_minute": o["prozent_je_minute"],
                                      "mehr_prozent_je_minute": round(mehr, 3), "laufzeit_mit_h": round(h_mit, 1),
                                      "laufzeit_ohne_h": round(h_ohne, 1)}
            print("\nVerbrauch: mit Glaettung %.3f %%/min, ohne %.3f %%/min, Mehrverbrauch %.3f %%/min (%+.0f %%)" % (
                m["prozent_je_minute"], o["prozent_je_minute"], mehr, mehr / o["prozent_je_minute"] * 100))
            print("Laufzeit von 100 %% bis 5 %%: mit Glaettung %.1f h, ohne %.1f h (Film von 2 h kostet %.0f %% bzw. %.0f %%)" % (
                h_mit, h_ohne, 120 * m["prozent_je_minute"], 120 * o["prozent_je_minute"]))
            v1 = s1.get("verbrauch") or {}
            print("Gelernt (gilt fuer die Regel Reichweite ab %s min je Lage): mit %s, ohne %s, gilt %s" % (
                v1.get("mindest_minuten"), json.dumps(v1.get("mit")), json.dumps(v1.get("ohne")), v1.get("gilt")))
    if a.json:
        with open(os.path.expanduser(a.json), "w", encoding="utf-8") as f:
            json.dump(ergebnis, f, ensure_ascii=False, indent=1)
        print("Ergebnis: %s" % a.json)
    print("Befunde: %d" % len(befunde))
    sys.exit(1 if befunde else 0)


if __name__ == "__main__":
    try:
        main()
    except gt.Abbruch as e:
        print("Abbruch: %s" % e)
        sys.exit(2)
