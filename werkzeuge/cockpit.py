#!/usr/bin/env python3
"""Cockpit: Bild der App sehen und sie steuern, als Web-Seite im Browser des Macs (docs/analyse-web-debug-apple-tv.md, Variante c).

    # Mac-App oder Simulator im Testbetrieb (App mit -steuerung-port 47890 -steuerung-token t gestartet):
    werkzeuge/cockpit.py --adresse http://127.0.0.1:47890 --token t
    # Apple TV oder iPad im LAN (Steuerung an, "Im lokalen Netz"); beim ersten Mal Kopplung per PIN vom Bildschirm:
    werkzeuge/cockpit.py --adresse https://192.168.178.127:47812 --fingerabdruck <sha256 aus Einstellungen > API & MCP>
    # Messreihe wie Abschnitt 2 der Analyse (Dauer und Groesse je Bild, Dauerabfrage, Haenger des Hauptthreads):
    werkzeuge/cockpit.py --adresse http://127.0.0.1:47890 --token t --messen [--messen-titel tit-2005]

Das Skript lauscht nur auf 127.0.0.1 und nennt beim Start eine Adresse mit einem zufaelligen Sitzungsschluessel; im
Browser oeffnen (oder --oeffnen). Es reicht /api/v1/... an die App weiter und setzt dort das Token: der Browser sieht
das Token nie. Zur App HTTPS mit festgenageltem Fingerabdruck (werkzeuge/steuerung_verbindung.py, wie
geraetetest-steuerung.py); das Token liegt in --zustand (0600), dieselbe Datei wie beim Geraetetest.

Schutz des lokalen Servers: Host muss 127.0.0.1 oder localhost sein (DNS-Rebinding), ein gesendeter Origin muss der
eigene sein, jede Anfrage braucht das Sitzungs-Cookie (HttpOnly, SameSite=Strict). Token-, Kopplungs- und
Zugangs-Routen der App werden nicht weitergereicht (sonst kaeme ein Token in den Browser).

Seite: links das Bild (Takt waehlbar; Vorgabe Menues 2/s, Wiedergabe 1/s, nach jedem Befehl sofort eins), rechts die
Elemente aus ansicht_lesen (Klick = aktivieren, Alt-Klick = Fokus), unten Zustand, HUD-Zahlen und Protokoll. Tasten:
Pfeile = Fokus bewegen, Enter = aktivieren, Esc/Rueckschritt = zurueck, Leertaste = Pause/Weiter, J/L = -10/+10 s.
Ab Build 12 der App: JPEG, Fokusrahmen im Bild, Klick ins Bild, fokus_bewegen, taste_druecken auch auf tvOS.

Systembild (--geraet <name|udid>): Knopf "Systembild" ruft `xcrun devicectl device capture screenshot` mit Zeitgrenze
(das Bild des Systems, mit Systemteilen; Geraet muss mit Xcode gekoppelt sein). Ohne --geraet gibt es den Knopf nicht.

Echte Fernbedienungstasten (--pyatv): ueber das Fremdpaket pyatv (MIT-Lizenz, https://pyatv.dev) in einer eigenen
venv unter build/cockpit-venv, nie im Repo, nie in App oder Server. Einmal einrichten und koppeln (PIN am Fernseher):
    werkzeuge/cockpit.py --pyatv-einrichten                 # legt die venv an und installiert pyatv
    werkzeuge/cockpit.py --pyatv-koppeln <ip des Apple TV>  # Protokoll Companion; Schluessel nach ~/.filmhort-cockpit-pyatv.json (0600)
Die Arbeit macht werkzeuge/cockpit_pyatv.py mit dem Python der venv (haelt die Verbindung, eine Zeile je Taste).
Danach `--pyatv <ip>`: die Seite zeigt Tasten der Fernbedienung (Pfeile, Auswahl, Menue, Home, Play/Pause). Ohne
--pyatv bleibt alles andere nutzbar. pyatv baut Apple-Protokolle nach; ein tvOS-Update kann es brechen.

Nur Python-Standardbibliothek (pyatv laeuft als eigener Prozess in seiner venv).
"""
import argparse, hmac, http.client, json, os, re, secrets, select, socket, statistics, subprocess, sys, tempfile, threading, time, urllib.parse, webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HIER = os.path.dirname(os.path.abspath(__file__))
WURZEL = os.path.dirname(HIER)
sys.path.insert(0, HIER)
from steuerung_verbindung import Abbruch, Steuerung, token_besorgen, verbindung  # noqa: E402

