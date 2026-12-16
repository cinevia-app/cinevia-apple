#!/usr/bin/env python3
"""Erstes Oeffnen von Einstellungen > Auftraege messen (Haenger aus App-Sitzung 34, offen.md 1l (4)).

Startet die App im Simulator (simctl, gebauter Debug-Stand aus einem UI-Testlauf), koppelt sie ueber -server mit der
Umwandeln-Attrappe, legt wie die Tests einen Umwandeln-Auftrag an (Steuerung POST /auftraege, wahlweise vorher die
Detailseite der DVD), oeffnet Einstellungen > Auftraege ueber die Steuerung und misst, wie lange der Hauptthread danach
nicht antwortet: die Steuerung bedient jede Anfrage auf dem Hauptthread, also misst jede Antwortzeit von GET /zustand,
wie lange er belegt war. Dazu die Messung der App (`diagnose_lesen.auftraege_oeffnen`: ms von der ersten Auswertung
der Ansicht bis zum Erscheinen, Auswertungen von body). Ausgabe JSON (oeffnen_ms, laengste_pause_ms, pausen ueber
250 ms, erscheinen); Rueckgabe 1, wenn oeffnen_ms, eine Pause oder das Erscheinen ueber --grenze liegt.

    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/umwandeln-attrappe.py --schritt 3 &
    werkzeuge/auftraege-oeffnen-messen.py --geraet <udid> [--detailseite] [--wiederholen 3] [--grenze 1000]
"""
import argparse
import json
import subprocess
import sys
import time
import urllib.error
import urllib.request

P = argparse.ArgumentParser()
P.add_argument("--geraet", required=True, help="UDID des Simulators (App muss installiert sein)")
P.add_argument("--server", default="http://127.0.0.1:8795", help="Umwandeln-Attrappe")
P.add_argument("--port", type=int, default=47897)
P.add_argument("--token", default="m")
P.add_argument("--detailseite", action="store_true", help="vorher die Detailseite von tit-2005 oeffnen (Weg des iOS-Audits)")
P.add_argument("--weg", choices=["bildschirm", "knopf"], default="bildschirm",
               help="bildschirm: Einstellungen und Auftraege in einem Schritt (ansicht bildschirm=auftraege); knopf: erst "
                    "Einstellungen, 2 s spaeter der Knopf Auftraege (ansicht aktivieren=auftraege, wie von Hand)")
P.add_argument("--ziel", default="auftraege", help="Seite der Einstellungen (bildschirm bzw. Knopf): auftraege, server_stand, …")
P.add_argument("--ohne-auftrag", action="store_true", help="keinen Auftrag anlegen")
P.add_argument("--wiederholen", type=int, default=1, help="so oft App neu starten und messen")
P.add_argument("--beobachten", type=float, default=6, help="Sekunden nach dem Oeffnen, in denen gemessen wird")
P.add_argument("--grenze", type=float, default=0, help="Rueckgabe 1, wenn eine Pause laenger ist (ms)")
P.add_argument("--sample", type=float, default=0, help="so viele Sekunden nach dem Oeffnen die App sampeln (Datei je Lauf)")
P.add_argument("--ordner", default="build", help="Ordner fuer die Samples")
P.add_argument("--ausgabe", help="Ausgabe der App (stdout/stderr) in diese Datei, je Lauf mit -<n>")
P.add_argument("--argumente", default="", help="weitere Startargumente der App, durch Leerzeichen getrennt")
A = P.parse_args()
BUNDLE = "software.juergenkoller.cinevia"


def anfrage(methode, pfad, koerper=None, frist=30):
    r = urllib.request.Request("http://127.0.0.1:%d/api/v1%s" % (A.port, pfad), method=methode,
                               data=json.dumps(koerper).encode() if koerper is not None else None)
    r.add_header("Authorization", "Bearer " + A.token)
    if koerper is not None:
        r.add_header("Content-Type", "application/json")
    t = time.monotonic()
    try:
        with urllib.request.urlopen(r, timeout=frist) as a:
            d = a.read()
            return a.status, json.loads(d or b"{}"), (time.monotonic() - t) * 1000
    except urllib.error.HTTPError as f:
        d = f.read()
        try:
            j = json.loads(d)
        except ValueError:
            j = {"roh": d[:200].decode("utf-8", "replace")}
        return f.code, j, (time.monotonic() - t) * 1000


def post_attrappe(pfad):
    r = urllib.request.Request(A.server + pfad, method="POST", data=b"")
    urllib.request.urlopen(r, timeout=10).read()


