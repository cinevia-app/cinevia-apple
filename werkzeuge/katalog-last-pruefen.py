#!/usr/bin/env python3
"""Katalog mit 10.000 Titeln in der App messen (Auftrag Engine 25, Punkt 3): Start bis zur ersten Kachel (kalt und aus
dem Zwischenspeicher), Rollen (verpasste Takte, Ruckler, Poster: angefordert, geholt, Warteschlange, Nachlauf nach dem
Halt), Suche, Speicher. Prueffelder mit Grenzen, Ergebnis als JSON.

Vorher:
    DEMO_SYNTHETISCH=10000 DEMO_PORT=8780 werkzeuge/demo-server.sh --hintergrund     # 9000 Filme, 50 Serien zu 20 Folgen
    werkzeuge/katalog-last-pruefen.py [--mac <Cinevia.app>] [--sim <udid>] [--json build/katalog-last-mac.json]

Der synthetische Katalog hat keine Poster. Das Werkzeug startet deshalb einen Vorschalt-Server (--poster-port, Standard
8781), der jedem Titel und jeder Serie ein Poster gibt (`poster` in `/titel` und `/serien`) und es als PNG liefert,
je Bild nach --bildverzoegerung ms (Standard 40, wie ein Pi unter Last); alles andere reicht er durch. Er zaehlt
Bildanfragen und wie viele gleichzeitig liefen.

Rollen: auf dem Mac und im iOS-Simulator ueber die Steuerung (`ansicht_navigieren rollen`, gleichmaessig
--rollen Punkte/s fuer --rollen-sekunden); auf tvOS rollt der Fokus, dort misst `FluessigkeitTests` mit der
Fernbedienung (`--tvos-ui`, braucht build-for-testing in build/dd-tv).
"""
import argparse
import http.client
import json
import os
import shutil
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HIER = os.path.dirname(os.path.abspath(__file__))
WURZEL = os.path.abspath(os.path.join(HIER, ".."))
APP = "software.juergenkoller.cinevia"

a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--mac", default=os.path.join(WURZEL, "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS- oder tvOS-Simulator (UDID) statt der Mac-App")
a.add_argument("--ziel", default="http://127.0.0.1:8780", help="synthetischer Server (DEMO_SYNTHETISCH=10000)")
a.add_argument("--poster-port", type=int, default=8781)
a.add_argument("--bildverzoegerung", type=int, default=40, help="ms je Posteranfrage")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--rollen", type=float, default=3000, help="Punkte je Sekunde")
a.add_argument("--rollen-sekunden", type=float, default=20)
a.add_argument("--tvos-ui", action="store_true", help="tvOS: Rollen mit FluessigkeitTests (xcodebuild test-without-building)")
a.add_argument("--json", help="Ergebnis als JSON hierhin")
a.add_argument("--nur-starten", action="store_true", help="nur kalt und warm starten (ohne Rollen, Suche)")
a.add_argument("--offen-lassen", type=float, default=0, metavar="S",
               help="danach App und Vorschalt-Server so viele Sekunden laufen lassen (Lauf W synthetisch, docs/geraetetest.md)")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v1"
POSTER = f"http://127.0.0.1:{args.poster_port}"
fehler, ergebnis = [], {"plattform": "tvOS" if args.sim and "TV" in (args.sim or "").upper() else None}


# --- Vorschalt-Server mit Postern -------------------------------------------------------------------------------------

def png(breite, hoehe, farbe):
    """PNG mit einem Verlauf (laesst sich nicht ganz wegkomprimieren, wie ein Poster)"""
    zeilen = b"".join(b"\x00" + b"".join(bytes([(farbe[0] + y) % 256, (farbe[1] + x) % 256, farbe[2]]) for x in range(breite))
                      for y in range(hoehe))
    def stueck(art, d):
        return struct.pack(">I", len(d)) + art + d + struct.pack(">I", zlib.crc32(art + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + stueck(b"IHDR", struct.pack(">IIBBBBB", breite, hoehe, 8, 2, 0, 0, 0))
            + stueck(b"IDAT", zlib.compress(zeilen, 6)) + stueck(b"IEND", b""))


BILDER = [png(200, 300, ((i * 53) % 256, (i * 97) % 256, (i * 31) % 256)) for i in range(8)]
STAND = {"bilder": 0, "gleichzeitig": 0, "hoechstens_gleichzeitig": 0, "titel_seiten": 0, "serien_seiten": 0, "suche": 0,
         "seiten_ms": 0.0}
SPERRE = threading.Lock()
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "host"}


