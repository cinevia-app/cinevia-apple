#!/usr/bin/env python3
"""Attrappe vor dem Demo-Server: Selbstaktualisierung des Servers (Server-Sitzung 32, Submodul e460019).

Der Beispielserver hat keinen Aktualisierungskanal (`GET /aktualisierung` meldet `zustand keine`, Einspielen 409). Die
Attrappe spielt einen Server mit Kanal und reicht alles andere an den Demo-Server weiter:

- `GET /server` und `GET /gesundheit`: `aktualisierung_verfuegbar` mit der angebotenen Fassung (--neu, Standard 0.3.1),
  solange sie nicht eingespielt ist; mit --einrichtung-offen `einrichtung: offen`.
- `GET /aktualisierung` (Recht verwalten; --ohne-verwalten: `GET /ich` ohne verwalten und hier 403): Kanal, zuletzt
  geprueft, `verfuegbar` (version, datum, hinweis), `zustand`, `weg` (--weg, Standard automatisch).
- `POST /aktualisierung/pruefen`: setzt `zuletzt_geprueft` auf jetzt.
- `POST /aktualisierung/einspielen` (`{"version": …}`): andere Fassung 409 `keine_aktualisierung`, waehrend eines Laufs
  409 `aktualisierung_laeuft`; sonst 202 `laeuft`, dann je --schritt Sekunden: laden 0/40/80 %, pruefen, einspielen,
  neustart. Beim Neustart nimmt die Attrappe --neustart Sekunden lang keine Verbindung an (Port zu), danach meldet sie
  die neue Version in `GET /server` und `zustand fertig`. Mit --fehler signatur_falsch endet der Lauf nach dem Laden
  mit `fehlgeschlagen` und diesem `grund`.
- Ruecksicht auf Zuschauer (Server-Sitzung 42, Erweiterung `neustart_ankuendigung`): `POST /attrappe/stream?laeuft=ja|nein`
  sagt der Attrappe, ob gerade ein Stream laeuft. Laeuft einer und fehlt `trotz_stream`, wartet der Lauf nach dem Pruefen
  (`schritt: warten`, `wartet_bis`, --warten Sekunden statt 10 Minuten) und endet dann mit `fehlgeschlagen`,
  `grund: stream_laeuft`; jeder weitere Versuch ohne `trotz_stream` bekommt sofort `409 stream_laeuft`, solange der Stream
  laeuft. Vor jedem Neustart `schritt: ankuendigung` mit `neustart_um` und das Ereignis `server.neustart_angekuendigt`
  (`{sekunden, um, grund, version}`, --ansage Sekunden) an jeden Strom `GET /ereignisse` (auch gleich nach dem Oeffnen,
  mit der Restzeit); mit --absage folgt statt des Neustarts `server.neustart_abgesagt` und `fehlgeschlagen`.
  `GET /ereignisse` beantwortet die Attrappe selbst (nur `server.`-Ereignisse und Lebenszeichen); beim Neustart
  schliesst sie alle offenen Verbindungen (Stream, Ereignisstrom), wie ein echter Neustart.
- `GET /attrappe/stand`: Zustand und Zaehler; `POST /attrappe/zuruecksetzen` zurueck auf die alte Fassung.

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/aktualisierung-attrappe.py [--port 8791] [--ziel http://127.0.0.1:8799] [--schritt 1.5] [--neustart 4]
    App: -server http://127.0.0.1:8791 -server-token demo

Gegen den Pi nie: dort aktualisiert sich der echte Server.
"""
import argparse
import datetime
import http.client
import json
import socket
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SPERRE = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
STAND = {"version": None, "eingespielt": False, "lauf": None, "zuletzt_geprueft": None, "anfragen": 0, "einspielen": 0,
         "neustarts": 0, "stream": False, "gewartet": False, "ansagen": 0, "absagen": 0, "stroeme": 0, "trotz": 0,
         "abgelehnt_stream": 0}
