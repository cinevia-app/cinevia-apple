#!/usr/bin/env python3
"""Datei in Bewegung (503 datei_in_bewegung) gegen die Verbindung-Attrappe pruefen (Auftrag Engine 26, Punkt 2).

Die laufende App (Steuerung) haengt an der Attrappe vor dem Demo-Server; die Attrappe liefert den Stream von dat-2001 aus
einer langen Datei (die Demo-Medien sind nur 10 s lang):

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/verbindung-attrappe.py --lange-datei Testdaten/lang_h264_aac.mkv --drossel 16000 &
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8790 -server-token demo -steuerung-port 47896 -steuerung-token t \\
        -einrichtung-hinweise aus -bewegung-frist 20
    werkzeuge/bewegung-pruefen.py [--titel tit-2001] [--datei dat-2001] [--frist 20] [--ohne-aufgeben]

Ablauf:
1. Waehrend der Wiedergabe: Datei 8 s in Bewegung, Sprung an eine neue Stelle (neuer Bereich): kein Fehler, der Hinweis
   "Datei wird verschoben" steht (Ansicht `datei_in_bewegung`, `verbindung_lesen.bewegung.wartet`), danach spielt
   dieselbe `dat-` an der Stelle weiter (Ausgang `weiter`); die Attrappe sah 503 und danach 206 auf demselben Pfad.
2. Ohne Kopf `Retry-After`: die Wartezeit kommt aus `detail_werte.sekunden`.
3. Beim Oeffnen: die Datei ist schon in Bewegung; Stream, Untertitelliste und Kapitel warten, danach spielt der Titel
   an der gewuenschten Stelle (Startposition und Autoplay bleiben).
4. Kapitel der Detailseite: `GET /dateien/{id}/kapitel` wartet und kommt danach (503, dann 200 im Verlauf).
5. Endgueltig weg: nach der Bewegung `404`: die Wiedergabe schliesst, die Mediathek zeigt die Meldung `datei_weg`
   (Ausgang `weg`), kein Knopf "Erneut versuchen" noetig.
6. Aufgeben: Bewegung laenger als die Frist (`-bewegung-frist`, sonst 300 s): Fehler mit "Erneut versuchen" und dem Satz
   "Die Datei wird am Server noch verschoben."; nach dem Ende der Bewegung spielt "Erneut versuchen" an der Stelle.

Ende 0 = alles wie erwartet.
"""
import argparse, json, sys, threading, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--server", default="http://127.0.0.1:8799", help="Demo-Server dahinter (Wiedergabestand am Ende loeschen)")
a.add_argument("--server-token", default="demo")
a.add_argument("--titel", default="tit-2001")
a.add_argument("--datei", default="dat-2001")
a.add_argument("--attrappe", default="http://127.0.0.1:8791", help="Steuerung der Verbindung-Attrappe")
a.add_argument("--frist", type=float, default=300, help="Frist der Engine (-bewegung-frist der App)")
a.add_argument("--ohne-aufgeben", action="store_true")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
T, D = args.titel, args.datei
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


def bewegung():
    return st("GET", "/verbindung")[1].get("bewegung", {})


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


def spielt_ab(position, sekunden=25):
    """Wartet, bis die Wiedergabe laeuft; liefert den Zustand"""
    return warte(lambda: (lambda z: z if z.get("status") == "spielt" and (z.get("position") or 0) >= position - 1 else None)(zustand()),
                 sekunden)


def verlauf_datei(teil):
    return [x for x in attrappe("/stand", m="GET")["verlauf"] if f"/dateien/{D}/{teil}" in x["pfad"]]


attrappe("/da")
attrappe("/bewegen/ende")
attrappe("/zuruecksetzen")
s, _ = st("GET", "/server")
pruefe("Steuerung erreichbar", s == 200, str(s))
st("POST", "/befehle", {"befehl": "stopp"})
b0 = bewegung()
pruefe("verbindung_lesen nennt bewegung", "wartet" in b0 and b0.get("wartet") is False, json.dumps(b0)[:200])

# 1. Waehrend der Wiedergabe
st("POST", "/wiedergabe", {"titel_id": T, "position": 30})
z = spielt_ab(30)
pruefe("spielt ab 30 s", z is not None, json.dumps(zustand())[:200])
attrappe("/zuruecksetzen")
attrappe(f"/bewegen?datei={D}&sekunden=8&danach=weiter")
t0 = time.time()
st("POST", "/befehle", {"befehl": "springen", "position": 150})
b1 = warte(lambda: (lambda b: b if b.get("wartet") else None)(bewegung()), 6, 0.5)
pruefe("Engine wartet (bewegung.wartet)", b1 is not None, json.dumps(bewegung())[:300])
b1 = b1 or {}
pruefe("Datei genannt", b1.get("datei") == D, json.dumps(b1)[:200])
pruefe("naechster Versuch nach der Zeit des Servers (hoechstens 9 s)",
       b1.get("naechster_versuch_in") is not None and 0 < b1["naechster_versuch_in"] <= 9.5, json.dumps(b1)[:200])
