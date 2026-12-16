#!/usr/bin/env python3
"""Attrappe "Server weg/wieder da": reicht alles an den Demo-Server (oder eine andere Attrappe) weiter und kann den Port
schliessen und wieder oeffnen, wie ein Neustart des Servers (Auftrag Engine 12, Punkt 1).

Die App spricht mit --port (Standard 8790); gesteuert wird ueber --steuer (Standard 8791), das bleibt offen:

    POST /weg            Port zu: laufende Verbindungen (auch ein Stream) brechen ab, neue werden abgelehnt
    POST /weg?art=reset  Port bleibt offen, jede Anfrage wird ohne Antwort geschlossen, gezaehlt und mit Status 0 im
                         Verlauf vermerkt (Proben zaehlen)
    POST /da             Port wieder auf
    GET  /stand          da, art, seit, anfragen (je Muster), weg_verbindungen (art=reset), verlauf (letzte 200)
    POST /zuruecksetzen  Zaehler und Verlauf leeren
    POST /bewegen?datei=dat-2001&sekunden=8&danach=weiter|weg
                         Datei in Bewegung (Auftrag Engine 26, Punkt 2; Server ab 1f8de26): `sekunden` lang antworten
                         Stream, Kapitel, Untertitel, Disc-Inhalt und HLS dieser Datei mit `503 datei_in_bewegung`,
                         `Retry-After` (Rest + 1 s) und `detail_werte` {datei_id, sekunden}; was schon laeuft, liest zu
                         Ende (wie der Server ueber den offenen Deskriptor). Danach liefert dieselbe Kennung weiter
                         (`weiter`) oder es kommt `404 datei_fehlt` (`weg`, bis /bewegen/ende). `kopf=nein` laesst
                         `Retry-After` weg (dann gilt `detail_werte.sekunden`).
    POST /bewegen/ende   Bewegung beenden: alle Dateien liefern wieder

Mit --gesundheit ja beantwortet sie `GET /api/v1/gesundheit` selbst (200, wie ein Server ab 0.2.0), mit nein 404 (wie ein
aelterer Server, dann nennt auch `GET /server` Protokoll 1.0.0-entwurf.1); ohne die Option geht auch das an das Ziel (der Demo-Server kennt den Endpunkt erst ab Submodul fe2d144).
Der Waechter der App probt damit; im Verlauf steht, welchen Weg er nimmt (Auftrag Engine 13, Punkt 2).

Mit --lange-datei <mkv> liefert sie den Stream von --lange-fuer (Standard dat-2001) aus dieser Datei (Range), etwa
Testdaten/lang_h264_aac.mkv (4 Minuten, werkzeuge/testdateien.sh): die Demo-Medien sind nur 10 s lang. --drossel KBIT
begrenzt diesen Stream (wie ein Netz), damit die Engine nicht alles vorausliest.

Der Verlauf nennt je Anfrage Zeit, Methode, Pfad und Status; `PUT /fortschritt/...` zeigt, ob die App nach der
Rueckkehr nachmeldet. Kein TLS (wie der Demo-Server).

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/verbindung-attrappe.py [--port 8790] [--steuer 8791] [--ziel http://127.0.0.1:8799]
    App: -server http://127.0.0.1:8790 -server-token demo
"""
import argparse
import http.client
import json
import os
import re
import socket
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
SPERRE = threading.Lock()
ARGS = None
ZUSTAND = {"da": True, "art": None, "seit": time.time(), "weg_verbindungen": 0}
ANFRAGEN = {}
VERLAUF = []
OFFEN = set()       # Sockets der laufenden Verbindungen zur App
BEWEGUNG = {}       # datei -> {"bis": Zeit, "danach": "weiter"|"weg", "kopf": bool, "antworten": n, "weg": n}
BEWEGT = re.compile(r"/api/v1/dateien/([^/]+)/(stream|kapitel|untertitel|inhalt|hls)(/|$)")
SERVER = {"s": None}