SERVER = None
OFFEN = set()        # Sockets der laufenden Verbindungen (beim Neustart schliessen)
STROEME = []         # je Ereignisstrom eine Liste ausstehender Ereignisse
ANSAGE = {"um": None, "version": None}
EREIGNIS_ID = [0]


def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def ereignis(typ, daten):
    """Ein Ereignis an alle offenen Stroeme (SPERRE gehalten)"""
    EREIGNIS_ID[0] += 1
    e = {"id": str(EREIGNIS_ID[0]), "typ": typ, "zeit": jetzt(), "daten": daten}
    for q in STROEME:
        q.append(e)
    return e


def jetzt():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def aktualisierung():
    """Stand wie GET /aktualisierung; schreitet den Lauf nach der Zeit fort"""
    s = STAND
    a = {"version": s["version"], "kanal": "https://beispiel.invalid/freigaben.json", "zuletzt_geprueft": s["zuletzt_geprueft"],
         "weg": ARGS.weg, "zustand": "keine"}
    if not s["eingespielt"]:
        a["verfuegbar"] = {"version": ARGS.neu, "datum": "2026-11-10", "hinweis": "Behebt das Einlesen grosser Abbilder."}
        a["zustand"] = "verfuegbar"
    lauf = s["lauf"]
    if lauf:
        if lauf.get("ende") == "fehlgeschlagen":
            a.update(zustand="fehlgeschlagen", grund=lauf["grund"], detail="Attrappe: %s" % lauf["grund"])
        elif lauf.get("ende") == "fertig":
            a.update(zustand="fertig")
            a.pop("verfuegbar", None)
        else:
            a.update(zustand="laeuft", schritt=lauf["schritt"])
            for k in ("prozent", "wartet_bis", "neustart_um"):
                if lauf.get(k) is not None:
                    a[k] = lauf[k]
    return a


