#!/usr/bin/env python3
"""Anfragen der App an den Server zaehlen (Auftrag Engine 10, Schritt 4; abgleich.md 16).

Steuert die laufende App ueber die Steuerung durch die Mediathek: drei Titel und zwei Serien oeffnen und jeweils
zurueck, und vergleicht die Anfragen je Muster (diagnose_lesen: anfragegrenze.anfragen) mit Obergrenzen. Vorher lud
jeder Rueckweg Merkliste und Weiterschauen neu (bis zu 60 GET /titel auf einmal), dahinter kamen 429 bei Merkliste und
Folgen.

    DEMO_GRENZE=2 DEMO_PORT=8793 werkzeuge/demo-server.sh --hintergrund
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8793 -server-token demo -steuerung-port 47896 -steuerung-token t
    werkzeuge/anfragen-pruefen.py [--port 47896] [--token t] [-v]

Kaltstart (Auftrag Engine 11, Punkt 3): mit --kaltstart <Simulator> beendet das Skript die App, startet sie gegen
--server neu und wertet die ersten Sekunden aus: Anfragen in der ersten Sekunde, doppelte Abfragen, 429 und
aufgegebene, die Reihenfolge (diagnose_lesen: startfolge) und ob Weiterschauen, Genres und Merkliste in der Mediathek
stehen, wenn der Server dafuer etwas hat (keine Luecken nach 429). Gemessen am 10.11.2026 gegen den Demo-Server mit
2 Anfragen/s: vorher 15 Abfragen in den ersten 150 ms (Katalog, Genres, Fortschritt und /ich doppelt), 15 mal 429,
eine aufgegeben.

    werkzeuge/anfragen-pruefen.py --kaltstart <sim> [--server http://127.0.0.1:8793]

Zwei Runden: die erste fuellt die Zwischenspeicher (und holt nach, was beim Start an der Grenze scheiterte), bewertet
wird die zweite. Gemessen am 10.11.2026 (iOS-Simulator): vorher 46 Anfragen je Runde (Merkliste 5, Fortschritt 10,
Fortschritt je Titel 9; gegen die Merkliste-Attrappe ohne Merkliste), danach gegen den Demo-Server mit 2 Anfragen/s in
der zweiten Runde 7 (Merkliste 1, Fortschritt 1, Fortschritt je Titel 3), 0 aufgegeben.
Ende 0 = alle Grenzen eingehalten, 1 = Grenze ueberschritten.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("-v", action="store_true", help="Verlauf der letzten 40 Anfragen zeigen")
a.add_argument("--kaltstart", metavar="SIM", help="App im Simulator neu starten und den Start bewerten")
a.add_argument("--server", default="http://127.0.0.1:8793", help="Server fuer --kaltstart (Token demo)")
a.add_argument("--warten", type=float, default=25, help="Sekunden nach dem Start bis zur Auswertung")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"


def st(m, p, k=None):
    r = urllib.request.Request(B + p, method=m, data=json.dumps(k).encode() if k is not None else None,
                               headers={"Authorization": f"Bearer {args.token}", "Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=60) as x:
        return json.loads(x.read() or b"{}")


def kaltstart():
    import subprocess
    sim, bundle = args.kaltstart, "software.juergenkoller.cinevia"
    subprocess.run(["xcrun", "simctl", "terminate", sim, bundle], stderr=subprocess.DEVNULL)
    time.sleep(6)  # die Grenze des Servers erholt sich (Spitze wieder voll)
    subprocess.run(["xcrun", "simctl", "launch", sim, bundle, "-server", args.server, "-server-token", "demo",
                    "-steuerung-port", args.port, "-steuerung-token", args.token, "-einrichtung-hinweise", "aus"],
                   check=True, stdout=subprocess.DEVNULL)
    t0 = time.time()
    while time.time() - t0 < 20:
        try:
            st("GET", "/server")
            break
        except Exception:
            time.sleep(0.2)
    time.sleep(max(0, args.warten - (time.time() - t0)))
    d = st("GET", "/diagnose")
    g = d.get("anfragegrenze") or {}
    verlauf = g.get("verlauf", [])

    def sek(z):
        h, m, s_ = z.split()[0].split(":")
        return int(h) * 3600 + int(m) * 60 + float(s_)
    beginn = sek(verlauf[0]) if verlauf else 0
    erste = [z.split(" ", 1)[1] for z in verlauf if sek(z) - beginn < 1.0]
    doppelt = sorted({m for m in erste if erste.count(m) > 1 and "{id}" not in m})
    print("Kaltstart gegen", args.server)
    print("\n".join("  " + z for z in verlauf))
    print("Startfolge:", ", ".join(d.get("startfolge", [])))
    print(f"erste Sekunde: {len(erste)} Anfragen, {len(set(erste))} verschiedene; doppelt: {', '.join(doppelt) or '-'}")
    print(f"429: {g.get('abweisungen')}, aufgegeben: {g.get('aufgegeben')}")
    # Reihen der Mediathek gegen das, was der Server hat
    def server(p):
        # Derselbe Token wie die App: langsam und nach 429 warten, sonst traefe das Skript selbst die Grenze
        for _ in range(5):
            time.sleep(0.8)
            r = urllib.request.Request(args.server + "/api/v1" + p, headers={"Authorization": "Bearer demo"})
            try:
                with urllib.request.urlopen(r, timeout=30) as x:
                    return json.loads(x.read() or b"{}")
            except urllib.error.HTTPError as e:
                if e.code != 429:
                    raise
                time.sleep(float(e.headers.get("Retry-After") or 1.5))
        raise RuntimeError("429 " + p)
    time.sleep(1.5)
    ids = [e["id"] for e in st("GET", "/ansicht").get("elemente", [])]
    erwartet = {}
    try:
        erwartet["weiterschauen:"] = any(not f.get("gesehen") and f.get("position", 0) > 5 for f in server("/fortschritt").get("eintraege", []))
        erwartet["genre:"] = bool(server("/genres").get("eintraege"))
        erwartet["merkliste:"] = bool(server("/listen/merkliste").get("eintraege"))
    except Exception as e:
        print("Server nicht lesbar:", e)
    luecken = [k for k, soll in erwartet.items() if soll and not any(i.startswith(k) for i in ids)]
    print("Reihen:", ", ".join(f"{k.rstrip(':')} {'da' if any(i.startswith(k) for i in ids) else ('leer' if not soll else 'FEHLT')}"
                                for k, soll in erwartet.items()))
    fehler = []
    if luecken:
        fehler.append("Luecken: " + ", ".join(luecken))
    if g.get("aufgegeben"):
        fehler.append(f"{g.get('aufgegeben')} Anfragen aufgegeben")
    if doppelt:
        fehler.append("doppelt in der ersten Sekunde: " + ", ".join(doppelt))
    if fehler:
        print("BEFUNDE:\n  " + "\n  ".join(fehler))
        sys.exit(1)
    print("ok")
    sys.exit(0)


if args.kaltstart:
    kaltstart()

for _ in range(30):
    try:
        if any(x.get("gekoppelt") for x in st("GET", "/server").get("server", [])):
            break
    except Exception:
        pass
    time.sleep(1)
else:
    sys.exit("App nicht gekoppelt oder Steuerung nicht erreichbar")
time.sleep(4)


def zaehler():
    return st("GET", "/diagnose").get("anfragegrenze") or {}


if "anfragen" not in zaehler():
    sys.exit("Die App zaehlt keine Anfragen (anfragegrenze.anfragen fehlt): zu alt?")
ids = [e["id"] for e in st("POST", "/ansicht", {"bildschirm": "mediathek"}).get("elemente", [])]
titel = [i for i in ids if i.startswith("titel:")][:3]
serien = [i for i in ids if i.startswith("serie:")][:2]


def runde(name):
    vorher = zaehler()
    for k in titel + serien:
        st("POST", "/ansicht", {"aktivieren": k})
        time.sleep(2)
        st("POST", "/ansicht", {"aktivieren": "zurueck"})
        time.sleep(2)
    nachher = zaehler()
    a0, a1 = vorher.get("anfragen", {}), nachher.get("anfragen", {})
    diff = {k: a1.get(k, 0) - a0.get(k, 0) for k in a1 if a1.get(k, 0) != a0.get(k, 0)}
    print(f"{name}: {sum(diff.values())} Anfragen, 429 {nachher.get('abweisungen', 0) - vorher.get('abweisungen', 0)}, "
          f"aufgegeben {nachher.get('aufgegeben', 0) - vorher.get('aufgegeben', 0)}")
    for k, v in sorted(diff.items(), key=lambda x: -x[1]):
        print("%4d %s" % (v, k))
    return diff, nachher.get("aufgegeben", 0) - vorher.get("aufgegeben", 0), nachher


print("Runde:", ", ".join(titel + serien))
# Erste Runde: Zwischenspeicher fuellen (Titel, Folgen); was beim Start an der Grenze scheiterte, wird hier nachgeholt.
# Bewertet wird die zweite Runde (eingeschwungen).
runde("Runde 1 (aufwaermen)")
diff, aufgegeben, nachher = runde("Runde 2")
if args.v:
    print("\n".join(nachher.get("verlauf", [])))

nt, ns = len(titel), len(serien)
grenzen = {
    "GET /listen/merkliste": 1,          # hoechstens einmal (aelter als 30 s), nicht je Rueckweg
    "GET /fortschritt": 1,               # Weiterschauen ebenso
    "GET /fortschritt/{id}": nt,         # je Titelseite einmal
    "GET /serien/{id}/folgen": ns,       # je Serie hoechstens einmal
    "GET /dateien/{id}/kapitel": 2 * nt, # je Fassung einmal
}
fehler = [f"{k}: {diff.get(k, 0)} > {g}" for k, g in grenzen.items() if diff.get(k, 0) > g]
if aufgegeben:
    fehler.append(f"{aufgegeben} Anfragen nach 429 aufgegeben")
print("429 seit dem Start:", nachher.get("abweisungen"), "· aufgegeben seit dem Start:", nachher.get("aufgegeben"))
if fehler:
    print("ZU VIELE ANFRAGEN:\n  " + "\n  ".join(fehler))
    sys.exit(1)
print("ok")