def muster(pfad):
    teile = []
    for t in pfad.split("?")[0].split("/"):
        teile.append("{id}" if re.fullmatch(r"[a-z]{2,4}-[A-Za-z0-9_.-]+", t) else t)
    return "/".join(teile)


def merke(methode, pfad, status, token=False):
    m = "%s %s" % (methode, muster(pfad))
    with SPERRE:
        ANFRAGEN[m] = ANFRAGEN.get(m, 0) + 1
        VERLAUF.append({"zeit": round(time.time(), 3), "methode": methode, "pfad": pfad, "status": status, "token": token})
        del VERLAUF[:-200]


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

    def bearbeite(self):
        with SPERRE:
            weg = not ZUSTAND["da"]
            if weg and ZUSTAND["art"] == "reset":
                ZUSTAND["weg_verbindungen"] += 1
        if weg:
            # art=reset: die Anfrage noch lesen (Verlauf mit Status 0), dann ohne Antwort schliessen
            merke(self.command, self.path, 0, token=bool(self.headers.get("Authorization")))
            schliesse(self.connection)
            self.close_connection = True
            return
        if ARGS.gesundheit and urllib.parse.urlsplit(self.path).path == "/api/v1/gesundheit":
            ja = ARGS.gesundheit == "ja"
            merke(self.command, self.path, 200 if ja else 404)
            daten = json.dumps({"status": "ok", "version": "0.2.0", "laufzeit_sekunden": int(time.time() - ZUSTAND["seit"]),
                                "katalog_bereit": True} if ja else
                               {"code": "nicht_gefunden", "detail": "Pfad unbekannt", "detail_code": "pfad_unbekannt"}).encode()
            self.send_response(200 if ja else 404)
            self.send_header("Content-Type", "application/json" if ja else "application/problem+json")
            self.send_header("Content-Length", str(len(daten)))
            self.end_headers()
            self.wfile.write(daten)
            return
        if self.bewegung():
            return
        if ARGS.lange_datei and self.command in ("GET", "HEAD") and \
                urllib.parse.urlsplit(self.path).path == "/api/v1/dateien/%s/stream" % ARGS.lange_fuer:
            return self.datei_senden(ARGS.lange_datei)
        laenge = int(self.headers.get("Content-Length") or 0)
        koerper = self.rfile.read(laenge) if laenge else None
        u = urllib.parse.urlsplit(ARGS.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        try:
            c.request(self.command, self.path, body=koerper, headers=h)
            r = c.getresponse()
        except OSError as e:
            merke(self.command, self.path, 502)
            daten = json.dumps({"code": "server_fehler", "detail": "Ziel nicht erreichbar: %s" % e}).encode()
            self.send_response(502)
            self.send_header("Content-Type", "application/problem+json")
            self.send_header("Content-Length", str(len(daten)))
            self.end_headers()
            self.wfile.write(daten)
            return
        merke(self.command, self.path, r.status)
        if ARGS.gesundheit == "nein" and self.command == "GET" and urllib.parse.urlsplit(self.path).path == "/api/v1/server" \
                and r.status == 200:
            # Aelterer Server ganz: auch GET /server nennt ein Protokoll ohne /gesundheit (sonst erkennt die App den Weg
            # aus der Version und probt nie /server)
            d = json.loads(r.read() or b"{}")
            d["protokoll_version"] = "1.0.0-entwurf.1"
            d["protokoll_versionen"] = ["1.0.0-entwurf.1"]
            daten = json.dumps(d).encode()
            c.close()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(daten)))
            self.end_headers()
            self.wfile.write(daten)
            return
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
                stueck = r.read(64 * 1024)
                if not stueck:
                    break
                with SPERRE:
                    if not ZUSTAND["da"]:
                        raise ConnectionResetError("weg")
                if lang is None:
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(stueck), stueck))
                else:
                    self.wfile.write(stueck)
            if lang is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True
        finally:
            c.close()

    def bewegung(self):
        """503 datei_in_bewegung bzw. 404 datei_fehlt fuer eine Datei in Bewegung; False: normal weiter"""
        m = BEWEGT.match(urllib.parse.urlsplit(self.path).path)
        if not m:
            return False
        datei = m.group(1)
        with SPERRE:
            b = BEWEGUNG.get(datei)
            if not b:
                return False
            rest = b["bis"] - time.time()
            if rest > 0:
                b["antworten"] += 1
            elif b["danach"] == "weg":
                b["weg"] += 1
            else:
                del BEWEGUNG[datei]
                return False
            kopf = b["kopf"]
        if rest > 0:
            sek = int(rest) + 1
            status, o = 503, {"type": "about:blank", "title": "Service Unavailable", "status": 503, "code": "datei_in_bewegung",
                              "detail": "Datei %s liegt nicht mehr an ihrem Pfad; das Einlesen klaert in %d s, ob sie nur verschoben wurde." % (datei, sek),
                              "detail_code": "datei_in_bewegung", "detail_werte": {"datei_id": datei, "sekunden": sek}}
        else:
            sek = None
            status, o = 404, {"type": "about:blank", "title": "Not Found", "status": 404, "code": "nicht_gefunden",
                              "detail": "Datei %s ist nicht mehr da." % datei, "detail_code": "datei_fehlt",
                              "detail_werte": {"datei_id": datei}}
        merke(self.command, self.path, status)
        laenge = int(self.headers.get("Content-Length") or 0)
        if laenge:
            self.rfile.read(laenge)
        daten = json.dumps(o).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/problem+json")
        if sek is not None and kopf:
            self.send_header("Retry-After", str(sek))
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(daten)
        return True

    def datei_senden(self, pfad):
        """Lokale Datei mit Range (eine Spanne), gedrosselt mit --drossel"""
        groesse = os.path.getsize(pfad)
        von, bis = 0, groesse - 1
        m = re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", "") or "")
        status = 200
        if m and (m.group(1) or m.group(2)):
            status = 206
            if m.group(1):
                von = int(m.group(1))
                bis = min(int(m.group(2)), groesse - 1) if m.group(2) else groesse - 1
            else:
                von = max(0, groesse - int(m.group(2)))
        if von >= groesse:
            merke(self.command, self.path, 416)
            self.send_response(416)
            self.send_header("Content-Range", "bytes */%d" % groesse)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        merke(self.command, self.path, status)
        self.send_response(status)
        self.send_header("Content-Type", "video/x-matroska")
        self.send_header("Accept-Ranges", "bytes")
        if status == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (von, bis, groesse))
        self.send_header("Content-Length", str(bis - von + 1))
        self.end_headers()
        if self.command == "HEAD":
            return
        rate = ARGS.drossel * 1000 / 8 if ARGS.drossel else None
        beginn = time.time()
        gesendet = 0
        try:
            with open(pfad, "rb") as f:
                f.seek(von)
                rest = bis - von + 1
                while rest > 0:
                    with SPERRE:
                        if not ZUSTAND["da"]:
                            raise ConnectionResetError("weg")
                    stueck = f.read(min(64 * 1024, rest))
                    if not stueck:
                        break
                    self.wfile.write(stueck)
                    rest -= len(stueck)
                    gesendet += len(stueck)
                    if rate:
                        soll = gesendet / rate - (time.time() - beginn)
                        if soll > 0:
                            time.sleep(soll)
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.bearbeite()


