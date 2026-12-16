#!/usr/bin/env python3
"""Neustart-Ankuendigung des Servers in der App pruefen (Auftrag Engine 26, Punkt 3), gegen die Attrappen.

Kette: App -> Aktualisierung-Attrappe (8787: Aktualisierung, Ereignisstrom, Neustart) -> Verbindung-Attrappe (8790:
langer Stream fuer dat-2001) -> Demo-Server (8799).

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/verbindung-attrappe.py --lange-datei Testdaten/lang_h264_aac.mkv --drossel 16000 &
    werkzeuge/aktualisierung-attrappe.py --port 8787 --ziel http://127.0.0.1:8790 --schritt 1 --neustart 6 --ansage 8 --warten 5 &
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8787 -server-token demo -steuerung-port 47896 -steuerung-token t \\
        -einrichtung-hinweise aus -neustart-takt 1 -verbindung-abstand 0.25
    werkzeuge/neustart-pruefen.py [--attrappe http://127.0.0.1:8787] [--absage]

Ablauf:
1. Ereignisstrom: ohne Geraete-Konto haelt die App einen eigenen Strom (`verbindung_lesen.neustart.strom` eigen).
2. Mediathek: Einspielen ohne laufenden Stream. Die Ansage kommt an (`neustart.zustand` angekuendigt, Restzeit), ueber
   der Mediathek steht "Server startet in n s neu" (statt der Leiste "Server nicht erreichbar"), nach der Zeit "Server
   startet neu …", nach der Rueckkehr ist der Hinweis weg (`wieder_da`), die Mediathek sagt "Der Server läuft wieder.".
3. Wiedergabe, Stream laeuft: Einspielen wartet (`schritt` warten, `wartet_bis`) und endet mit `grund` stream_laeuft; die
   Seite merkt die Rueckfrage (`stream_rueckfrage`); ein zweiter Versuch gibt `409 stream_laeuft`. Mit `trotz_stream`
   laeuft es: Ansage ueber der Wiedergabe, die Engine wartet laenger (`frist_wiedergabe` >= 300 s), waehrend des
   Neustarts ein Sprung an eine neue Stelle (neuer Bereich, Server weg): kein Fehler, danach spielt derselbe Titel an
   der Stelle weiter.
4. Mit --absage (Attrappe mit --absage gestartet): nach der Ansage folgt `server.neustart_abgesagt`; der Hinweis geht,
   `abgesagt` zaehlt, kein Neustart.

Ende 0 = alles wie erwartet.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--server", default="http://127.0.0.1:8799", help="Demo-Server dahinter (Wiedergabestand am Ende loeschen)")
a.add_argument("--server-token", default="demo")
a.add_argument("--titel", default="tit-2001")
a.add_argument("--attrappe", default="http://127.0.0.1:8787", help="Aktualisierung-Attrappe")
a.add_argument("--neu", default="0.3.1")
a.add_argument("--absage", action="store_true", help="die Attrappe laeuft mit --absage: nur Schritt 4")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
T = args.titel
fehler = []


def anfrage(url, m="GET", k=None, token=None, frist=90):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=frist) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, OSError):
        return 0, {}


def st(m, p, k=None):
    for _ in range(5):
        s, o = anfrage(B + p, m, k, args.token)
        if s != 429:
            return s, o
        time.sleep(1.2)     # Grenze der Steuerung je Werkzeug
    return s, o


def attrappe(p, m="POST"):
    """Die Attrappe ist waehrend ihres Neustarts nicht erreichbar: dann {}"""
    return anfrage(args.attrappe + p, m, frist=5)[1]


def pruefe(text, ok, extra=""):
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def element(ansicht, eid):
    return next((e for e in ansicht.get("elemente", []) if e["id"] == eid), None)


def neustart():
    return st("GET", "/verbindung")[1].get("neustart", {})


def zustand():
    return st("GET", "/zustand")[1]


def warte(bedingung, sekunden, schritt=1.0):
    ende = time.time() + sekunden
    while time.time() < ende:
        w = bedingung()
        if w:
            return w
        time.sleep(schritt)
    return bedingung()


def stand_ist(z):
    return lambda: (lambda n: n if n.get("zustand") == z else None)(neustart())


def spielt_ab(position, sekunden=30):
    return warte(lambda: (lambda z: z if z.get("status") == "spielt" and (z.get("position") or 0) >= position - 1 else None)(zustand()),
                 sekunden)


def einspielen(trotz=None):
    k = {"version": args.neu}
    if trotz is not None:
        k["trotz_stream"] = trotz
    return st("POST", "/server/aktualisierung/einspielen", k)


def aktualisierung():
    return st("GET", "/server/aktualisierung")[1]


attrappe("/attrappe/zuruecksetzen")
s, _ = st("GET", "/server")
pruefe("Steuerung erreichbar", s == 200, str(s))
st("POST", "/befehle", {"befehl": "stopp"})
st("POST", "/ansicht", {"bildschirm": "mediathek"})

# 1. Ereignisstrom
n0 = warte(lambda: (lambda n: n if n.get("strom") == "eigen" else None)(neustart()), 15)
pruefe("eigener Ereignisstrom (ohne Geraete-Konto)", n0 is not None, json.dumps(neustart())[:300])
pruefe("Attrappe sieht den Strom", attrappe("/attrappe/stand", "GET").get("stroeme", 0) >= 1)
n0 = n0 or neustart()
pruefe("kein Neustart angekuendigt", n0.get("zustand") == "keiner" and n0.get("text") is None, json.dumps(n0)[:200])

if args.absage:
    # 4. Absage
    st("GET", "/server")
    warte(lambda: (lambda x: x if x.get("zustand") == "verfuegbar" else None)(st("GET", "/server/aktualisierung?jetzt=true")[1]), 15, 1.5)
    s, r = einspielen()
    pruefe("Einspielen begonnen", s in (200, 202), f"{s} {json.dumps(r)[:200]}")
    n1 = warte(stand_ist("angekuendigt"), 20, 0.5)
    pruefe("Ansage kommt an", n1 is not None, json.dumps(neustart())[:300])
    s, an = st("GET", "/ansicht")
    pruefe("Hinweis steht", element(an, "neustart_angekuendigt") is not None)
    n2 = warte(lambda: (lambda n: n if n.get("zustand") == "keiner" and n.get("abgesagt", 0) >= 1 else None)(neustart()), 20, 0.5)
    pruefe("abgesagt: Hinweis weg, gezaehlt", n2 is not None, json.dumps(neustart())[:300])
    s, an = st("GET", "/ansicht")
    pruefe("Hinweis weg, Meldung \"startet doch nicht neu\"", element(an, "neustart_angekuendigt") is None
           and element(an, "neustart_abgesagt") is not None, json.dumps([e["id"] for e in an.get("elemente", [])][:6]))
    pruefe("kein Neustart der Attrappe", attrappe("/attrappe/stand", "GET").get("neustarts") == 0)
    pruefe("Frist der Wiedergabe wieder 60 s", warte(lambda: neustart().get("frist_wiedergabe") == 60, 5) is True,
           str(neustart().get("frist_wiedergabe")))
    print("Befunde:", len(fehler))
    sys.exit(1 if fehler else 0)

# 2. Mediathek: Einspielen ohne Stream (die Seite liest zuerst den Server und das Angebot, wie auf dem Bildschirm)
st("GET", "/server")
ak0 = warte(lambda: (lambda x: x if x.get("zustand") == "verfuegbar" else None)(st("GET", "/server/aktualisierung?jetzt=true")[1]), 15, 1.5)
pruefe("Angebot gelesen", ak0 is not None, json.dumps(aktualisierung())[:300])
s, r = einspielen()
pruefe("Einspielen begonnen (ohne Stream)", s in (200, 202) and r.get("zustand") == "laeuft", f"{s} {json.dumps(r)[:200]}")
n1 = warte(stand_ist("angekuendigt"), 20, 0.5)
pruefe("Ansage kommt an (zustand angekuendigt)", n1 is not None, json.dumps(neustart())[:300])
n1 = n1 or {}
pruefe("Restzeit genannt (hoechstens 8 s)", n1.get("in_sekunden") is not None and 0 < n1["in_sekunden"] <= 8.5, json.dumps(n1)[:200])
pruefe("Fassung und Grund", n1.get("version") == args.neu and n1.get("grund") == "aktualisierung", json.dumps(n1)[:200])
pruefe("Engine wartet laenger (frist_wiedergabe >= 300)", (n1.get("frist_wiedergabe") or 0) >= 300, str(n1.get("frist_wiedergabe")))
s, an = st("GET", "/ansicht")
h = element(an, "neustart_angekuendigt")
pruefe("Mediathek: Hinweis \"Server startet in n s neu\"", h is not None and "startet in" in h.get("text", ""),
       json.dumps(h, ensure_ascii=False))
ak = aktualisierung()
pruefe("Aktualisierung: schritt ankuendigung mit neustart_um", ak.get("schritt") == "ankuendigung" and ak.get("neustart_um"),
       json.dumps(ak)[:300])
n2 = warte(stand_ist("laeuft"), 15, 0.5)
pruefe("nach der Zeit: zustand laeuft", n2 is not None, json.dumps(neustart())[:300])
time.sleep(3)
s, an = st("GET", "/ansicht")
h = element(an, "neustart_angekuendigt")
pruefe("Mediathek: \"Server startet neu\" statt der Leiste \"nicht erreichbar\"",
       h is not None and "startet neu" in h.get("text", "") and element(an, "verbindung-leiste") is None,
       json.dumps([(e["id"], e.get("text")) for e in an.get("elemente", [])][:3], ensure_ascii=False))
n3 = warte(lambda: (lambda n: n if n.get("zustand") == "keiner" and n.get("wieder_da", 0) >= 1 else None)(neustart()), 60)
pruefe("wieder da: Hinweis weg, wieder_da gezaehlt", n3 is not None, json.dumps(neustart())[:300])
s, an = st("GET", "/ansicht")
pruefe("Mediathek: Meldung \"Der Server läuft wieder.\"", element(an, "neustart_fertig") is not None
       and element(an, "neustart_angekuendigt") is None, json.dumps([e["id"] for e in an.get("elemente", [])][:6]))
v = warte(lambda: (lambda x: x if x.get("zustand") == "verbunden" else None)(st("GET", "/verbindung")[1]), 20)
pruefe("Verbindung wieder da", v is not None)
ak = warte(lambda: (lambda x: x if x.get("zustand") == "fertig" else None)(aktualisierung()), 20)
pruefe("Aktualisierung fertig mit der neuen Fassung", ak is not None and ak.get("version") == args.neu, json.dumps(aktualisierung())[:300])
stand = attrappe("/attrappe/stand", "GET")
pruefe("Attrappe: eine Ansage, ein Neustart", stand.get("ansagen") == 1 and stand.get("neustarts") == 1, json.dumps({k: stand.get(k) for k in ("ansagen", "neustarts")}))
print(f"      Neustart ueberbrueckt in {(n3 or {}).get('letzte_dauer')} s (Ansage bis Rueckkehr)", flush=True)

# 3. Wiedergabe, Stream laeuft
attrappe("/attrappe/zuruecksetzen")
time.sleep(1)
st("GET", "/server/aktualisierung?jetzt=true")
st("POST", "/wiedergabe", {"titel_id": T, "position": 30})
pruefe("spielt ab 30 s", spielt_ab(30) is not None, json.dumps(zustand())[:200])
attrappe("/attrappe/stream?laeuft=ja")
s, r = einspielen()
pruefe("Einspielen ohne trotz_stream begonnen", s in (200, 202), f"{s} {json.dumps(r)[:200]}")
ak = warte(lambda: (lambda x: x if x.get("schritt") == "warten" else None)(aktualisierung()), 15, 1.1)
pruefe("schritt warten mit wartet_bis", ak is not None and (ak or {}).get("wartet_bis"), json.dumps(aktualisierung())[:300])
pruefe("Text \"Wartet auf das Ende der Wiedergabe\"", "Wartet" in ((ak or {}).get("text") or ""), json.dumps((ak or {}).get("text"), ensure_ascii=False))
ak = warte(lambda: (lambda x: x if x.get("zustand") == "fehlgeschlagen" else None)(aktualisierung()), 20, 1.1)
pruefe("endet mit grund stream_laeuft", (ak or {}).get("grund") == "stream_laeuft", json.dumps(aktualisierung())[:300])
pruefe("Seite merkt die Rueckfrage (stream_rueckfrage)", (ak or {}).get("stream_rueckfrage") is True, json.dumps(ak)[:300])
pruefe("keine Ansage ohne Einspielen", neustart().get("zustand") == "keiner")
s, r = einspielen()
pruefe("zweiter Versuch: 409 stream_laeuft", s == 409 and "stream_laeuft" in json.dumps(r), f"{s} {json.dumps(r)[:300]}")
z = zustand()
pruefe("Wiedergabe laeuft unberuehrt weiter", z.get("status") == "spielt", json.dumps(z)[:200])
netz0 = st("GET", "/verbindung")[1].get("wiedergabe", {})
s, r = einspielen(trotz=True)
pruefe("mit trotz_stream: begonnen", s in (200, 202) and r.get("zustand") == "laeuft", f"{s} {json.dumps(r)[:200]}")
n4 = warte(stand_ist("angekuendigt"), 20, 0.5)
pruefe("Ansage waehrend der Wiedergabe", n4 is not None, json.dumps(neustart())[:300])
s, an = st("GET", "/ansicht")
h = element(an, "neustart_angekuendigt")
pruefe("Wiedergabe: Hinweis \"Server startet in n s neu\"", an.get("bildschirm") == "wiedergabe" and h is not None
       and "startet in" in h.get("text", ""), f"{an.get('bildschirm')} {json.dumps(h, ensure_ascii=False)}")
pruefe("spielt waehrend der Ansage", zustand().get("status") == "spielt")
n5 = warte(stand_ist("laeuft"), 15, 0.5)
pruefe("Neustart laeuft", n5 is not None, json.dumps(neustart())[:300])
# Der Server ist weg: ein Sprung braucht einen neuen Bereich
weg = warte(lambda: attrappe("/attrappe/stand", "GET") == {}, 10, 0.3)
pruefe("Attrappe ist weg (Port zu)", weg is True)
st("POST", "/befehle", {"befehl": "springen", "position": 180})
time.sleep(2)
z = zustand()
pruefe("kein Fehler waehrend des Neustarts", z.get("status") != "fehler" and z.get("titel_id") == T, json.dumps(z)[:200])
n6 = warte(lambda: (lambda n: n if n.get("zustand") == "keiner" else None)(neustart()), 60)
pruefe("Neustart vorbei", n6 is not None and n6.get("wieder_da", 0) >= 2, json.dumps(neustart())[:300])
z = spielt_ab(180, 40)
pruefe("spielt an der neuen Stelle weiter (ab 180 s)", z is not None and (z.get("position") or 0) < 230, json.dumps(zustand())[:200])
p1 = (z or {}).get("position") or 0
z2 = warte(lambda: (lambda x: x if x.get("status") == "spielt" and (x.get("position") or 0) > p1 + 1.5 else None)(zustand()), 15)
pruefe("laeuft weiter (Position waechst)", z2 is not None, f"{p1} -> {zustand().get('position')}")
netz1 = st("GET", "/verbindung")[1].get("wiedergabe", {})
pruefe("Engine hat neu verbunden, nicht aufgegeben", netz1.get("wiederverbunden", 0) > netz0.get("wiederverbunden", 0)
       and netz1.get("aufgegeben", 0) == netz0.get("aufgegeben", 0), f"{json.dumps(netz0)} -> {json.dumps(netz1)}")
s, an = st("GET", "/ansicht")
pruefe("Hinweis weg, kein Fehler", element(an, "neustart_angekuendigt") is None and element(an, "fehler") is None)
stand = attrappe("/attrappe/stand", "GET")
pruefe("Attrappe: einmal trotz_stream, einmal 409", stand.get("trotz") == 1 and stand.get("abgelehnt_stream") == 1,
       json.dumps({k: stand.get(k) for k in ("trotz", "abgelehnt_stream", "ansagen", "neustarts")}))
print(f"      Wiedergabe ueber den Neustart: {json.dumps(netz1)}, Dauer {(n6 or {}).get('letzte_dauer')} s", flush=True)
st("POST", "/befehle", {"befehl": "stopp"})
attrappe("/attrappe/stream?laeuft=nein")

# Der Demo-Server hat fuer den Titel keinen Wiedergabestand; die UI-Tests erwarten die Reihe Weiterschauen wie im Katalog
time.sleep(2)
anfrage(f"{args.server}/api/v1/fortschritt/{T}", "DELETE", token=args.server_token)
print("Befunde:", len(fehler))
sys.exit(1 if fehler else 0)