def warte_steuerung():
    for _ in range(60):
        try:
            s, j, _ = anfrage("GET", "/server", frist=3)
            if s == 200 and (j.get("gekoppelt") is True or any(x.get("gekoppelt") for x in j.get("server", []))):
                return True
        except (OSError, urllib.error.URLError):
            pass
        time.sleep(0.5)
    return False


def port_frei():
    import socket
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", A.port)) != 0


def ein_lauf(n):
    # Der Port ist fuer alle Simulatoren derselbe (Loopback des Mac): laeuft die App noch in einem anderen Simulator,
    # antwortet sonst deren Steuerung
    if not port_frei():
        return {"lauf": n, "fehler": "Port %d belegt (App in einem anderen Simulator?)" % A.port}
    post_attrappe("/attrappe/zuruecksetzen?halten=1")
    args = ["-server", A.server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
            "-steuerung-port", str(A.port), "-steuerung-token", A.token] + A.argumente.split()
    aus = ["--stdout=%s-%d.txt" % (A.ausgabe, n), "--stderr=%s-%d.txt" % (A.ausgabe, n)] if A.ausgabe else []
    subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process"] + aus + [A.geraet, BUNDLE] + args,
                   check=True, capture_output=True)
    if not warte_steuerung():
        return {"lauf": n, "fehler": "Steuerung nicht erreichbar oder nicht gekoppelt"}
    time.sleep(1.5)
    if A.detailseite:
        anfrage("POST", "/ansicht", {"titel_id": "tit-2005"})
        time.sleep(2)
    auftrag = None
    if not A.ohne_auftrag:
        s, j, _ = anfrage("POST", "/auftraege", {"titel_id": "tit-2005"})
        auftrag = j.get("auftrag_id") if s in (200, 201) else "fehler %d %s" % (s, j)
    time.sleep(1)
    probe = None
    if A.sample > 0:
        pid = subprocess.run(["pgrep", "-f", "Devices/%s/.*/Cinevia.app/Cinevia( |$)" % A.geraet], capture_output=True,
                             text=True).stdout.split()
        if pid:
            datei = "%s/auftraege-sample-%d.txt" % (A.ordner, n)
            probe = subprocess.Popen(["sh", "-c", "sleep 0.3; sample %s %g 1 -file %s > %s.log 2>&1" % (pid[0], A.sample, datei, datei)])
    if A.weg == "knopf":
        anfrage("POST", "/ansicht", {"bildschirm": "einstellungen"})
        time.sleep(2)
        s, j, oeffnen = anfrage("POST", "/ansicht", {"aktivieren": A.ziel})
    else:
        s, j, oeffnen = anfrage("POST", "/ansicht", {"bildschirm": A.ziel})
    ergebnis = {"lauf": n, "auftrag": auftrag, "oeffnen_status": s, "oeffnen_ms": round(oeffnen)}
    if s != 200:
        ergebnis["oeffnen_fehler"] = j.get("detail") or j.get("code")
    pausen, laengste = [], 0
    ende = time.monotonic() + A.beobachten
    while time.monotonic() < ende:
        t0 = time.monotonic()
        s2, j2, ms = anfrage("GET", "/zustand", frist=120)
        if s2 == 503:
            ms = (time.monotonic() - t0) * 1000
        laengste = max(laengste, ms)
        if ms > 250:
            pausen.append({"nach_ms": round((t0 - ende + A.beobachten) * 1000), "ms": round(ms), "status": s2})
        time.sleep(0.05)
    if probe:
        probe.wait()
    s3, j3, _ = anfrage("GET", "/ansicht")
    s4, j4, _ = anfrage("GET", "/diagnose")
    ergebnis.update(laengste_pause_ms=round(laengste), pausen=pausen,
                    bildschirm=j3.get("bildschirm"), elemente=len(j3.get("elemente", [])),
                    erscheinen=j4.get("auftraege_oeffnen") if s4 == 200 else None)
    return ergebnis


laeufe = []
for i in range(A.wiederholen):
    laeufe.append(ein_lauf(i + 1))
    subprocess.run(["xcrun", "simctl", "terminate", A.geraet, BUNDLE], capture_output=True)
    time.sleep(1)
print(json.dumps(laeufe, ensure_ascii=False, indent=1))
def dauer(l):
    e = [x.get("ms", 0) for x in (l.get("erscheinen") or [])]
    return max([l.get("laengste_pause_ms", 0), l.get("oeffnen_ms", 0)] + e[-1:])


schlecht = [l for l in laeufe if "fehler" in l or dauer(l) > A.grenze > 0]
sys.exit(1 if schlecht else 0)
