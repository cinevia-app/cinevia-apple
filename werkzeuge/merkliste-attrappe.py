#!/usr/bin/env python3
"""Attrappe fuer Merkliste und Hintergrundbilder vor dem Demo-Server (bis der Beispielserver sie kann).

Leitet alles an den Demo-Server weiter (auch Videos mit Range) und bildet nach, was Server-Sitzung 7 angekuendigt hat
(docs/auftrag-server-7.md im Server-Repo). Seit Server c6e8e76 kann der Beispielserver die Merkliste selbst; die
Attrappe bleibt fuer Hintergrundbilder (der Demo-Katalog hat keine) und, mit --ohne-merkliste, fuer einen Server ohne
Merkliste (404 "Unbekannter Pfad" wie ein aelterer Server):

    GET    /api/v1/listen/merkliste            {"eintraege": [{"titel_id", "gemerkt_am"}], "weiter": null}, juengste zuerst
    PUT    /api/v1/listen/merkliste/{titel_id} 200 {"titel_id", "gemerkt_am"}; unbekannter Titel 404
    DELETE /api/v1/listen/merkliste/{titel_id} 204
    GET    /api/v1/titel/{id}                  wie der Server, dazu "gemerkt"
    GET    /api/v1/titel/{id}/bilder/hintergrund   fuer Titel in --hintergrund das Poster im Querformat-Rahmen, sonst 404

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/merkliste-attrappe.py [--port 8798] [--ziel http://127.0.0.1:8799]            # Hintergrundbilder
    werkzeuge/merkliste-attrappe.py --eigene-merkliste [--gemerkt tit-2003,tit-2006]          # Server vor c6e8e76
    werkzeuge/merkliste-attrappe.py --port 8796 --ohne-merkliste
    App: -server http://127.0.0.1:8798 -server-token demo

Merkt sich nichts auf der Platte; jeder Start beginnt mit --gemerkt.
"""
import argparse
import datetime
import http.client
import json
import re
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SPERRE = threading.Lock()
MERKLISTE = {}  # titel_id -> gemerkt_am
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}


def jetzt():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


class Weiter(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def ziel(self, methode, pfad, koerper=None, kopf=None):
        u = urllib.parse.urlsplit(ARGS.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (kopf if kopf is not None else self.headers).items() if k.lower() not in HOP}
        c.request(methode, pfad, body=koerper, headers=h)
        return c, c.getresponse()

    def antwort(self, status, daten=b"", typ="application/json"):
        self.send_response(status)
        if daten or status != 204:
            self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if daten and self.command != "HEAD":
            self.wfile.write(daten)

    def problem(self, status, code, detail):
        self.antwort(status, json.dumps({"type": "about:blank", "title": code, "status": status, "code": code,
                                         "detail": detail}).encode(), "application/problem+json")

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
                if lang is None:
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(stueck), stueck))
                else:
                    self.wfile.write(stueck)
            if lang is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def titel_da(self, tid):
        # nur die Anmeldung weiterreichen: Content-Length des PUT liesse den Server bei einem GET auf einen Koerper warten
        kopf = {"Authorization": self.headers.get("Authorization", "")}
        c, r = self.ziel("GET", "/api/v1/titel/" + urllib.parse.quote(tid), kopf=kopf)
        r.read()
        c.close()
        return r.status == 200

    def hintergrund(self, pfad):
        """GET /titel/{id}/bilder/hintergrund: fuer --hintergrund das Poster, sonst 404; True, wenn beantwortet"""
        m = re.fullmatch(r"/api/v1/titel/([^/]+)/bilder/hintergrund", pfad)
        if not (m and self.command in ("GET", "HEAD")):
            return False
        if urllib.parse.unquote(m.group(1)) not in ARGS.hintergrund_ids:
            self.problem(404, "nicht_gefunden", "Kein Hintergrundbild.")
        else:
            self.path = self.path.replace("/bilder/hintergrund", "/bilder/poster")
            self.durchreichen()
        return True

    def bearbeite(self):
        pfad = urllib.parse.urlsplit(self.path).path
        if ARGS.ohne_merkliste and pfad.startswith("/api/v1/listen"):
            return self.problem(404, "nicht_gefunden", "Unbekannter Pfad %s" % pfad)
        if not ARGS.eigene_merkliste:
            return self.hintergrund(pfad) or self.durchreichen()
        if pfad == "/api/v1/listen/merkliste" and self.command == "GET":
            with SPERRE:
                e = [{"titel_id": t, "gemerkt_am": a} for t, a in sorted(MERKLISTE.items(), key=lambda x: x[1], reverse=True)]
            return self.antwort(200, json.dumps({"eintraege": e, "weiter": None}).encode())
        m = re.fullmatch(r"/api/v1/listen/merkliste/([^/]+)", pfad)
        if m:
            tid = urllib.parse.unquote(m.group(1))
            if self.command == "PUT":
                laenge = int(self.headers.get("Content-Length") or 0)
                if laenge:
                    self.rfile.read(laenge)
                if not self.titel_da(tid):
                    return self.problem(404, "nicht_gefunden", "Titel %s gibt es nicht." % tid)
                with SPERRE:
                    MERKLISTE.setdefault(tid, jetzt())
                    a = MERKLISTE[tid]
                return self.antwort(200, json.dumps({"titel_id": tid, "gemerkt_am": a}).encode())
            if self.command == "DELETE":
                with SPERRE:
                    MERKLISTE.pop(tid, None)
                return self.antwort(204)
            if self.command == "GET":
                with SPERRE:
                    a = MERKLISTE.get(tid)
                if a is None:
                    return self.problem(404, "nicht_gefunden", "Nicht auf der Merkliste.")
                return self.antwort(200, json.dumps({"titel_id": tid, "gemerkt_am": a}).encode())
        if self.hintergrund(pfad):
            return
        m = re.fullmatch(r"/api/v1/titel/([^/]+)", pfad)
        if m and self.command == "GET":
            c, r = self.ziel("GET", self.path)
            daten = r.read()
            c.close()
            if r.status == 200:
                d = json.loads(daten)
                with SPERRE:
                    d["gemerkt"] = urllib.parse.unquote(m.group(1)) in MERKLISTE
                daten = json.dumps(d, ensure_ascii=False).encode()
            return self.antwort(r.status, daten, r.getheader("Content-Type") or "application/json")
        return self.durchreichen()

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.bearbeite()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8798)
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--gemerkt", default="", help="Titel-IDs, die am Anfang auf der Merkliste stehen")
    p.add_argument("--hintergrund", default="tit-2002,tit-2005", help="Titel mit Hintergrundbild (sonst 404)")
    p.add_argument("--eigene-merkliste", action="store_true", help="Merkliste selbst nachbilden (Server vor c6e8e76)")
    p.add_argument("--ohne-merkliste", action="store_true", help="/listen/* mit 404 \"Unbekannter Pfad\" (Server ohne Merkliste)")
    ARGS = p.parse_args()
    ARGS.hintergrund_ids = set(filter(None, ARGS.hintergrund.split(",")))
    for i, t in enumerate(filter(None, ARGS.gemerkt.split(","))):
        MERKLISTE[t] = "2026-11-09T12:00:%02d.000000Z" % i
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Weiter)
    print("Merkliste-Attrappe: http://127.0.0.1:%d -> %s" % (ARGS.port, ARGS.ziel), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
