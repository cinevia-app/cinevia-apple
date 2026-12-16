#!/usr/bin/env python3
"""Attrappe vor dem Demo-Server: aeltere und fremde Server fuer die Faehigkeiten der App (Auftrag Engine 23, Punkt 3).

Die App bietet neuere Operationen (Befunde, Aktualisierung, Quellen zur Laufzeit) nur an, wenn der Server sie kann
(App/Gemeinsam/ServerFaehigkeiten.swift). Die Attrappe spielt verschiedene Server und zaehlt, ob die App trotzdem
fragt. Alles andere reicht sie an den Demo-Server weiter. Art umschalten mit `POST /attrappe/modus {"modus": …}`:

- `referenz`: wie der Demo-Server (`mcp-beispielserver` 0.3.0, ohne Liste): alles da.
- `alt`: `software` `filmhort-server` 0.2.0, ohne Liste; die neueren Routen antworten 404 `pfad_unbekannt`.
- `fremd`: `software` `anderer-server` 2.1, ohne Liste; die neueren Routen 404 ohne Koerper.
- `luege`: `filmhort-server` 0.3.0 (die App bietet alles an), die neueren Routen aber 404 `pfad_unbekannt`.
- `liste`: `erweiterungen` mit den Namen aus --liste (Standard `befunde`); nur diese Routen gehen durch, die anderen 404.
  Mit `"feld": true` steht die Liste im Feld `faehigkeiten` statt in `erweiterungen`.
- `pi`: wie der Pi auf Server-Stand 7b67be9: `filmhort-server` 0.3.0 mit den zwoelf Namen in `erweiterungen` (drei alte,
  neun seit 0.2.0), alles da; `GET /einstellungen` nennt `sicherung_wiederhergestellt` (Pi nach `--wiederherstellen`).
- `durch`: die Auskunft des Demo-Servers unveraendert (Beispielserver ab 7b67be9: sieben Namen).
Der Demo-Server nennt seit 7b67be9 selbst Namen; `referenz`, `alt`, `fremd`, `luege` und `liste` nehmen sie heraus, damit
sie weiter Server ohne Liste (bzw. mit genau der Liste) spielen.

Neuere Routen: `GET /quellen/{id}/befunde` (befunde), `/aktualisierung…` (aktualisierung), `POST /quellen` und
`DELETE /quellen/{id}` (quellen_laufzeit). `GET /attrappe/stand`: Art und Anfragen je Faehigkeit (durchgelassen und
abgewiesen); `POST /attrappe/zuruecksetzen` setzt die Zaehler zurueck.

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/faehigkeiten-attrappe.py [--port 8789] [--ziel http://127.0.0.1:8799] &
    App: -server http://127.0.0.1:8789 -server-token demo; Pruefung: werkzeuge/faehigkeiten-pruefen.py

Gegen den Pi nie.
"""
import argparse
import http.client
import json
import re
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SPERRE = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
NAMEN = ("befunde", "aktualisierung", "quellen_laufzeit")
# Seit 0.2.0 hinzugekommen (Server-Sitzung 38, FilmhortProtokoll.Erweiterung); der Pi nennt dazu die drei alten
NEUE_NAMEN = ("befunde", "aktualisierung", "quellen_laufzeit", "einrichtung", "winkel", "treffer_grund", "gesundheit",
              "metriken", "pairing_wartend")
PI_NAMEN = ["hls_remux", "abbild_inhalt", "untertitel_bilder"] + list(NEUE_NAMEN)
WIEDERHERGESTELLT = {"stand": "2026-11-10T02:30:04Z", "am": "2026-11-10T19:12:40Z", "version": "0.3.0"}
STAND = {"modus": "referenz", "liste": ["befunde"], "feld": False, "anfragen": {}, "abgewiesen": {}}


def faehigkeit(methode, pfad):
    """Welche neuere Operation die Anfrage ist (oder None)"""
    p = urllib.parse.urlsplit(pfad).path
    if not p.startswith("/api/v1/"):
        return None
    p = p[len("/api/v1"):]
    if re.fullmatch(r"/quellen/[^/]+/befunde", p):
        return "befunde"
    if p == "/aktualisierung" or p.startswith("/aktualisierung/"):
        return "aktualisierung"
    if (methode == "POST" and p == "/quellen") or (methode == "DELETE" and re.fullmatch(r"/quellen/[^/]+", p)):
        return "quellen_laufzeit"
    return None


def erlaubt(name):
    m = STAND["modus"]
    if m in ("referenz", "pi", "durch"):
        return True
    if m == "liste":
        return name in STAND["liste"]
    return False