s, an = st("GET", "/ansicht")
h = element(an, "datei_in_bewegung")
pruefe("Hinweis \"Datei wird verschoben\" in der Wiedergabe", h is not None and "verschoben" in h.get("text", ""),
       json.dumps([e["id"] for e in an.get("elemente", [])])[:300])
pruefe("kein \"puffert\" daneben", element(an, "puffert") is None)
z1 = zustand()
pruefe("kein Fehler waehrend der Bewegung", z1.get("status") != "fehler" and z1.get("titel_id") == T, json.dumps(z1)[:200])
b2 = warte(lambda: (lambda b: b if not b.get("wartet") and b.get("letzter_ausgang") else None)(bewegung()), 20, 0.5)
dauer = time.time() - t0
pruefe("Bewegung zu Ende mit Ausgang weiter", (b2 or {}).get("letzter_ausgang") == "weiter", json.dumps(bewegung())[:300])
pruefe("nach etwa 8 s (hoechstens 14)", 6 <= dauer <= 14, f"{dauer:.1f} s")
z2 = spielt_ab(150, 20)
pruefe("spielt an der Stelle weiter (ab 150 s)", z2 is not None and (z2.get("position") or 0) < 190, json.dumps(zustand())[:200])
pruefe("dieselbe Datei", (z2 or {}).get("datei_id") == D, json.dumps(z2)[:200])
v = verlauf_datei("stream")
n503 = len([x for x in v if x["status"] == 503])
n206 = len([x for x in v if x["status"] == 206 and x["zeit"] > t0 + 7])
pruefe("Attrappe: 503 auf dem Stream, danach 206", n503 >= 1 and n206 >= 1, f"503: {n503}, 206 danach: {n206}")
pruefe("keine Schleife (hoechstens 6 Antworten 503)", n503 <= 6, str(n503))
s, an = st("GET", "/ansicht")
pruefe("Hinweis wieder weg", element(an, "datei_in_bewegung") is None)
print(f"      Bewegung {dauer:.1f} s, 503: {n503}, Stand {json.dumps(bewegung())}", flush=True)

# 2. Ohne Retry-After: detail_werte.sekunden
attrappe("/zuruecksetzen")
attrappe(f"/bewegen?datei={D}&sekunden=6&danach=weiter&kopf=nein")
t0 = time.time()
st("POST", "/befehle", {"befehl": "springen", "position": 60})
b3 = warte(lambda: (lambda b: b if b.get("wartet") else None)(bewegung()), 6, 0.5)
pruefe("ohne Kopf: wartet nach detail_werte.sekunden", b3 is not None and 0 < (b3.get("naechster_versuch_in") or 0) <= 7.5,
       json.dumps(bewegung())[:300])
z3 = spielt_ab(60, 25)
pruefe("ohne Kopf: spielt ab 60 s weiter", z3 is not None and (z3.get("position") or 0) < 100, json.dumps(zustand())[:200])
st("POST", "/befehle", {"befehl": "stopp"})
time.sleep(1.5)

# 3. Beim Oeffnen schon in Bewegung
attrappe("/zuruecksetzen")
attrappe(f"/bewegen?datei={D}&sekunden=7&danach=weiter")
t0 = time.time()
# wiedergabe_starten antwortet erst, wenn die Wiedergabe steht: nebenher abfragen
start = threading.Thread(target=lambda: st("POST", "/wiedergabe", {"titel_id": T, "position": 90}), daemon=True)
start.start()
b4 = warte(lambda: (lambda b: b if b.get("wartet") else None)(bewegung()), 6, 0.5)
pruefe("Oeffnen: wartet", b4 is not None, json.dumps(bewegung())[:300])
z4 = zustand()
pruefe("Oeffnen: kein Fehler, Titel bleibt", z4.get("status") != "fehler" and z4.get("titel_id") == T, json.dumps(z4)[:200])
start.join(40)
z5 = spielt_ab(90, 30)
pruefe("Oeffnen: spielt danach von selbst ab 90 s", z5 is not None and (z5.get("position") or 0) < 130, json.dumps(zustand())[:200])
wege = bewegung().get("wege", {})
pruefe("Stream und Untertitelliste haben gewartet", wege.get("stream", 0) >= 1 and wege.get("untertitel", 0) >= 1, json.dumps(wege))
v = verlauf_datei("untertitel")
pruefe("Untertitelliste: 503, danach 200", any(x["status"] == 503 for x in v) and any(x["status"] == 200 for x in v),
       json.dumps([(x["pfad"][-24:], x["status"]) for x in v])[:300])
st("POST", "/befehle", {"befehl": "stopp"})
time.sleep(1.5)

# 4. Kapitel der Detailseite
st("POST", "/ansicht", {"bildschirm": "mediathek"})
attrappe("/zuruecksetzen")
attrappe(f"/bewegen?datei={D}&sekunden=5&danach=weiter")
st("POST", "/ansicht", {"titel_id": T})
k = warte(lambda: (lambda v: v if any(x["status"] == 200 for x in v) else None)(verlauf_datei("kapitel")), 20)
v = verlauf_datei("kapitel")
if not v:
    print("      (Kapitel schon geladen: die Detailseite fragte nicht erneut)", flush=True)