def schliesse(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    try:
        sock.close()
    except OSError:
        pass


def oeffnen():
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Weiter)
    s.daemon_threads = True
    SERVER["s"] = s
    threading.Thread(target=s.serve_forever, daemon=True).start()


def zu():
    s = SERVER["s"]
    SERVER["s"] = None
    if s:
        s.shutdown()
        s.server_close()
    with SPERRE:
        offen = list(OFFEN)
    for c in offen:
        schliesse(c)


class Steuer(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def json(self, status, o):
        d = json.dumps(o, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(d)))
        self.end_headers()
        self.wfile.write(d)

    def stand(self):
        with SPERRE:
            return {"da": ZUSTAND["da"], "art": ZUSTAND["art"], "seit": ZUSTAND["seit"],
                    "weg_verbindungen": ZUSTAND["weg_verbindungen"], "anfragen": dict(ANFRAGEN), "verlauf": list(VERLAUF),
                    "offen": len(OFFEN),
                    "bewegung": {d: {"rest": round(max(0, b["bis"] - time.time()), 1), "danach": b["danach"],
                                     "antworten": b["antworten"], "weg": b["weg"]} for d, b in BEWEGUNG.items()}}

    def do_GET(self):
        if urllib.parse.urlsplit(self.path).path == "/stand":
            return self.json(200, self.stand())
        self.json(404, {"fehler": "unbekannt"})

    def do_POST(self):
        u = urllib.parse.urlsplit(self.path)
        q = urllib.parse.parse_qs(u.query)
        laenge = int(self.headers.get("Content-Length") or 0)
        if laenge:
            self.rfile.read(laenge)
        if u.path == "/weg":
            art = q.get("art", ["zu"])[0]
            with SPERRE:
                war = ZUSTAND["da"]
                ZUSTAND.update(da=False, art=art, seit=time.time(), weg_verbindungen=0)
            if war and art == "zu":
                zu()
            elif art == "reset":
                if SERVER["s"] is None:
                    oeffnen()
                with SPERRE:
                    offen = list(OFFEN)
                for c in offen:
                    schliesse(c)
            print("VERBINDUNG-ATTRAPPE weg (%s)" % art, flush=True)
            return self.json(200, self.stand())
        if u.path == "/da":
            with SPERRE:
                ZUSTAND.update(da=True, seit=time.time())
            if SERVER["s"] is None:
                for _ in range(50):
                    try:
                        oeffnen()
                        break
                    except OSError:
                        time.sleep(0.1)
            print("VERBINDUNG-ATTRAPPE da", flush=True)
            return self.json(200, self.stand())
        if u.path == "/bewegen":
            datei = q.get("datei", [ARGS.lange_fuer])[0]
            sek = float(q.get("sekunden", ["8"])[0])
            danach = q.get("danach", ["weiter"])[0]
            if danach not in ("weiter", "weg"):
                return self.json(400, {"fehler": "danach: weiter oder weg"})
            with SPERRE:
                BEWEGUNG[datei] = {"bis": time.time() + sek, "danach": danach, "kopf": q.get("kopf", ["ja"])[0] != "nein",
                                   "antworten": 0, "weg": 0}
            print("VERBINDUNG-ATTRAPPE bewegen %s %.0f s, danach %s" % (datei, sek, danach), flush=True)
            return self.json(200, self.stand())
        if u.path == "/bewegen/ende":
            with SPERRE:
                BEWEGUNG.clear()
            return self.json(200, self.stand())
        if u.path == "/zuruecksetzen":
            with SPERRE:
                ANFRAGEN.clear()
                VERLAUF.clear()
                ZUSTAND["weg_verbindungen"] = 0
            return self.json(200, self.stand())
        self.json(404, {"fehler": "unbekannt"})


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8790)
    p.add_argument("--steuer", type=int, default=8791)
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--lange-datei", help="lokale Datei fuer den Stream von --lange-fuer (Range)")
    p.add_argument("--lange-fuer", default="dat-2001")
    p.add_argument("--drossel", type=int, default=0, help="kbit/s fuer --lange-datei (0 = ungedrosselt)")
    p.add_argument("--gesundheit", choices=["ja", "nein"], help="GET /gesundheit selbst beantworten (ja: 200, nein: 404)")
    ARGS = p.parse_args()
    oeffnen()
    st = ThreadingHTTPServer(("127.0.0.1", ARGS.steuer), Steuer)
    print("Verbindung-Attrappe: http://127.0.0.1:%d -> %s, Steuerung http://127.0.0.1:%d" % (ARGS.port, ARGS.ziel, ARGS.steuer),
          flush=True)
    st.serve_forever()


if __name__ == "__main__":
    main()