class Weiter(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def ziel(self, methode, pfad, koerper=None):
        u = urllib.parse.urlsplit(ARGS.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        c.request(methode, pfad, body=koerper, headers=h)
        return c, c.getresponse()

    def antwort(self, status, daten=b"", typ="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if daten and self.command != "HEAD":
            self.wfile.write(daten)

    def json(self, status, obj):
        self.antwort(status, json.dumps(obj, ensure_ascii=False).encode())

    def unbekannt(self):
        """404 wie ein Server, der die Route nicht kennt"""
        if STAND["modus"] == "fremd":
            return self.antwort(404, b"", "text/plain")
        pfad = urllib.parse.urlsplit(self.path).path
        p = {"type": "about:blank", "title": "Not Found", "status": 404, "code": "nicht_gefunden",
             "detail": "Pfad %s gibt es nicht." % pfad, "detail_code": "pfad_unbekannt", "detail_werte": {"pfad": pfad}}
        self.antwort(404, json.dumps(p, ensure_ascii=False).encode(), "application/problem+json")

    def koerper(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(laenge) if laenge else None

    def server_auskunft(self):
        c, r = self.ziel("GET", self.path)
        daten = r.read()
        c.close()
        if r.status != 200:
            return self.antwort(r.status, daten)
        a = json.loads(daten)
        with SPERRE:
            m = STAND["modus"]
            if m == "durch":
                return self.json(200, a)
            if m == "pi":
                a["software"] = {"name": "filmhort-server", "version": "0.3.0"}
                a["erweiterungen"] = list(PI_NAMEN)
                return self.json(200, a)
            a["erweiterungen"] = [e for e in (a.get("erweiterungen") or []) if e not in NEUE_NAMEN]
            if m == "alt":
                a["software"] = {"name": "filmhort-server", "version": "0.2.0"}
            elif m == "fremd":
                a["software"] = {"name": "anderer-server", "version": "2.1"}
            elif m == "luege":
                a["software"] = {"name": "filmhort-server", "version": "0.3.0"}
            elif m == "liste":
                if STAND["feld"]:
                    a["faehigkeiten"] = list(STAND["liste"])
                else:
                    a["erweiterungen"] = list(a.get("erweiterungen") or []) + list(STAND["liste"])
        self.json(200, a)

    def einstellungen_pi(self):
        c, r = self.ziel("GET", self.path)
        daten = r.read()
        c.close()
        # Der Demo-Server kennt /einstellungen nicht ueberall: dann eine kleine Antwort wie vom Pi
        e = json.loads(daten) if r.status == 200 else {
            "umwandlung_reihenfolge": "weiterschauen", "sicherung_taeglich": "03:30",
            "sicherung_letzte": "2026-11-11T03:30:02+01:00 2026-11-11_0330", "naechste_sicherung": "2026-11-12T03:30:00+01:00",
            "herkunft": {"sicherung_taeglich": "konfiguration", "umwandlung_reihenfolge": "vorgabe"}}
        e["sicherung_wiederhergestellt"] = dict(WIEDERHERGESTELLT)
        self.json(200, e)

    def bearbeiten(self):
        pfad = urllib.parse.urlsplit(self.path).path
        if pfad.startswith("/attrappe/"):
            return self.attrappe(pfad)
        if self.command == "GET" and pfad == "/api/v1/server":
            return self.server_auskunft()
        if self.command == "GET" and pfad == "/api/v1/einstellungen" and STAND["modus"] == "pi":
            return self.einstellungen_pi()
        name = faehigkeit(self.command, self.path)
        koerper = self.koerper()
        if name:
            with SPERRE:
                ok = erlaubt(name)
                zaehler = STAND["anfragen"] if ok else STAND["abgewiesen"]
                zaehler[name] = zaehler.get(name, 0) + 1
            if not ok:
                return self.unbekannt()
        c, r = self.ziel(self.command, self.path, koerper)
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() not in HOP:
                self.send_header(k, v)
        lang = r.getheader("Content-Length")
        if r.status in (204, 304) or self.command == "HEAD":
            if lang is None:
                self.send_header("Content-Length", "0")
            self.end_headers()
            r.read()
            return c.close()
        if lang is None:
            self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            # Stueckweise (Ereignisstrom /ereignisse, Streams)
            while True:
                stueck = r.read1(256 * 1024) if lang is None else r.read(256 * 1024)
                if not stueck:
                    break
                self.wfile.write(b"%x\r\n%s\r\n" % (len(stueck), stueck) if lang is None else stueck)
                self.wfile.flush()
            if lang is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def attrappe(self, pfad):
        k = self.koerper()
        if pfad == "/attrappe/stand":
            with SPERRE:
                return self.json(200, STAND)
        if pfad == "/attrappe/zuruecksetzen" and self.command == "POST":
            with SPERRE:
                STAND["anfragen"], STAND["abgewiesen"] = {}, {}
                return self.json(200, STAND)
        if pfad == "/attrappe/modus" and self.command == "POST":
            w = json.loads(k or b"{}")
            if w.get("modus") not in ("referenz", "alt", "fremd", "luege", "liste", "pi", "durch"):
                return self.json(400, {"fehler": "modus: referenz, alt, fremd, luege, liste, pi, durch"})
            with SPERRE:
                STAND["modus"] = w["modus"]
                STAND["liste"] = [n for n in w.get("liste", ARGS.liste.split(",")) if n]
                STAND["feld"] = bool(w.get("feld"))
                STAND["anfragen"], STAND["abgewiesen"] = {}, {}
                return self.json(200, STAND)
        self.json(404, {"fehler": "unbekannt"})

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = bearbeiten


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8789)
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--liste", default="befunde", help="Namen fuer die Art liste (Komma), aus " + ", ".join(NAMEN))
    ARGS = p.parse_args()
    STAND["liste"] = [n for n in ARGS.liste.split(",") if n]
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Weiter)
    print("Faehigkeiten-Attrappe auf http://127.0.0.1:%d vor %s" % (ARGS.port, ARGS.ziel), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
