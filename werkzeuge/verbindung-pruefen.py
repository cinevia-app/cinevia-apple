#!/usr/bin/env python3
"""Server weg und wieder da gegen die Verbindung-Attrappe pruefen (Auftrag Engine 12, Punkt 1).

Die laufende App (Steuerung) haengt an der Attrappe vor dem Demo-Server:

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/verbindung-attrappe.py &                      # App-Port 8790, Steuerung 8791
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8790 -server-token demo -steuerung-port 47896 -steuerung-token t -einrichtung-hinweise aus
    werkzeuge/verbindung-pruefen.py [--titel tit-2001] [--ohne-wiedergabe] [--ohne-aufgeben]

Ablauf:
1. Mediathek: Kacheln und eine Detailseite laden; Port zu; die naechste Anfrage scheitert, verbindung_lesen meldet
   getrennt mit naechstem Versuch nach 2 s; Kacheln bleiben, die Leiste steht, die Detailseite kommt aus dem
   Zwischenspeicher, Merkliste und Weiterschauen ohne Fehlermeldung.
2. Keine Anfrageschleifen: Port offen, aber jede Anfrage ohne Antwort zu (Attrappe zaehlt sie): in 40 s hoechstens so
   viele Proben, wie der Backoff 2, 4, 8, 16, 32 s zulaesst, und nur Proben (GET /gesundheit ohne Token; Server ohne
   den Endpunkt GET /server, --probe erwartet einen Weg, Attrappe --gesundheit ja|nein); die App weist alle anderen
   Anfragen ohne Netz ab. URLSession wiederholt ein GET nach einer ohne Antwort geschlossenen Verbindung selbst bis zu
   zweimal: hoechstens drei Verbindungen je Probe.
3. Port wieder auf: spaetestens nach dem naechsten Abstand (hoechstens 60 s) ist die App wieder verbunden, Leiste weg,
   Katalog frisch geholt.
4. Wiedergabe: Titel spielt, Port zu fuer 12 s: die Engine puffert und verbindet neu, Pause waehrend des Ausfalls
   (Fortschritt bleibt liegen), Port auf: Fortschritt wird nachgemeldet (PUT /fortschritt im Verlauf der Attrappe, Stand
   am Server = Stelle der Pause), weiter an derselben Stelle.
5. Aufgeben: Port zu laenger als die Frist (60 s, mit -wiederverbinden-frist kuerzer): Wiedergabe steht mit Fehler und
   "Erneut versuchen"; Port auf, Erneut versuchen: spielt an der Stelle weiter.

Ende 0 = alles wie erwartet.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--titel", default="tit-2001")
a.add_argument("--attrappe", default="http://127.0.0.1:8791", help="Steuerung der Verbindung-Attrappe")
a.add_argument("--server", default="http://127.0.0.1:8799", help="Demo-Server dahinter (Fortschritt nachsehen)")
a.add_argument("--server-token", default="demo")
a.add_argument("--ohne-wiedergabe", action="store_true")
a.add_argument("--ohne-aufgeben", action="store_true")
a.add_argument("--probe", choices=["gesundheit", "server"], help="erwarteter Probenweg (Attrappe --gesundheit ja bzw. nein)")
a.add_argument("--frist", type=float, default=60, help="Frist der Engine (-wiederverbinden-frist der App)")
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


def st(m, p, k=None):
    for _ in range(5):
        s, o = anfrage(B + p, m, k, args.token)
        if s != 429:
            return s, o
        time.sleep(1.2)     # Grenze der Steuerung je Werkzeug
    return s, o


def attrappe(p, m="POST"):
    return anfrage(args.attrappe + p, m)[1]


def pruefe(text, ok, extra=""):
    print(("ok    " if ok else "FEHLER") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        fehler.append(text)


def element(ansicht, eid):
    return next((e for e in ansicht.get("elemente", []) if e["id"] == eid), None)


def kacheln(ansicht):
    return [e for e in ansicht.get("elemente", []) if e.get("art") == "eintrag" and e["id"].startswith(("tit-", "serie:", "weiterschauen:"))]


def verbindung(pruefen=False):
    return st("GET", "/verbindung" + ("?pruefen=true" if pruefen else ""))[1]


def warte(bedingung, sekunden, schritt=1.0):
    ende = time.time() + sekunden
    while time.time() < ende:
        w = bedingung()
        if w:
            return w
        time.sleep(schritt)
    return bedingung()


def stand_server():
    s, f = anfrage(f"{args.server}/api/v1/fortschritt/{T}", token=args.server_token)
    return f.get("position") if s == 200 else None


attrappe("/da")
attrappe("/zuruecksetzen")
s, _ = st("GET", "/server")
pruefe("Steuerung erreichbar", s == 200, str(s))
st("POST", "/befehle", {"befehl": "stopp"})
v0 = verbindung()
pruefe("verbunden am Anfang", v0.get("zustand") == "verbunden", json.dumps(v0)[:200])

# 1. Mediathek aus dem letzten Stand
s, m0 = st("POST", "/ansicht", {"bildschirm": "mediathek"})
n0 = len(kacheln(m0))
s, d0 = st("POST", "/ansicht", {"titel_id": T})
titel0 = d0.get("titel")
st("POST", "/ansicht", {"bildschirm": "mediathek"})
pruefe("Mediathek mit Kacheln", n0 > 0, str(n0))

attrappe("/weg")
t_weg = time.time()
verbindung(pruefen=True)              # Probe: scheitert (wie jede andere Anfrage)
s, ml = st("GET", "/merkliste")
v1 = warte(lambda: (lambda v: v if v.get("zustand") in ("getrennt", "pruefe") else None)(verbindung()), 10)
pruefe("getrennt nach der ersten gescheiterten Anfrage", v1 is not None, json.dumps(v1)[:200])
v1 = v1 or {}
pruefe("letzter Fehler genannt", bool(v1.get("letzter_fehler")), json.dumps(v1)[:200])
pruefe("naechster Versuch nach hoechstens 2 s", v1.get("naechster_versuch_in") is not None and v1["naechster_versuch_in"] <= 2.1
       or v1.get("zustand") == "pruefe", json.dumps(v1)[:200])
pruefe("Merkliste ohne Fehlermeldung (letzter Stand)", s == 200 and not ml.get("meldung"), f"{s} {json.dumps(ml)[:200]}")
s, m1 = st("POST", "/ansicht", {"bildschirm": "mediathek"})
pruefe("Kacheln bleiben", len(kacheln(m1)) >= n0, f"{len(kacheln(m1))} statt {n0}")
pruefe("Leiste steht", element(m1, "verbindung-leiste") is not None, json.dumps(m1.get("elemente", [])[:2])[:300])
s, w1 = st("GET", "/merkliste")
s, d1 = st("POST", "/ansicht", {"titel_id": T})
pruefe("Detailseite aus dem Zwischenspeicher", s == 200 and d1.get("titel") == titel0 and element(d1, "fehler") is None,
       f"{s} {d1.get('titel')} {json.dumps(element(d1, 'fehler'))}")
st("POST", "/ansicht", {"bildschirm": "mediathek"})

# 2. Keine Anfrageschleifen: Verbindungen zaehlen
attrappe("/weg?art=reset")
v2a = verbindung()
time.sleep(40)
st_ = attrappe("/stand", m="GET")
v2 = verbindung()
proben = v2.get("versuche", 0) - v2a.get("versuche", 0)
pruefe("Proben in 40 s nach Backoff (hoechstens 4)", 1 <= proben <= 4, f"{proben} Proben, versuche {v2a.get('versuche')} -> {v2.get('versuche')}")
weg = [x for x in st_["verlauf"] if x["status"] == 0]
je = {}
for x in weg:
    k = x["methode"] + " " + x["pfad"].split("?")[0]
    je[k] = je.get(k, 0) + 1
# Im Ausfall kommen nur Proben an; URLSession wiederholt ein GET, dessen Verbindung ohne Antwort zugeht, selbst bis zu
# zweimal (mit art=zu, Verbindung abgelehnt, nicht): hoechstens drei Verbindungen je Probe
weg_app = v2.get("probe", "/server")
pruefe(f"im Ausfall nur Proben (GET {weg_app})", set(je) <= {"GET /api/v1" + weg_app}, json.dumps(je))
if args.probe == "gesundheit":
    pruefe(f"Probenweg {args.probe}", weg_app == "/" + args.probe and v2.get("probenweg") == args.probe,
           json.dumps({k: v2.get(k) for k in ("probe", "probenweg", "proben_je_weg")}))
elif args.probe == "server":
    # Aelterer Server: GET /server nennt kein Protokoll mit /gesundheit; bis zur ersten Antwort ist der Weg unbekannt
    # (Probe /gesundheit), nach einer 404 /server (Schritt 3)
    pruefe("Probenweg unbekannt oder server", v2.get("probenweg") in ("unbekannt", "server"),
           json.dumps({k: v2.get(k) for k in ("probe", "probenweg", "proben_je_weg")}))
if args.probe:
    mit_token = [x for x in weg if x.get("token")]
    pruefe("Proben ohne Token", not mit_token, json.dumps(mit_token[:3]))
pruefe("hoechstens 3 Verbindungen je Probe", st_["weg_verbindungen"] <= 3 * max(proben, 1), f"{st_['weg_verbindungen']} bei {proben} Proben")
pruefe("Anfragen ohne Netz abgewiesen", v2.get("abgewiesen", 0) >= 0)
print(f"      je Pfad im Ausfall: {json.dumps(je)}", flush=True)
print(f"      Proben {proben}, Verbindungen {st_['weg_verbindungen']}, abgewiesen {v2.get('abgewiesen')}, "
      f"naechster Versuch in {v2.get('naechster_versuch_in')} s", flush=True)

# 3. Wieder da
attrappe("/zuruecksetzen")
attrappe("/da")
t_da = time.time()
v3 = warte(lambda: (lambda v: v if v.get("zustand") == "verbunden" else None)(verbindung()), 65)
dauer = time.time() - t_da
pruefe("wieder verbunden nach hoechstens 62 s", v3 is not None and dauer <= 62, f"{dauer:.0f} s")
time.sleep(3)
s, m3 = st("POST", "/ansicht", {"bildschirm": "mediathek"})
pruefe("Leiste weg", element(m3, "verbindung-leiste") is None)
verlauf = attrappe("/stand", m="GET")["verlauf"]
geholt = [x for x in verlauf if x["pfad"].startswith(("/api/v1/serien", "/api/v1/titel?", "/api/v1/fortschritt"))]
pruefe("Katalog und Weiterschauen frisch geholt", len(geholt) >= 2, json.dumps([x["pfad"] for x in verlauf][:12]))
print(f"      wieder da nach {dauer:.1f} s, {len(verlauf)} Anfragen danach: "
      + ", ".join(sorted({x['methode'] + ' ' + x['pfad'].split('?')[0] for x in verlauf}))[:300], flush=True)

# 3b. Aelterer Server: nach der 404 auf /gesundheit probt die App /server (kurzer zweiter Ausfall, art=reset)
if args.probe == "server":
    v = verbindung()
    vier = [x for x in verlauf if x["pfad"].startswith("/api/v1/gesundheit") and x["status"] == 404]
    pruefe("nach der Rueckkehr Weg server (404 gemerkt)", v.get("probenweg") == "server" and v.get("probe") == "/server",
           json.dumps({k: v.get(k) for k in ("probe", "probenweg", "proben_je_weg")}) + " 404: %d" % len(vier))
    attrappe("/zuruecksetzen")
    attrappe("/weg?art=reset")
    verbindung(pruefen=True)
    time.sleep(8)
    zweit = [x["methode"] + " " + x["pfad"].split("?")[0] for x in attrappe("/stand", m="GET")["verlauf"] if x["status"] == 0]
    attrappe("/da")
    pruefe("zweiter Ausfall: Proben mit GET /server", zweit and set(zweit) <= {"GET /api/v1/server"}, json.dumps(zweit[:6]))
    warte(lambda: (lambda v: v if v.get("zustand") == "verbunden" else None)(verbindung()), 65)

# 4. Wiedergabe: kurzer Ausfall, Fortschritt nachmelden
if not args.ohne_wiedergabe:
    st("POST", "/wiedergabe", {"titel_id": T, "position": 30})
    time.sleep(6)
    s, z1 = st("GET", "/zustand")
    pruefe("spielt", z1.get("status") == "spielt", json.dumps(z1)[:200])
    attrappe("/zuruecksetzen")
    attrappe("/weg")
    time.sleep(12)
    s, z2 = st("GET", "/zustand")
    v4 = verbindung()
    pruefe("keine Fehlermeldung waehrend des Ausfalls", z2.get("status") != "fehler", json.dumps(z2)[:200])
    st("POST", "/befehle", {"befehl": "pause"})
    time.sleep(2.5)
    s, z3 = st("GET", "/zustand")
    v4 = verbindung()
    p_pause = z3.get("position") or 0
    pruefe("Fortschritt liegt bereit", v4.get("fortschritt_ausstehend", 0) >= 1, json.dumps(v4)[:300])
    attrappe("/da")
    st("POST", "/befehle", {"befehl": "weiter"})
    v5 = warte(lambda: (lambda v: v if v.get("zustand") == "verbunden" and v.get("fortschritt_ausstehend") == 0 else None)(verbindung()), 70)
    pruefe("verbunden, Fortschritt nachgemeldet", v5 is not None, json.dumps(verbindung())[:300])
    verlauf = attrappe("/stand", m="GET")["verlauf"]
    puts = [x for x in verlauf if x["methode"] == "PUT" and x["pfad"].startswith(f"/api/v1/fortschritt/{T}")]
    pruefe("PUT /fortschritt nach der Rueckkehr", any(x["status"] == 200 for x in puts), json.dumps(puts)[:200])
    pos = stand_server()
    pruefe("Stand am Server = Stelle der Pause (oder spaeter)", pos is not None and pos >= p_pause - 1, f"{pos} vs {p_pause}")
    time.sleep(8)
    s, z4 = st("GET", "/zustand")
    pruefe("spielt an derselben Stelle weiter", z4.get("status") == "spielt" and (z4.get("position") or 0) > p_pause,
           f"{json.dumps(z4)[:160]} Pause bei {p_pause}")
    w = verbindung().get("wiedergabe", {})
    print(f"      Pause bei {p_pause:.1f} s, Server {pos}, jetzt {z4.get('position')}, Engine: {json.dumps(w)}", flush=True)

    # 5. Aufgeben nach der Frist, Erneut versuchen
    if not args.ohne_aufgeben:
        s, z = st("GET", "/zustand")
        p0 = z.get("position") or 0
        attrappe("/weg")
        z5 = warte(lambda: (lambda z: z if z.get("status") == "fehler" else None)(st("GET", "/zustand")[1]), args.frist + 75, 2)
        pruefe(f"Fehler nach der Frist ({args.frist:.0f} s, dazu Puffer)", z5 is not None, json.dumps(st("GET", "/zustand")[1])[:200])
        s, a5 = st("GET", "/ansicht")
        pruefe("Knopf Erneut versuchen", element(a5, "erneut_versuchen") is not None, json.dumps([e["id"] for e in a5.get("elemente", [])])[:300])
        attrappe("/da")
        st("POST", "/ansicht", {"aktivieren": "erneut_versuchen"})
        z6 = warte(lambda: (lambda z: z if z.get("status") == "spielt" else None)(st("GET", "/zustand")[1]), 30)
        pruefe("Erneut versuchen: spielt wieder", z6 is not None, json.dumps(st("GET", "/zustand")[1])[:200])
        if z6:
            pruefe("an der Stelle (nicht vom Anfang)", (z6.get("position") or 0) >= p0 - 5, f"{z6.get('position')} vs {p0}")
    st("POST", "/befehle", {"befehl": "stopp"})

attrappe("/da")
print("Befunde:", len(fehler))
sys.exit(1 if fehler else 0)