def schliesse(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    try:
        sock.close()
    except OSError:
        pass


def neustart(lauf):
    """Port zu, alle Verbindungen zu, warten, Port wieder auf (wie der Neustart durch systemd)"""
    global SERVER
    with SPERRE:
        STAND["neustarts"] += 1
        offen = list(OFFEN)
    alt = SERVER
    alt.shutdown()
    alt.server_close()
    for c in offen:
        schliesse(c)
    time.sleep(ARGS.neustart)
    with SPERRE:
        STAND["version"] = ARGS.neu
        STAND["eingespielt"] = True
        lauf["ende"] = "fertig"
    starten()


def lauf_fuehren(lauf):
    """Der Lauf: laden, pruefen, [warten], ankuendigung, einspielen, neustart"""
    def setze(**k):
        with SPERRE:
            for n in ("prozent", "wartet_bis", "neustart_um"):
                lauf[n] = None
            lauf.update(k)

    def scheitere(grund):
        with SPERRE:
            lauf.update(ende="fehlgeschlagen", grund=grund)

    S = ARGS.schritt
    for p in (0, 40, 80):
        setze(schritt="laden", prozent=p)
        time.sleep(S)
    if ARGS.fehler:
        return scheitere(ARGS.fehler)
    setze(schritt="pruefen")
    time.sleep(S)
    mit_neustart = ARGS.weg != "von_hand"
    with SPERRE:
        stream = STAND["stream"]
    if mit_neustart and stream and not lauf["trotz"]:
        bis = time.time() + ARGS.warten
        setze(schritt="warten", wartet_bis=iso(bis))
        while time.time() < bis:
            with SPERRE:
                if not STAND["stream"]:
                    break
            time.sleep(0.2)
        with SPERRE:
            noch = STAND["stream"]
            if noch:
                STAND["gewartet"] = True
        if noch:
            return scheitere("stream_laeuft")
    if mit_neustart and ARGS.ansage > 0:
        um = time.time() + ARGS.ansage
        setze(schritt="ankuendigung", neustart_um=iso(um))
        with SPERRE:
            ANSAGE.update(um=um, version=lauf["version"])
            STAND["ansagen"] += 1
            ereignis("server.neustart_angekuendigt", {"sekunden": int(round(ARGS.ansage)), "um": iso(um), "grund": "aktualisierung",
                                                     "version": lauf["version"]})
        print("AKTUALISIERUNG-ATTRAPPE Neustart angekuendigt in %.0f s" % ARGS.ansage, flush=True)
        while time.time() < um:
            if ARGS.absage and time.time() > um - ARGS.ansage / 2:
                with SPERRE:
                    ANSAGE.update(um=None)
                    STAND["absagen"] += 1
                    ereignis("server.neustart_abgesagt", {"grund": "einspielen_fehlgeschlagen"})
                print("AKTUALISIERUNG-ATTRAPPE Neustart abgesagt", flush=True)
                return scheitere("einspielen_fehlgeschlagen")
            time.sleep(0.1)
    setze(schritt="einspielen")
    time.sleep(S)
    setze(schritt="neustart")
    with SPERRE:
        ANSAGE.update(um=None)
    if mit_neustart:
        neustart(lauf)
    else:
        with SPERRE:
            lauf["ende"] = "fertig"


class Weiter(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def setup(self):
        super().setup()
        with SPERRE:
            OFFEN.add(self.connection)

    def finish(self):
        with SPERRE:
            OFFEN.discard(self.connection)
        try:
            super().finish()
        except OSError:
            pass

    def ereignisse(self):
        """GET /ereignisse: nur server.-Ereignisse der Attrappe; wer waehrend einer Ansage oeffnet, bekommt sie gleich"""
        q = []
        with SPERRE:
            STAND["stroeme"] += 1
            STROEME.append(q)
            if ANSAGE["um"] and ANSAGE["um"] > time.time():
                EREIGNIS_ID[0] += 1
                q.append({"id": str(EREIGNIS_ID[0]), "typ": "server.neustart_angekuendigt", "zeit": jetzt(),
                          "daten": {"sekunden": int(round(ANSAGE["um"] - time.time())), "um": iso(ANSAGE["um"]),
                                    "grund": "aktualisierung", "version": ANSAGE["version"]}})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        try:
            self.wfile.write(b": lebt\n\n")
            self.wfile.flush()
            zuletzt = time.time()
            while True:
                with SPERRE:
                    raus = list(q)
                    del q[:]
                for e in raus:
                    self.wfile.write(("id: %s\nevent: %s\ndata: %s\n\n" % (e["id"], e["typ"], json.dumps(e))).encode())
                    self.wfile.flush()
                if time.time() - zuletzt > 10:
                    self.wfile.write(b": lebt\n\n")
                    self.wfile.flush()
                    zuletzt = time.time()
                time.sleep(0.1)
        except (BrokenPipeError, ConnectionResetError, OSError, ValueError):
            pass
        finally:
            with SPERRE:
                if q in STROEME:
                    STROEME.remove(q)

    def ziel(self, methode, pfad, koerper=None, kopf=None):
        u = urllib.parse.urlsplit(ARGS.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (kopf if kopf is not None else self.headers).items() if k.lower() not in HOP}
        c.request(methode, pfad, body=koerper, headers=h)
        return c, c.getresponse()

    def antwort(self, status, daten=b"", typ="application/json", kopf=None):
        self.send_response(status)
        if daten or status != 204:
            self.send_header("Content-Type", typ)
        for k, v in (kopf or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if daten and self.command != "HEAD":
            self.wfile.write(daten)

    def json(self, status, obj):
        self.antwort(status, json.dumps(obj, ensure_ascii=False).encode())

    def problem(self, status, code, detail, detail_code=None, werte=None):
        p = {"type": "about:blank", "title": code, "status": status, "code": code, "detail": detail,
             "detail_code": detail_code or code}
        if werte:
            p["detail_werte"] = werte
        self.antwort(status, json.dumps(p, ensure_ascii=False).encode(), "application/problem+json")

    def durchreichen(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        koerper = self.rfile.read(laenge) if laenge else None
        c, r = self.ziel(self.command, self.path, koerper)
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() not in HOP:
                self.send_header(k, v)
        lang = r.getheader("Content-Length")
        if lang is None:
            self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            while True:
                stueck = r.read(256 * 1024)
                if not stueck:
                    break
                self.wfile.write(b"%x\r\n%s\r\n" % (len(stueck), stueck) if lang is None else stueck)
            if lang is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True
        finally:
            c.close()

    def json_vom_ziel(self, pfad):
        c, r = self.ziel("GET", pfad, kopf={"Authorization": self.headers.get("Authorization", "")})
        daten = r.read()
        c.close()
        return r.status, (json.loads(daten) if daten else None)

    def recht(self):
        """Angemeldet und mit verwalten? Sonst Antwort geschickt und False"""
        status, d = self.json_vom_ziel("/api/v1/ich")
        if status == 401:
            self.problem(401, "nicht_angemeldet", "Nicht angemeldet.")
            return False
        if ARGS.ohne_verwalten or "verwalten" not in ((d or {}).get("rechte") or []):
            self.problem(403, "kein_zugriff", "Dafuer fehlt das Recht verwalten.")
            return False
        return True

    def bearbeite(self):
        pfad = urllib.parse.urlsplit(self.path).path
        with SPERRE:
            STAND["anfragen"] += 1
        if pfad == "/attrappe/stand":
            with SPERRE:
                return self.json(200, dict(STAND, aktualisierung=aktualisierung()))
        if pfad == "/attrappe/zuruecksetzen" and self.command == "POST":
            with SPERRE:
                STAND.update(version=ARGS.alt, eingespielt=False, lauf=None, zuletzt_geprueft=None, einspielen=0, stream=False,
                             gewartet=False, ansagen=0, absagen=0, trotz=0, abgelehnt_stream=0, neustarts=0)
                ANSAGE.update(um=None)
            return self.json(200, {"ok": True})
        if pfad == "/attrappe/stream" and self.command == "POST":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            with SPERRE:
                STAND["stream"] = q.get("laeuft", ["ja"])[0] == "ja"
                if not STAND["stream"]:
                    STAND["gewartet"] = False
                return self.json(200, {"stream": STAND["stream"]})
        if pfad == "/api/v1/ereignisse" and self.command == "GET":
            return self.ereignisse()
        if pfad in ("/api/v1/server", "/api/v1/gesundheit") and self.command == "GET":
            status, d = self.json_vom_ziel(self.path)
            if status == 200 and isinstance(d, dict):
                with SPERRE:
                    if not STAND["eingespielt"]:
                        d["aktualisierung_verfuegbar"] = ARGS.neu
                    if pfad == "/api/v1/server":
                        if isinstance(d.get("last"), dict):
                            d["last"]["stream_laeuft"] = STAND["stream"]
                        if ARGS.ohne_ansage_faehigkeit:
                            d["erweiterungen"] = [x for x in d.get("erweiterungen", []) if x != "neustart_ankuendigung"]
                        elif "neustart_ankuendigung" not in d.get("erweiterungen", []):
                            d.setdefault("erweiterungen", []).append("neustart_ankuendigung")
                    if pfad == "/api/v1/server" and isinstance(d.get("software"), dict):
                        d["software"]["version"] = STAND["version"]
                    if pfad == "/api/v1/gesundheit":
                        d["version"] = STAND["version"]
                    if ARGS.einrichtung_offen:
                        d["einrichtung"] = "offen"
            return self.json(status, d)
        if pfad == "/api/v1/ich" and self.command == "GET" and ARGS.ohne_verwalten:
            status, d = self.json_vom_ziel(self.path)
            if status == 200:
                d["rechte"] = [r for r in d.get("rechte", []) if r != "verwalten"]
            return self.json(status, d)
        if pfad == "/api/v1/aktualisierung" and self.command == "GET":
            if not self.recht():
                return
            with SPERRE:
                return self.json(200, aktualisierung())
        if pfad == "/api/v1/aktualisierung/pruefen" and self.command == "POST":
            if not self.recht():
                return
            with SPERRE:
                STAND["zuletzt_geprueft"] = jetzt()
                return self.json(200, aktualisierung())
        if pfad == "/api/v1/aktualisierung/einspielen" and self.command == "POST":
            laenge = int(self.headers.get("Content-Length") or 0)
            k = json.loads(self.rfile.read(laenge) or b"{}") if laenge else {}
            if not self.recht():
                return
            with SPERRE:
                a = aktualisierung()
                if a["zustand"] == "laeuft":
                    return self.problem(409, "aktualisierung_laeuft", "Eine Aktualisierung laeuft schon (%s)." % a.get("schritt"),
                                        werte={"schritt": a.get("schritt")})
                v = k.get("version") or ARGS.neu
                if STAND["eingespielt"] or v != ARGS.neu:
                    return self.problem(409, "keine_aktualisierung", "Fassung %s wird im Aktualisierungskanal nicht angeboten." % v,
                                        werte={"version": v})
                trotz = k.get("trotz_stream")
                if trotz is not None and not isinstance(trotz, bool):
                    return self.problem(400, "ungueltige_anfrage", "trotz_stream als Wahrheitswert")
                if STAND["stream"] and STAND["gewartet"] and not trotz and ARGS.weg != "von_hand":
                    STAND["abgelehnt_stream"] += 1
                    return self.problem(409, "stream_laeuft", "Es laeuft noch ein Stream, und es wurde schon 10 Minuten gewartet. "
                                        "Spaeter erneut versuchen oder mit trotz_stream einspielen (der Neustart wird den Zuschauern angekuendigt).",
                                        werte={"minuten": 10})
                lauf = {"beginn": time.time(), "version": v, "trotz": bool(trotz), "schritt": "laden", "prozent": 0}
                STAND["lauf"] = lauf
                STAND["einspielen"] += 1
                if trotz:
                    STAND["trotz"] += 1
                a = aktualisierung()
            threading.Thread(target=lauf_fuehren, args=(lauf,), daemon=True).start()
            return self.json(202, a)
        return self.durchreichen()

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.bearbeite()


def starten():
    global SERVER
    ThreadingHTTPServer.allow_reuse_address = True
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Weiter)
    s.daemon_threads = True
    SERVER = s
    threading.Thread(target=s.serve_forever, daemon=True).start()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8791)
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--alt", default="0.3.0", help="laufende Fassung vor dem Einspielen")
    p.add_argument("--neu", default="0.3.1", help="angebotene Fassung")
    p.add_argument("--weg", default="automatisch", choices=["automatisch", "selbst", "von_hand"])
    p.add_argument("--schritt", type=float, default=1.5, help="Sekunden je Schritt des Laufs")
    p.add_argument("--neustart", type=float, default=4.0, help="so lange ist der Port beim Neustart zu")
    p.add_argument("--fehler", help="Lauf endet nach dem Laden mit diesem grund (etwa signatur_falsch)")
    p.add_argument("--ansage", type=float, default=3.0, help="Sekunden zwischen Ankuendigung und Neustart (Server: 10, mit Stream 30; 0 = keine)")
    p.add_argument("--warten", type=float, default=6.0, help="so lange wartet ein Lauf auf das Ende des Streams (Server: 10 Minuten)")
    p.add_argument("--absage", action="store_true", help="statt des Neustarts server.neustart_abgesagt und fehlgeschlagen")
    p.add_argument("--ohne-ansage-faehigkeit", action="store_true", help="GET /server ohne Erweiterung neustart_ankuendigung")
    p.add_argument("--ohne-verwalten", action="store_true", help="GET /ich ohne verwalten, Aktualisierung 403")
    p.add_argument("--einrichtung-offen", action="store_true", help="einrichtung: offen in /server und /gesundheit")
    ARGS = p.parse_args()
    STAND["version"] = ARGS.alt
    starten()
    print("Aktualisierung-Attrappe: http://127.0.0.1:%d -> %s (%s -> %s, Weg %s)" % (ARGS.port, ARGS.ziel, ARGS.alt, ARGS.neu, ARGS.weg),
          flush=True)
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