else:
    pruefe("Kapitel: 503, danach 200", any(x["status"] == 503 for x in v) and k is not None,
           json.dumps([(x["pfad"][-20:], x["status"]) for x in v])[:300])
    pruefe("Kapitel als Weg gezaehlt", bewegung().get("wege", {}).get("kapitel", 0) >= 1, json.dumps(bewegung().get("wege")))
attrappe("/bewegen/ende")
warte(lambda: not bewegung().get("wartet"), 15)

# 5. Endgueltig weg: 404 nach der Bewegung
weg0 = bewegung().get("weg", 0)
st("POST", "/wiedergabe", {"titel_id": T, "position": 30})
pruefe("spielt wieder ab 30 s", spielt_ab(30) is not None, json.dumps(zustand())[:200])
attrappe("/zuruecksetzen")
attrappe(f"/bewegen?datei={D}&sekunden=6&danach=weg")
st("POST", "/befehle", {"befehl": "springen", "position": 200})
b5 = warte(lambda: (lambda b: b if b.get("wartet") else None)(bewegung()), 6, 0.5)
pruefe("weg: wartet zuerst", b5 is not None, json.dumps(bewegung())[:300])
zu = warte(lambda: (lambda z: z if z.get("status") == "leer" else None)(zustand()), 25)
pruefe("weg: Wiedergabe geschlossen", zu is not None, json.dumps(zustand())[:200])
b6 = bewegung()
pruefe("weg: Ausgang weg gezaehlt", b6.get("letzter_ausgang") == "weg" and b6.get("weg", 0) == weg0 + 1, json.dumps(b6)[:300])
s, an = st("GET", "/ansicht")
m = element(an, "datei_weg")
pruefe("weg: Meldung in der Mediathek", an.get("bildschirm") != "wiedergabe" and m is not None and "nicht mehr da" in m.get("text", ""),
       f"{an.get('bildschirm')} {json.dumps([e['id'] for e in an.get('elemente', [])][:8])}")
v = verlauf_datei("stream")
n404 = len([x for x in v if x["status"] == 404])
pruefe("weg: 404 nicht wiederholt (hoechstens 3 Abrufe)", 1 <= n404 <= 3, str(n404))
print(f"      Meldung: {json.dumps(m, ensure_ascii=False)}, 404: {n404}", flush=True)
attrappe("/bewegen/ende")

# 6. Aufgeben nach der Frist
if not args.ohne_aufgeben:
    time.sleep(2)
    auf0 = bewegung().get("aufgegeben", 0)
    st("POST", "/wiedergabe", {"titel_id": T, "position": 30})
    pruefe("spielt wieder ab 30 s (vor dem Aufgeben)", spielt_ab(30) is not None, json.dumps(zustand())[:200])
    attrappe("/zuruecksetzen")
    attrappe(f"/bewegen?datei={D}&sekunden={int(args.frist) + 120}&danach=weiter")
    st("POST", "/befehle", {"befehl": "springen", "position": 100})
    zf = warte(lambda: (lambda z: z if z.get("status") == "fehler" else None)(zustand()), args.frist + 30, 2)
    pruefe(f"Fehler nach der Frist ({args.frist:.0f} s)", zf is not None, json.dumps(zustand())[:200])
    pruefe("Meldung nennt datei_in_bewegung", "datei_in_bewegung" in ((zf or {}).get("meldung") or ""), json.dumps(zf)[:300])
    s, an = st("GET", "/ansicht")
    pruefe("bleibt in der Wiedergabe mit Erneut versuchen", element(an, "erneut_versuchen") is not None,
           json.dumps([e["id"] for e in an.get("elemente", [])])[:300])
    f = element(an, "fehler") or {}
    pruefe("Satz \"wird am Server noch verschoben\"", "verschoben" in (f.get("details") or ""), json.dumps(f, ensure_ascii=False)[:300])
    pruefe("Ausgang aufgegeben gezaehlt", bewegung().get("aufgegeben", 0) == auf0 + 1, json.dumps(bewegung())[:300])
    n503 = len([x for x in verlauf_datei("stream") if x["status"] == 503])
    pruefe("keine Schleife beim Warten (hoechstens 1 Abruf je Sekunde)", 1 <= n503 <= args.frist + 5, str(n503))
    attrappe("/bewegen/ende")
    st("POST", "/ansicht", {"aktivieren": "erneut_versuchen"})
    z6 = spielt_ab(95, 30)
    pruefe("Erneut versuchen: spielt an der Stelle", z6 is not None and (z6.get("position") or 0) < 160, json.dumps(zustand())[:200])

st("POST", "/befehle", {"befehl": "stopp"})
attrappe("/bewegen/ende")
# Der Demo-Server hat fuer den Titel keinen Wiedergabestand; die UI-Tests erwarten die Reihe Weiterschauen wie im Katalog
time.sleep(2)
anfrage(f"{args.server}/api/v1/fortschritt/{T}", "DELETE", token=args.server_token)
print("Befunde:", len(fehler))
sys.exit(1 if fehler else 0)