SEITE = os.path.join(HIER, "cockpit")
DATEIEN = {"": ("index.html", "text/html; charset=utf-8"), "index.html": ("index.html", "text/html; charset=utf-8"),
           "cockpit.js": ("cockpit.js", "text/javascript; charset=utf-8"), "cockpit.css": ("cockpit.css", "text/css; charset=utf-8")}
CSP = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
# Nie weiterreichen: Antworten bzw. Wirkungen, die ein Token in den Browser braechten oder Zugaenge aendern
GESPERRT = re.compile(r"^/api/v1/(tokens|pairing|zugaenge|kopplung)(/|$)")
KOPF_WEITER = ("Content-Type", "X-Ansicht-Link", "X-Bildschirm", "X-Bild-Hinweis", "X-Bild-Ms", "X-Bild-Hauptthread-Ms", "Retry-After", "Server-Timing")
VENV = os.path.join(WURZEL, "build", "cockpit-venv")
PYATV_ZUSTAND = os.path.expanduser("~/.filmhort-cockpit-pyatv.json")
PYATV_TASTEN = ("up", "down", "left", "right", "select", "menu", "home", "play_pause", "top_menu", "home_hold")


class Weg:
    """Verbindungen zur App: je Thread eine (Keep-Alive), bei https bei jedem Aufbau festgenagelt."""

    def __init__(self, st):
        self.st = st
        self.lokal = threading.local()

    def anfrage(self, methode, pfad, koerper=None, kopf=None, zeit=20):
        k = {"Authorization": "Bearer " + self.st.token}
        k.update(kopf or {})
        for versuch in (0, 1):
            v = getattr(self.lokal, "v", None)
            neu = v is None
            if neu:
                v = self.lokal.v = verbindung(self.st, zeit)
            try:
                v.timeout = zeit
                if v.sock:
                    v.sock.settimeout(zeit)
                v.request(methode, pfad, body=koerper, headers=k)
                a = v.getresponse()
                daten = a.read()
                return a.status, a.headers, daten
            except (http.client.HTTPException, OSError) as f:
                v.close()
                self.lokal.v = None
                # Eine wiederverwendete Verbindung kann die App schon geschlossen haben (Leerlauf 30 s): einmal neu.
                # Schreibende Anfragen nur dann, wenn nichts ankam (alte Verbindung, Fehler beim Senden)
                if versuch == 0 and not neu and (methode == "GET" or isinstance(f, (BrokenPipeError, ConnectionResetError,
                                                                                      http.client.RemoteDisconnected))):
                    continue
                raise

    def json(self, methode, pfad, koerper=None, zeit=20):
        s, _, d = self.anfrage(methode, "/api/v1" + pfad, json.dumps(koerper).encode() if koerper is not None else None,
                               {"Content-Type": "application/json"} if koerper is not None else None, zeit)
        try:
            return s, json.loads(d) if d else None
        except ValueError:
            return s, {"roh": d[:200].decode(errors="replace")}


PYATV_HELFER = os.path.join(HIER, "cockpit_pyatv.py")


def pyatv_python():
    py = os.path.join(VENV, "bin", "python")
    if not os.path.exists(py):
        raise Abbruch("pyatv ist nicht eingerichtet: werkzeuge/cockpit.py --pyatv-einrichten")
    return py