class Vorschalt(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *x):
        pass

    def senden(self, status, daten, typ, kopf=None):
        self.send_response(status)
        self.send_header("Content-Type", typ)
        for k, v in (kopf or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(daten)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def weiter(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        koerper = self.rfile.read(laenge) if laenge else None
        u = urllib.parse.urlsplit(args.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        c.request(self.command, self.path, body=koerper, headers={k: v for k, v in self.headers.items() if k.lower() not in HOP})
        r = c.getresponse()
        daten = r.read()
        c.close()
        return r.status, daten, {k: v for k, v in r.getheaders() if k.lower() not in HOP | {"content-length"}}

    def bearbeite(self):
        pfad = urllib.parse.urlsplit(self.path).path
        if pfad.endswith("/bilder/poster"):
            with SPERRE:
                STAND["bilder"] += 1
                STAND["gleichzeitig"] += 1
                STAND["hoechstens_gleichzeitig"] = max(STAND["hoechstens_gleichzeitig"], STAND["gleichzeitig"])
            time.sleep(args.bildverzoegerung / 1000)
            with SPERRE:
                STAND["gleichzeitig"] -= 1
            return self.senden(200, BILDER[hash(pfad) % len(BILDER)], "image/png",
                               {"Cache-Control": "max-age=86400", "ETag": '"%x"' % (hash(pfad) & 0xFFFFFF)})
        t0 = time.time()
        status, daten, kopf = self.weiter()
        if status == 200 and pfad in ("/api/v1/titel", "/api/v1/serien") and self.command == "GET":
            try:
                o = json.loads(daten)
                for e in o.get("eintraege", []):
                    if "id" in e and not e.get("poster"):
                        e["poster"] = ("/api/v1/serien/%s/bilder/poster" if pfad.endswith("serien") else "/api/v1/titel/%s/bilder/poster") % e["id"]
                daten = json.dumps(o).encode()
                with SPERRE:
                    STAND["serien_seiten" if pfad.endswith("serien") else "titel_seiten"] += 1
                    STAND["seiten_ms"] += (time.time() - t0) * 1000
                    if "suche=" in self.path:
                        STAND["suche"] += 1
            except ValueError:
                pass
        self.senden(status, daten, kopf.pop("Content-Type", "application/json"), kopf)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = lambda self: self.bearbeite()


# --- Steuerung der App ------------------------------------------------------------------------------------------------

def anfrage(url, m="GET", k=None, token=None, frist=70):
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
    except (urllib.error.URLError, ConnectionError, TimeoutError, OSError):
        return 0, {}


def st(m, p, k=None):
    return anfrage(B + p, m, k, args.token)


def diagnose():
    return st("GET", "/diagnose")[1]


def pruefe(text, ok, wert=""):
    print(("ok    " if ok else "FEHL  ") + text + (f": {wert}" if wert != "" else ""), flush=True)
    if not ok:
        fehler.append(text)


def caches_loeschen():
    if args.sim:
        c = subprocess.run(["xcrun", "simctl", "get_app_container", args.sim, APP, "data"], capture_output=True, text=True).stdout.strip()
        basis = os.path.join(c, "Library", "Caches") if c else None
    else:
        basis = os.path.expanduser(f"~/Library/Containers/{APP}/Data/Library/Caches")
    for n in ("Katalog", "Poster", "Hintergrund"):
        if basis:
            shutil.rmtree(os.path.join(basis, n), ignore_errors=True)
    if basis:
        shutil.rmtree(os.path.join(basis, APP), ignore_errors=True)   # URLCache


def app_starten():
    start = ["-server", POSTER, "-server-token", "demo", "-steuerung-port", args.port, "-steuerung-token", args.token,
             "-einrichtung-hinweise", "aus", "-profilwahl", "aus"]
    if args.sim:
        subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
        time.sleep(1)
        subprocess.run(["xcrun", "simctl", "launch", args.sim, APP] + start, capture_output=True)
    else:
        subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
        time.sleep(1.5)
        # Ausgabe der App in eine Datei (ein Abbruch ohne Absturzbericht ist sonst unsichtbar)
        log = os.path.join(WURZEL, "build", "katalog-last-mac-app.log")
        with open(log, "a") as f:
            f.write("\n=== Start %s ===\n" % time.strftime("%H:%M:%S"))
        subprocess.run(["open", "-n", "--stdout", log, "--stderr", log, "-a", os.path.abspath(args.mac), "--args"] + start, check=True)


def warte_mediathek(frist=180):
    """bis die erste Kachel da ist und der Katalog vom Server geladen; Rueckgabe mediathek_last"""
    ende = time.time() + frist
    m = {}
    while time.time() < ende:
        d = diagnose()
        m = d.get("mediathek_last") or {}
        if m.get("erste_kachel_ms") is not None and m.get("katalog_server"):
            return m, d
        time.sleep(0.5)
    return m, diagnose()


def speicher_mb(d):
    return ((d.get("speicher") or {}).get("bereiche") or {}).get("footprint_mb")


def verlauf_fussabdruck(sekunden=10):
    """Fussabdruck je Sekunde nach dem Start (Spitze beim Laden des Katalogs oder bleibender Speicher?)"""
    v = []
    for _ in range(sekunden):
        time.sleep(1)
        v.append(speicher_mb(diagnose()))
    return v


def starten(name):
    STAND.update(bilder=0, hoechstens_gleichzeitig=0, titel_seiten=0, serien_seiten=0, suche=0, seiten_ms=0.0)
    app_starten()
    m, d = warte_mediathek()
    ks = m.get("katalog_server") or {}
    time.sleep(3)
    d2 = diagnose()
    r = {"erste_kachel_ms": m.get("erste_kachel_ms"), "erste_kachel_aus": m.get("erste_kachel_aus"),
         "katalog_laden_ms": ks.get("laden_ms"), "katalog_seiten": ks.get("seiten"), "katalog_titel": ks.get("titel"),
         "gruppieren_ms": ks.get("gruppieren_ms"), "platte_schreiben_ms": ks.get("platte_ms"),
         "platte_lesen": m.get("katalog_platte"), "eintraege": m.get("eintraege"),
         "speicher_mb": speicher_mb(d2), "poster": (d2.get("mediathek_last") or {}).get("poster"),
         # Engine 33: Bereiche beim Start (malloc, iosurface, …) und Verlauf des Fussabdrucks bis 10 s danach
         "bereiche": ((d2.get("speicher") or {}).get("bereiche") or {}),
         "fussabdruck_verlauf": verlauf_fussabdruck(),
         "bildanfragen": STAND["bilder"], "titelseiten": STAND["titel_seiten"], "serienseiten": STAND["serien_seiten"],
         "server_seiten_ms": round(STAND["seiten_ms"])}
    print(f"\n--- Start {name} ---\n" + json.dumps(r, ensure_ascii=False), flush=True)
    return r


# --- Ablauf -----------------------------------------------------------------------------------------------------------

server = ThreadingHTTPServer(("127.0.0.1", args.poster_port), Vorschalt)
threading.Thread(target=server.serve_forever, daemon=True).start()
s, z = anfrage(args.ziel + "/api/v1/titel?limit=1", token="demo")
pruefe("synthetischer Server mit 10.000 Titeln", s == 200 and (z.get("gesamt") or 0) >= 9000, z.get("gesamt"))
if s != 200:
    sys.exit(2)
geraete = json.loads(subprocess.run(["xcrun", "simctl", "list", "devices", "-j"], capture_output=True, text=True).stdout or "{}")
geraete = [(rt, g) for rt, gs in (geraete.get("devices") or {}).items() for g in gs]
if args.sim:
    rt = next((rt for rt, g in geraete if g.get("udid") == args.sim), "")
    ergebnis["plattform"] = "tvOS" if "tvOS" in rt else "iOS"
else:
    ergebnis["plattform"] = "macOS"
# Die Steuerung aller Plattformen lauscht auf demselben Port des Mac: eine App in einem anderen Simulator oder am Mac
# wuerde statt der gemessenen antworten (so geschehen: tvOS-Lauf mass die noch laufende iOS-App). Also alle beenden.
for _, g in geraete:
    if g.get("state") == "Booted":
        subprocess.run(["xcrun", "simctl", "terminate", g["udid"], APP], capture_output=True)
subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
time.sleep(1.5)
pruefe("Steuerungsport frei vor dem Start (keine andere Instanz der App antwortet)", st("GET", "/diagnose")[0] == 0)
if fehler:
    sys.exit(2)
print(f"Plattform {ergebnis['plattform']}, Poster je {args.bildverzoegerung} ms", flush=True)

caches_loeschen()
kalt = starten("kalt (ohne Zwischenspeicher)")
warm = starten("warm (Katalog und Poster auf der Platte)")
ergebnis.update(kalt=kalt, warm=warm)

if not args.nur_starten:
    # Rollen
    if ergebnis["plattform"] != "tvOS":
        d0 = diagnose()
        p0 = (d0.get("mediathek_last") or {}).get("poster") or {}
        STAND.update(bilder=0, hoechstens_gleichzeitig=0)
        st("POST", "/ansicht", {"bildschirm": "mediathek", "rollen": args.rollen, "rollen_sekunden": args.rollen_sekunden})
        beginn = time.time()
        while time.time() - beginn < args.rollen_sekunden + 15:
            rs = ((diagnose().get("mediathek_last") or {}).get("rollen") or {})
            if not rs.get("laeuft"):
                break
            time.sleep(0.25)
        halt = time.time()
        # Nachlauf: bis keine Posteranfrage mehr wartet oder laeuft (sichtbare Kacheln haben ihr Bild)
        nachlauf = None
        while time.time() - halt < 60:
            p = ((diagnose().get("mediathek_last") or {}).get("poster") or {})
            if p.get("wartend", 1) == 0 and STAND["gleichzeitig"] == 0:
                nachlauf = round((time.time() - halt) * 1000)
                break
            time.sleep(0.1)
        d1 = diagnose()
        m1 = d1.get("mediathek_last") or {}
        p1 = m1.get("poster") or {}
        ob = (d1.get("oberflaeche") or {}).get("letzter") or {}
        rollen = {"punkte_je_s": args.rollen, "sekunden": rs.get("sekunden"), "punkte": rs.get("punkte"), "am_ende": rs.get("am_ende"),
                  "verpasst_je_s": ob.get("verpasst_je_sekunde"), "laengster_ruckler_ms": ob.get("laengster_ruckler_ms"),
                  "ruckelzeit_ms_je_s": ob.get("ruckelzeit_ms_je_s"), "takt_hz": (d1.get("oberflaeche") or {}).get("takt_hz"),
                  "kacheln_erschienen": m1.get("kacheln_erschienen"),
                  "poster_angefordert": (p1.get("angefordert") or 0) - (p0.get("angefordert") or 0),
                  "poster_geholt": (p1.get("geholt") or 0) - (p0.get("geholt") or 0),
                  "poster_uebersprungen": (p1.get("uebersprungen") or 0) - (p0.get("uebersprungen") or 0),
                  "poster_verdraengt": p1.get("verdraengt"), "poster_im_speicher_mb": p1.get("im_speicher_mb"),
                  "wartend_max": p1.get("wartend_max"), "wartezeit_ms_max": p1.get("wartezeit_ms_max"),
                  "bildanfragen_server": STAND["bilder"], "gleichzeitig_max": STAND["hoechstens_gleichzeitig"],
                  "nachlauf_ms": nachlauf, "speicher_mb": speicher_mb(d1)}
        print("\n--- Rollen ---\n" + json.dumps(rollen, ensure_ascii=False), flush=True)
        ergebnis["rollen"] = rollen
    elif args.tvos_ui:
        datei = os.path.join(WURZEL, "build", "katalog-last-fluessigkeit-tv.json")
        env = dict(os.environ, TEST_RUNNER_FILMHORT_SYNTHETISCH=POSTER, TEST_RUNNER_FLUESSIGKEIT_DATEI=datei)
        if os.path.exists(datei):
            os.remove(datei)
        r = subprocess.run(["xcodebuild", "test-without-building", "-project", "Cinevia.xcodeproj", "-scheme", "Cinevia-tvOS",
                            "-derivedDataPath", "build/dd-tv", "-destination", f"platform=tvOS Simulator,id={args.sim}",
                            "-only-testing:Cinevia-tvOS-UITests/FluessigkeitTests"], cwd=WURZEL, env=env,
                           capture_output=True, text=True, timeout=900)
        with open(os.path.join(WURZEL, "build", "katalog-last-fluessigkeit-tv.log"), "w") as log:
            log.write(r.stdout + r.stderr)
        try:
            ergebnis["rollen"] = json.load(open(datei))
        except (OSError, ValueError):
            ergebnis["rollen"] = {"fehler": r.stdout[-2000:]}
        print("\n--- Rollen (FluessigkeitTests) ---\n" + json.dumps(ergebnis["rollen"], ensure_ascii=False)[:1500], flush=True)
        app_starten()
        warte_mediathek()

    # Suche: drei Begriffe, Zeit bis die Treffer stehen (App-Messung letzte_ms und von aussen)
    suchen = []
    for text in ["Stern 4711", "Schatten", "Folge 7"]:
        t0 = time.time()
        s, v = st("POST", "/ansicht", {"bildschirm": "mediathek", "suche": text})
        # Die App sucht beim Tippen am Server (250 ms Verzoegerung): warten, bis die Anfrage fuer diesen Text fertig ist
        z = {}
        while time.time() - t0 < 15:
            z = diagnose().get("suche") or {}
            if z.get("letzter_text") == text and z.get("im_flug") == 0 and z.get("letzte_ms") is not None:
                break
            time.sleep(0.05)
        aussen = round((time.time() - t0) * 1000)
        suchen.append({"text": text, "status": s, "app_ms": z.get("letzte_ms"), "treffer": z.get("letzte_treffer"), "aussen_ms": aussen})
    st("POST", "/ansicht", {"bildschirm": "mediathek", "suche": ""})
    print("\n--- Suche ---\n" + json.dumps(suchen, ensure_ascii=False), flush=True)
    ergebnis["suche"] = suchen

    # Suche und Filter (Engine 33, Punkt 3) ueber PATCH /mediathek/filter (wartet, bis die Liste steht): Dauer, Eintraege
    # danach und Katalogseiten, die die App dafuer am Server holte (zurueck zum ganzen Katalog: 20 Seiten waeren der
    # ganze Katalog neu, rund 10 s an der Anfragegrenze)
    time.sleep(12)   # der Katalog aus dem Leeren oben ist durch
    filter_schritte = []
    for name, k in [("Suche Schatten", {"suche": "Schatten"}), ("Suche leeren", {"suche": ""}),
                    ("nur Filme", {"art": "filme"}), ("nur Serien", {"art": "serien"}), ("alle", {"art": "alle"}),
                    ("Sortierung Jahr", {"sortierung": "jahr"}), ("Sortierung zurueck", {"sortierung": ""}),
                    ("Suche Stern, dann leeren", None)]:
        if k is None:
            st("PATCH", "/mediathek/filter", {"suche": "Stern"})
            k = {"suche": ""}
        seiten0 = STAND["titel_seiten"] + STAND["serien_seiten"]
        t0 = time.time()
        s, v = st("PATCH", "/mediathek/filter", k)
        ms = round((time.time() - t0) * 1000)
        m = (diagnose().get("mediathek_last") or {})
        filter_schritte.append({"schritt": name, "status": s, "ms": ms, "eintraege": m.get("eintraege"),
                                "katalogseiten": STAND["titel_seiten"] + STAND["serien_seiten"] - seiten0 - (1 if "suche" in k and k["suche"] else 0)})
    print("\n--- Suche und Filter ---\n" + json.dumps(filter_schritte, ensure_ascii=False), flush=True)
    ergebnis["filter"] = filter_schritte
    ergebnis["speicher_ende_mb"] = speicher_mb(diagnose())

# --- Prueffelder (Grenzen: docs/offen.md 1c) ---
print("\n--- Prueffelder ---", flush=True)
k, w = ergebnis["kalt"], ergebnis["warm"]
pruefe("kalt: Katalog vollstaendig (9000 Filme und 1000 Folgen)", (k.get("katalog_titel") or 0) >= 10000, k.get("katalog_titel"))
# Kalt: der ganze Katalog (20 Seiten zu 500) kostet am Server 200 Marken (Gewicht limit/50 je Seite), der Eimer haelt 60
# und fuellt 20 je Sekunde (Standard, auch am Pi): mindestens 7 s, mit dem Raster der 429-Wartezeiten gemessen 9,7-10,2 s.
# Grenzen deshalb getrennt: Laden des Katalogs unter 11 s (Server), Anteil der App bis zur ersten Kachel unter 3 s.
# Warm (Katalog von der Platte): Mac unter 1,5 s ab Prozessstart, Simulator 3 s (dort dominiert der Start des Prozesses;
# Platte lesen und gruppieren sind dieselben 0,2 s). docs/offen.md 1c.
sim = bool(args.sim)
kl = k.get("katalog_laden_ms")
pruefe("kalt: Katalog vom Server unter 11000 ms (Anfragegrenze: 10.000 Titel mindestens 7 s)", (kl or 1e9) < 11000, kl)
pruefe("kalt: Anteil der App bis zur ersten Kachel unter 3000 ms", kl is not None and (k.get("erste_kachel_ms") or 1e9) - kl < 3000,
       None if kl is None else round((k.get("erste_kachel_ms") or 0) - kl))
pruefe("warm: erste Kachel aus dem Zwischenspeicher", w.get("erste_kachel_aus") == "Platte", w.get("erste_kachel_aus"))
grenze_warm = 3000 if sim else 1500
pruefe("warm: erste Kachel unter %d ms ab Prozessstart" % grenze_warm, (w.get("erste_kachel_ms") or 1e9) < grenze_warm, w.get("erste_kachel_ms"))
pl = w.get("platte_lesen") or {}
pruefe("warm: Platte lesen und gruppieren unter 500 ms", (pl.get("platte_ms") or 1e9) + (pl.get("gruppieren_ms") or 0) < 500,
       round((pl.get("platte_ms") or 0) + (pl.get("gruppieren_ms") or 0), 1))
pruefe("Start: hoechstens 60 Poster angefragt (nur sichtbare Kacheln)", (k.get("bildanfragen") or 0) <= 60, k.get("bildanfragen"))
pruefe("Speicher nach dem Start unter 300 MB", (k.get("speicher_mb") or 1e9) < 300, k.get("speicher_mb"))
r = ergebnis.get("rollen") or {}
if "nachlauf_ms" in r:
    pruefe("Rollen: hoechstens 6 verpasste Takte je Sekunde", (r.get("verpasst_je_s") or 0) <= 6, r.get("verpasst_je_s"))
    pruefe("Rollen: laengster Ruckler unter 100 ms", (r.get("laengster_ruckler_ms") or 0) < 100, r.get("laengster_ruckler_ms"))
    pruefe("Rollen: Poster nach dem Halt in unter 2000 ms", r.get("nachlauf_ms") is not None and r["nachlauf_ms"] < 2000, r.get("nachlauf_ms"))
    pruefe("Rollen: hoechstens 4 Bildanfragen gleichzeitig am Server", (r.get("gleichzeitig_max") or 0) <= 4, r.get("gleichzeitig_max"))
    pruefe("Rollen: Posterspeicher in der Grenze", (r.get("poster_im_speicher_mb") or 0) <= 165, r.get("poster_im_speicher_mb"))
    pruefe("Rollen: Speicher unter 500 MB", (r.get("speicher_mb") or 1e9) < 500, r.get("speicher_mb"))
if "gesamt" in r:
    # tvOS (FluessigkeitTests): Fokus rollt mit der Fernbedienung Zeile fuer Zeile (400 Druecke, 4 je Sekunde gewollt).
    # Grenzen nicht wie iOS: schon der kleine Katalog (660 Kacheln, offen.md 0i) hat im Simulator 9,3 verpasste Takte/s
    # und 104 ms (Debug, Bild in Software); 10.000 Titel duerfen davon hoechstens ein Drittel abweichen. Der Wert, der
    # zaehlt, kommt vom Apple TV. Hart ist die Zeit je Druck: ueber 1 s steht die Fokus-Engine (vorher 5,5 s je Druck).
    g = r["gesamt"] or {}
    laengster = g.get("laengster_ms") or g.get("laengster_ruckler_ms")
    pruefe("Rollen (tvOS, Fokus): im Mittel unter 1 s je Druck", r.get("druecke") and r.get("dauer_s")
           and r["dauer_s"] / r["druecke"] < 1, f"{r.get('dauer_s')} s / {r.get('druecke')}")
    pruefe("Rollen (tvOS, Fokus): mindestens 300 Druecke bewegt (gut 1800 Kacheln)", (r.get("druecke") or 0) >= 300, r.get("druecke"))
    pruefe("Rollen (tvOS, Fokus): hoechstens 12 verpasste Takte je Sekunde (0i: 9,3)", (g.get("verpasst_je_sekunde") or 99) <= 12,
           g.get("verpasst_je_sekunde"))
    pruefe("Rollen (tvOS, Fokus): laengster Ruckler unter 200 ms", (laengster or 1e9) < 200, laengster)
elif ergebnis["plattform"] == "tvOS" and not args.nur_starten:
    pruefe("Rollen (tvOS): FluessigkeitTests gelaufen (--tvos-ui)", False, (r or {}).get("fehler", "ohne --tvos-ui")[:300] if r else "ohne --tvos-ui")
for f in ergebnis.get("filter") or []:
    # Zurueck zum ganzen Katalog (Suche leeren, Sortierung zurueck): sofort aus dem Speicher, nicht 20 Seiten neu
    pruefe(f"Filter '{f['schritt']}': unter 1000 ms, hoechstens 1 Katalogseite", f["status"] == 200 and f["ms"] < 1000
           and (f.get("katalogseiten") or 0) <= 1, f"{f['ms']} ms, {f.get('katalogseiten')} Seiten, {f.get('eintraege')} Eintraege")
for s in ergebnis.get("suche") or []:
    pruefe(f"Suche '{s['text']}': unter 1000 ms (App)", s.get("app_ms") is not None and s["app_ms"] < 1000, s.get("app_ms"))
ergebnis["fehler"] = fehler
if args.json:
    with open(args.json, "w") as f:
        json.dump(ergebnis, f, ensure_ascii=False, indent=1)
print(f"\n{len(fehler)} Fehler", flush=True)
if args.offen_lassen > 0:
    # Lauf W synthetisch: die App steht in der Mediathek mit 10.000 Titeln und Postern; geraetetest-steuerung.py
    # --adresse http://127.0.0.1:<port> --token <token> --laeufe W faehrt jetzt gegen sie
    print(f"App und Vorschalt-Server bleiben {args.offen_lassen:.0f} s offen (Steuerung {B}, Token {args.token})", flush=True)
    time.sleep(args.offen_lassen)
server.shutdown()
sys.exit(1 if fehler else 0)