class PyatvDienst:
    """Haelt cockpit_pyatv.py als eigenen Prozess (Python der venv) mit offener Verbindung zum Apple TV: je Taste eine
    Zeile hin, eine zurueck. Nie ohne Zeitgrenze; antwortet der Helfer nicht, wird er beendet und beim naechsten Mal
    neu gestartet."""

    def __init__(self, ip):
        self.ip = ip
        self.sperre = threading.Lock()
        self.prozess = None
        self.name = None

    def _zeile(self, zeit):
        bereit, _, _ = select.select([self.prozess.stdout], [], [], zeit)
        if not bereit:
            self.ende()
            return None
        return self.prozess.stdout.readline().strip()

    def _starte(self):
        self.prozess = subprocess.Popen([pyatv_python(), PYATV_HELFER, "dienst", self.ip], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
        z = self._zeile(20)
        if z is None:
            raise Abbruch("pyatv: keine Verbindung zu %s in 20 s" % self.ip)
        if not z.startswith("bereit"):
            self.ende()
            raise Abbruch("pyatv: %s" % (z[7:] if z.startswith("fehler ") else z or "Helfer beendet"))
        self.name = z[7:]

    def taste(self, taste):
        with self.sperre:
            if self.prozess is None or self.prozess.poll() is not None:
                self._starte()
            try:
                self.prozess.stdin.write(taste + "\n")
                self.prozess.stdin.flush()
            except OSError:
                self.ende()
                raise Abbruch("pyatv: Verbindung verloren, bitte noch einmal")
            z = self._zeile(10)
            if z is None:
                raise Abbruch("pyatv: keine Antwort in 10 s")
            if z != "ok":
                raise Abbruch("pyatv: %s" % (z[7:] if z.startswith("fehler ") else z or "Helfer beendet"))

    def ende(self):
        p, self.prozess = self.prozess, None
        if p is not None and p.poll() is None:
            p.kill()


def pyatv_einrichten():
    os.makedirs(os.path.dirname(VENV), exist_ok=True)
    if not os.path.exists(os.path.join(VENV, "bin", "python")):
        subprocess.run([sys.executable, "-m", "venv", VENV], check=True, timeout=120)
    r = subprocess.run([os.path.join(VENV, "bin", "python"), "-m", "pip", "install", "--quiet", "--upgrade", "pyatv"], timeout=600)
    if r.returncode != 0:
        raise Abbruch("pip install pyatv ist gescheitert (Netz? Python-Version?)")
    r = subprocess.run([pyatv_python(), PYATV_HELFER, "version"], capture_output=True, text=True, timeout=60)
    print("pyatv eingerichtet in %s: %s (MIT-Lizenz, https://pyatv.dev)" % (VENV, (r.stdout or r.stderr).strip()[-200:]))


def pyatv_koppeln(ip):
    """Kopplung Companion (Tasten) im Dialog des Helfers: er fragt nach der PIN vom Fernseher und legt den Schluessel
    selbst in die Zustandsdatei (0600); auf stdout erscheint er nie."""
    try:
        r = subprocess.run([pyatv_python(), PYATV_HELFER, "koppeln", ip], timeout=180)
    except subprocess.TimeoutExpired:
        raise Abbruch("Kopplung: keine Antwort in 180 s")
    if r.returncode != 0:
        raise Abbruch("Kopplung gescheitert.")
    print("Jetzt: werkzeuge/cockpit.py … --pyatv %s" % ip)


class Cockpit(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "FilmhortCockpit"
    sys_version = ""

    def log_message(self, *a):
        pass

    # --- Antworten
    def antwort(self, status, typ, daten, kopf=None):
        self.send_response(status)
        self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(daten)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", CSP)
        for n, w in (kopf or {}).items():
            self.send_header(n, w)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(daten)

    def fehler(self, status, code, detail):
        self.antwort(status, "application/problem+json", json.dumps({"status": status, "code": code, "detail": detail}).encode())

    # --- Schutz: Host, Origin, Sitzung
    def erlaubt(self):
        c = self.server.cockpit
        if (self.headers.get("Host") or "").lower() not in c["hosts"]:
            self.fehler(403, "host_abgelehnt", "Nur 127.0.0.1 oder localhost.")
            return False
        origin = self.headers.get("Origin")
        if origin is not None and origin.lower() not in c["origins"]:
            self.fehler(403, "origin_abgelehnt", "Fremder Origin.")
            return False
        u = urllib.parse.urlsplit(self.path)
        if self.command == "GET" and u.path in ("/", "/cockpit", "/cockpit/"):
            s = urllib.parse.parse_qs(u.query).get("s", [""])[0]
            if s:
                if not hmac.compare_digest(s, c["sitzung"]):
                    self.fehler(403, "sitzung_falsch", "Sitzungsschluessel passt nicht; Adresse aus der Ausgabe von cockpit.py nehmen.")
                    return False
                # Schluessel aus der Adresse nehmen: Cookie setzen und ohne ihn weiterleiten
                self.antwort(303, "text/plain", b"", {"Location": "/cockpit/",
                                                    "Set-Cookie": "cockpit=%s; Path=/; HttpOnly; SameSite=Strict" % c["sitzung"]})
                return False
        keks = dict(x.strip().split("=", 1) for x in (self.headers.get("Cookie") or "").split(";") if "=" in x)
        if not hmac.compare_digest(keks.get("cockpit", ""), c["sitzung"]):
            self.fehler(401, "sitzung_fehlt", "Die Adresse mit ?s=… aus der Ausgabe von cockpit.py oeffnen.")
            return False
        return True

    def koerper(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > 1 << 20:
            return None
        return self.rfile.read(n) if n else None

    # --- Routen
    def bedienen(self):
        try:
            if not self.erlaubt():
                return
            u = urllib.parse.urlsplit(self.path)
            if u.path.startswith("/api/v1/"):
                return self.weiterreichen(u)
            if u.path == "/favicon.ico":
                return self.antwort(204, "image/x-icon", b"")
            if u.path in ("/", "/cockpit"):
                return self.antwort(303, "text/plain", b"", {"Location": "/cockpit/"})
            if u.path.startswith("/cockpit/lokal/"):
                return self.lokal(u.path[len("/cockpit/lokal/"):])
            if self.command == "GET" and u.path.startswith("/cockpit/") and u.path[len("/cockpit/"):] in DATEIEN:
                name, typ = DATEIEN[u.path[len("/cockpit/"):]]
                return self.antwort(200, typ, open(os.path.join(SEITE, name), "rb").read())
            self.fehler(404, "nicht_gefunden", "Gibt es hier nicht.")
        except (BrokenPipeError, ConnectionResetError):
            pass

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = bedienen

    def weiterreichen(self, u):
        c = self.server.cockpit
        daten = self.koerper() if self.command != "GET" else None
        if GESPERRT.match(u.path):
            return self.fehler(403, "cockpit_gesperrt", "Tokens, Kopplung und Zugaenge reicht das Cockpit nicht weiter.")
        kopf = {}
        if daten is not None:
            kopf["Content-Type"] = self.headers.get("Content-Type") or "application/json"
        if self.headers.get("Accept"):
            kopf["Accept"] = self.headers["Accept"]
        beginn = time.monotonic()
        try:
            s, k, d = c["weg"].anfrage(self.command, u.path + ("?" + u.query if u.query else ""), daten, kopf, zeit=25)
        except Abbruch as f:
            return self.fehler(502, "fingerabdruck", str(f))
        except (http.client.HTTPException, OSError) as f:
            return self.fehler(502, "app_nicht_erreichbar", "%s: %s. Laeuft die App im Vordergrund (Bildschirmschoner, Ruhezustand)?"
                               % (type(f).__name__, f))
        weiter = {n: k[n] for n in KOPF_WEITER if k.get(n)}
        weiter["X-Cockpit-Ms"] = "%.0f" % ((time.monotonic() - beginn) * 1000)
        weiter["X-Cockpit-Bytes"] = str(len(d))
        self.antwort(s, weiter.pop("Content-Type", "application/octet-stream"), d, weiter)

    def lokal(self, was):
        c = self.server.cockpit
        if was == "info" and self.command == "GET":
            return self.antwort(200, "application/json", json.dumps({
                "modus": "mac", "adresse": c["adresse"], "systembild": bool(c["geraet"]), "pyatv": bool(c["pyatv"]),
                "pyatv_tasten": PYATV_TASTEN if c["pyatv"] else []}).encode())
        if was == "systembild" and self.command == "POST":
            self.koerper()
            if not c["geraet"]:
                return self.fehler(409, "kein_geraet", "cockpit.py ohne --geraet gestartet.")
            with tempfile.TemporaryDirectory() as ordner:
                ziel = os.path.join(ordner, "system.png")
                beginn = time.monotonic()
                try:
                    r = subprocess.run(["xcrun", "devicectl", "device", "capture", "screenshot", "--device", c["geraet"],
                                        "--destination", ziel, "--timeout", "20", "--quiet"], capture_output=True, text=True, timeout=30)
                except subprocess.TimeoutExpired:
                    return self.fehler(504, "systembild_zeit", "devicectl: keine Antwort in 30 s.")
                ms = (time.monotonic() - beginn) * 1000
                if r.returncode != 0 or not os.path.exists(ziel):
                    return self.fehler(502, "systembild_fehler", (r.stderr or r.stdout).strip()[-400:] or "devicectl ohne Bild")
                return self.antwort(200, "image/png", open(ziel, "rb").read(), {"X-Cockpit-Ms": "%.0f" % ms})
        if was == "pyatv" and self.command == "POST":
            try:
                taste = (json.loads(self.koerper() or b"{}") or {}).get("taste")
            except ValueError:
                taste = None
            if not c["pyatv"]:
                return self.fehler(409, "kein_pyatv", "cockpit.py ohne --pyatv gestartet.")
            if taste not in PYATV_TASTEN:
                return self.fehler(400, "taste_unbekannt", "Tasten: " + ", ".join(PYATV_TASTEN))
            beginn = time.monotonic()
            try:
                c["pyatv_dienst"].taste(taste)
            except Abbruch as f:
                return self.fehler(502, "pyatv_fehler", str(f))
            return self.antwort(200, "application/json", json.dumps({"taste": taste, "ms": round((time.monotonic() - beginn) * 1000)}).encode())
        self.fehler(404, "nicht_gefunden", "Gibt es hier nicht.")


# --- Messreihe (Abschnitt 2 der Analyse)

def bild_holen(weg, abfrage):
    beginn = time.monotonic()
    s, k, d = weg.anfrage("GET", "/api/v1/ansicht/bild?" + urllib.parse.urlencode(abfrage), zeit=25)
    return s, (time.monotonic() - beginn) * 1000, len(d), k


def messen(weg, a):
    def reihe(name, abfrage, n=7):
        ms, kib, status, typ = [], [], set(), "-"
        for _ in range(n):
            s, t, b, k = bild_holen(weg, abfrage)
            status.add(s)
            if s == 200:
                ms.append(t)
                kib.append(b / 1024)
                typ = k.get("Content-Type", "-")
            time.sleep(0.15)
        if ms:
            print("| %-46s | %4.0f ms | %5.0f KiB | %s |" % (name, statistics.median(ms), statistics.median(kib), typ))
        else:
            print("| %-46s | Status %s |" % (name, sorted(status)))
        return statistics.median(ms) if ms else None

    def dauer(name, abfrage, sekunden=5.0, takt=None):
        """takt None: naechstes Bild, sobald das vorige da ist; sonst so viele Bilder je Sekunde."""
        n = bytes_ = gedrosselt = 0
        beginn = time.monotonic()
        while time.monotonic() - beginn < sekunden:
            t0 = time.monotonic()
            s, _, b, _ = bild_holen(weg, abfrage)
            if s == 200:
                n += 1
                bytes_ += b
            elif s == 429:
                gedrosselt += 1
                time.sleep(0.3)
            if takt:
                time.sleep(max(0, 1.0 / takt - (time.monotonic() - t0)))
        t = time.monotonic() - beginn
        return n, n / t, bytes_ * 8 / t / 1e6, gedrosselt

    def lesen_ms(pfad, n=5):
        ms = []
        for _ in range(n):
            t0 = time.monotonic()
            weg.json("GET", pfad)
            ms.append((time.monotonic() - t0) * 1000)
            time.sleep(1.1 if pfad == "/zustand" else 0.1)
        return statistics.median(ms)

    s, g = weg.json("GET", "/geraet")
    gd = (g or {}).get("geraet") or {}
    print("Geraet: %s (%s), App %s, Rolle %s" % (gd.get("name"), gd.get("plattform"), ((g or {}).get("steuerung") or {}).get("version"), (g or {}).get("rolle")))
    jpeg = bild_holen(weg, {"max_breite": 320, "format": "jpeg"})
    kann_jpeg = jpeg[0] == 200 and "jpeg" in (jpeg[3].get("Content-Type") or "")
    print("JPEG: %s\n" % ("ja" if kann_jpeg else "nein (App vor Build 12: Status %s, %s)" % (jpeg[0], jpeg[3].get("Content-Type"))))
    formate = [("PNG", {})] + ([("JPEG 0,6", {"format": "jpeg", "qualitaet": "0.6"})] if kann_jpeg else [])

    def lage(titel):
        print("| %s | Dauer (Median) | Groesse | Typ |\n|---|---|---|---|" % titel)
        for fname, f in formate:
            reihe("%s, Punkte (volle Breite)" % fname, dict(f))
            reihe("%s, max_breite=960" % fname, dict(f, max_breite=960))
            reihe("%s, max_breite=480" % fname, dict(f, max_breite=480))
            reihe("%s, pixel=true" % fname, dict(f, pixel="true"), n=3)
        print()

    weg.json("POST", "/ansicht", {"bildschirm": "mediathek"})
    time.sleep(1.5)
    lage("Mediathek")
    print("ansicht_lesen %.0f ms, zustand_lesen %.0f ms\n" % (lesen_ms("/ansicht"), lesen_ms("/zustand")))
    print("| Dauerabfrage Mediathek (5 s) | Bilder/s | Datenrate | 429 |\n|---|---|---|---|")
    for fname, f in formate:
        for breite in (960, 480):
            n, rate, mbit, g429 = dauer("", dict(f, max_breite=breite))
            print("| %s, %d | %.1f | %.1f Mbit/s | %d |" % (fname, breite, rate, mbit, g429))
    print()
    if not a.messen_titel:
        print("Ohne --messen-titel keine Wiedergabe (Haenger des Hauptthreads nicht gemessen).")
        return
    s, d = weg.json("POST", "/wiedergabe", {"titel_id": a.messen_titel}, zeit=40)
    if s != 200:
        print("wiedergabe_starten %s: Status %s %s" % (a.messen_titel, s, str(d)[:200]))
        return
    weg.json("PATCH", "/diagnose/anzeige", {"an": True})
    time.sleep(2)
    weg.json("POST", "/befehle", {"befehl": "pause"})
    time.sleep(0.5)
    lage("Wiedergabe (Pause)")

    def lauf(name, abfrage, takt, sekunden):
        """Wiedergabe von vorn, HUD an; zaehlt Haenger des Hauptthreads (diagnose_lesen.ruckeln) in dieser Zeit."""
        weg.json("POST", "/befehle", {"befehl": "springen", "position": 0})
        weg.json("POST", "/befehle", {"befehl": "weiter"})
        time.sleep(2.0)   # das Springen selbst kostet Haenger; erst danach zaehlen
        _, dg0 = weg.json("GET", "/diagnose")
        t0 = ((dg0 or {}).get("ruckeln") or {}).get("jetzt") or 0
        v0 = ((dg0 or {}).get("hud") or {}).get("renderer_verworfen") or 0
        if abfrage is None:
            time.sleep(sekunden)
            n = 0
        else:
            n, _, _, _ = dauer("", abfrage, sekunden, takt)
        _, dg1 = weg.json("GET", "/diagnose")
        r = (dg1 or {}).get("ruckeln") or {}
        h = [e for e in r.get("eintraege") or [] if e.get("art") == "hauptthread" and (e.get("t") or 0) >= t0]
        v1 = ((dg1 or {}).get("hud") or {}).get("renderer_verworfen") or 0
        print("| %-22s | %3d | %3d | %4.0f ms | %d |" % (name, n, len(h), max([e.get("ms") or 0 for e in h] or [0]), v1 - v0))

    _, z = weg.json("GET", "/zustand")
    sekunden = max(3.0, min(7.0, ((z or {}).get("dauer") or 9) - 4.0))
    print("| Abfrage (%.0f s Wiedergabe, HUD an) | Bilder | Hauptthread-Haenger | laengster | Renderer verworfen |\n|---|---|---|---|---|" % sekunden)
    lauf("keine", None, None, sekunden)
    for fname, f in formate:
        lauf("%s 1 Bild/s, 960" % fname, dict(f, max_breite=960), 1, sekunden)
        lauf("%s 2 Bilder/s, 960" % fname, dict(f, max_breite=960), 2, sekunden)
        lauf("%s 2 Bilder/s, 480" % fname, dict(f, max_breite=480), 2, sekunden)
        lauf("%s Dauer, 960" % fname, dict(f, max_breite=960), None, sekunden)
        lauf("%s Dauer, 480" % fname, dict(f, max_breite=480), None, sekunden)
    weg.json("PATCH", "/diagnose/anzeige", {"an": False})
    weg.json("POST", "/ansicht", {"bildschirm": "zurueck"})


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter,
                                epilog="\n".join(__doc__.splitlines()[1:]))
    p.add_argument("--adresse", help="Steuerung der App: https://<ip>:47812 (LAN) oder http://127.0.0.1:<port>")
    p.add_argument("--fingerabdruck", help="SHA-256 des App-Zertifikats (Einstellungen > API & MCP, Bonjour)")
    p.add_argument("--token", help="Token der Steuerung (sonst gemerkt oder Kopplung per PIN)")
    p.add_argument("--zustand", default=os.path.expanduser("~/.filmhort-geraetetest.json"), help="gemerkte Tokens (0600)")
    p.add_argument("--pin-befehl", help="Befehl, der die PIN ausgibt (Simulator); sonst Eingabe")
    p.add_argument("--geraet-name", default="Cockpit (%s)" % socket.gethostname().split(".")[0])
    p.add_argument("--port", type=int, default=47700, help="Port des Cockpits auf 127.0.0.1 (Vorgabe 47700; 0 = freier Port)")
    p.add_argument("--oeffnen", action="store_true", help="Seite gleich im Browser oeffnen")
    p.add_argument("--geraet", help="Name oder UDID fuer devicectl: Knopf \"Systembild\"")
    p.add_argument("--pyatv", metavar="IP", help="echte Fernbedienungstasten ueber pyatv (vorher --pyatv-einrichten und --pyatv-koppeln)")
    p.add_argument("--pyatv-einrichten", action="store_true", help="venv build/cockpit-venv anlegen und pyatv installieren")
    p.add_argument("--pyatv-koppeln", metavar="IP", help="pyatv einmal mit dem Apple TV koppeln (PIN am Fernseher)")
    p.add_argument("--messen", action="store_true", help="Messreihe statt Seite (Dauer/Groesse je Bild, Dauerabfrage, Haenger)")
    p.add_argument("--messen-titel", help="--messen: diesen Titel abspielen (titel_id), z. B. tit-2005 am Demo-Server")
    a = p.parse_args()
    try:
        if a.pyatv_einrichten:
            return pyatv_einrichten()
        if a.pyatv_koppeln:
            return pyatv_koppeln(a.pyatv_koppeln)
        if not a.adresse:
            p.error("--adresse fehlt")
        st = Steuerung(a.adresse, a.fingerabdruck)
        woher = token_besorgen(st, a)
        weg = Weg(st)
        if a.messen:
            return messen(weg, a)
        pyatv_dienst = None
        if a.pyatv:
            pyatv_python()
            if not (os.path.exists(PYATV_ZUSTAND) and json.load(open(PYATV_ZUSTAND)).get(a.pyatv)):
                raise Abbruch("pyatv ist mit %s nicht gekoppelt: werkzeuge/cockpit.py --pyatv-koppeln %s" % (a.pyatv, a.pyatv))
            pyatv_dienst = PyatvDienst(a.pyatv)
    except Abbruch as f:
        print(f)
        sys.exit(2)
    s, g = weg.json("GET", "/geraet")
    if s != 200:
        print("geraet_info: Status %s %s" % (s, g))
        sys.exit(2)
    gd = g.get("geraet") or {}
    dienst = ThreadingHTTPServer(("127.0.0.1", a.port), Cockpit)
    dienst.daemon_threads = True
    port = dienst.server_address[1]
    dienst.cockpit = {"weg": weg, "adresse": st.adresse, "sitzung": secrets.token_urlsafe(24), "geraet": a.geraet,
                      "pyatv": a.pyatv, "pyatv_dienst": pyatv_dienst,
                      "hosts": {"127.0.0.1:%d" % port, "localhost:%d" % port},
                      "origins": {"http://127.0.0.1:%d" % port, "http://localhost:%d" % port}}
    url = "http://127.0.0.1:%d/cockpit/?s=%s" % (port, dienst.cockpit["sitzung"])
    print("Geraet: %s (%s), Rolle %s, Token: %s" % (gd.get("name"), gd.get("plattform"), g.get("rolle"), woher))
    print("Cockpit: %s" % url)
    print("(nur dieser Mac, gilt bis zum Ende des Skripts; Strg-C beendet)", flush=True)
    if a.oeffnen:
        webbrowser.open(url)
    try:
        dienst.serve_forever()
    except KeyboardInterrupt:
        print()
    finally:
        if pyatv_dienst is not None:
            pyatv_dienst.ende()


if __name__ == "__main__":
    main()
