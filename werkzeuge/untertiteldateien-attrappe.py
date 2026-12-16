#!/usr/bin/env python3
"""Attrappe vor dem Demo-Server: Untertiteldateien neben dem Film als Spuren ab 10001 (Server ab Sitzung 40, S72).

Der Demo-Katalog hat keine Untertiteldateien (der Beispielserver nur an `dat-0001` seines eigenen Katalogs, dort
mit einem kuenstlichen Strom ohne Bild). Die Attrappe bildet nach, was der Server seit 8051ceb/aec7cd9 fuer jede
Datei tut, und reicht alles andere an den Demo-Server weiter (Videos mit Range):

- `GET /dateien/{id}/untertitel`: die Spuren des Demo-Servers und vier Dateien:
  10001 `Film.de.srt` (ger), 10002 `Film.en.forced.srt` (eng, erzwungen), 10003 `Film.Deutsch.sdh.ass` (ger, SDH),
  alle mit `angeboten: [webvtt, roh]`; 10004 `Film.fr.vtt` (fre) nur mit `[roh]` (Original als WebVTT lesen) und `erkannt: true` (Feld der Liste, Name ohne `.ocr.`).
  `--ohne-liste`: 404 `pfad_unbekannt` wie ein Server vor 0.2.0, die App muss mit dem Angebot auskommen.
- `GET /dateien/{id}/untertitel/1000n`: ohne Angabe oder `format=webvtt` WebVTT, `format=roh` das Original (SRT, ASS,
  WebVTT); 600 s lang je Sekunde ein Cue "Datei 1000n Sekunde s" (0,1 bis 0,9 s); erzwungen nur jede zehnte. Mit
  `format=bilder` 406. Unbekannte Spur 404.
- `POST /wiedergabe/aushandeln`: die Antwort des Demo-Servers, in jedem Angebot die Dateien wie der Server
  (`Aushandeln.swift`): kann der Client `webvtt`, Weg `webvtt`, sonst `datei`, wenn er das Format kann (die App meldet
  `srt`: 10001 und 10002 mit Weg `datei`), sonst fehlt die Datei.
- `GET /attrappe/stand`: Abrufe je Spur und Format, Listen, Aushandeln. `POST /attrappe/zuruecksetzen` setzt sie auf
  null; mit `{"ohne_liste": true|false}` schaltet sie --ohne-liste um.

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/untertiteldateien-attrappe.py [--port 8786] [--ziel http://127.0.0.1:8799] [--ohne-liste]
    App: -server http://127.0.0.1:8786 -server-token demo

Haelt nichts auf der Platte. Gegen den Pi nie.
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
STAND = {"abrufe": {}, "listen": 0, "aushandeln": 0}
DAUER = 600

DATEIEN = [
    {"spur": 10001, "format": "srt", "sprache": "ger", "erzwungen": False, "standard": False, "sdh": False,
     "angeboten": ["webvtt", "roh"], "datei": "Film.de.srt"},
    {"spur": 10002, "format": "srt", "sprache": "eng", "erzwungen": True, "standard": False, "sdh": False,
     "angeboten": ["webvtt", "roh"], "datei": "Film.en.forced.srt"},
    {"spur": 10003, "format": "ass", "sprache": "ger", "erzwungen": False, "standard": False, "sdh": True,
     "angeboten": ["webvtt", "roh"], "datei": "Film.Deutsch.sdh.ass"},
    {"spur": 10004, "format": "webvtt", "sprache": "fre", "erzwungen": False, "standard": False, "sdh": False,
     "angeboten": ["roh"], "datei": "Film.fr.vtt", "erkannt": True},
]


def zeit(s, komma=False):
    h, r = divmod(s, 3600)
    m, r = divmod(r, 60)
    t = "%02d:%02d:%06.3f" % (h, m, r)
    return t.replace(".", ",") if komma else t


def cues(d):
    """(start, ende, text) je Sekunde; erzwungene Dateien nur jede zehnte Sekunde"""
    schritt = 10 if d["erzwungen"] else 1
    return [(s + 0.1, s + 0.9, "Datei %d Sekunde %d" % (d["spur"], s)) for s in range(0, DAUER, schritt)]


def webvtt(d):
    return "WEBVTT\n\n" + "".join("%s --> %s\n%s\n\n" % (zeit(a), zeit(b), t) for a, b, t in cues(d))


def roh(d):
    if d["format"] == "srt":
        return "".join("%d\n%s --> %s\n%s\n\n" % (i + 1, zeit(a, True), zeit(b, True), t)
                       for i, (a, b, t) in enumerate(cues(d)))
    if d["format"] == "ass":
        kopf = "[Script Info]\nScriptType: v4.00+\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
        return kopf + "".join("Dialogue: 0,%s,%s,Default,,0,0,0,,%s\n" % (zeit(a)[1:-1], zeit(b)[1:-1], t) for a, b, t in cues(d))
    return webvtt(d)


class Weiter(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def ziel(self, methode, pfad, koerper=None):
        u = urllib.parse.urlsplit(ARGS.ziel)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        if koerper is not None:
            h["Content-Length"] = str(len(koerper))
        c.request(methode, pfad, body=koerper, headers=h)
        return c, c.getresponse()

    def antwort(self, status, daten=b"", typ="application/json", kopf=None):
        self.send_response(status)
        self.send_header("Content-Type", typ)
        for k, v in (kopf or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(daten)))
        self.end_headers()
        if daten and self.command != "HEAD":
            self.wfile.write(daten)

    def json(self, status, obj):
        self.antwort(status, json.dumps(obj, ensure_ascii=False).encode())

    def problem(self, status, code, detail):
        p = {"type": "about:blank", "title": code, "status": status, "code": code, "detail": detail, "detail_code": code}
        self.antwort(status, json.dumps(p, ensure_ascii=False).encode(), "application/problem+json")

    def koerper(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(laenge) if laenge else None

    def durchreichen(self, koerper=None):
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
                self.wfile.write(stueck if lang is not None else b"%x\r\n%s\r\n" % (len(stueck), stueck))
            if lang is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def json_vom_ziel(self, koerper=None):
        c, r = self.ziel(self.command, self.path, koerper)
        daten = r.read()
        c.close()
        return r.status, (json.loads(daten) if daten else None)

    def bearbeite(self):
        u = urllib.parse.urlsplit(self.path)
        pfad, abfrage = u.path, urllib.parse.parse_qs(u.query)
        if pfad == "/attrappe/stand":
            with SPERRE:
                return self.json(200, STAND)
        if pfad == "/attrappe/zuruecksetzen":
            k = json.loads(self.koerper() or b"{}")
            with SPERRE:
                STAND.update(abrufe={}, listen=0, aushandeln=0)
                if "ohne_liste" in k:
                    ARGS.ohne_liste = bool(k["ohne_liste"])
            return self.json(200, STAND)
        m = re.fullmatch(r"/api/v1/dateien/([^/]+)/untertitel", pfad)
        if m and self.command in ("GET", "HEAD"):
            with SPERRE:
                STAND["listen"] += 1
            if ARGS.ohne_liste:
                return self.antwort(404, json.dumps({"type": "about:blank", "title": "Not Found", "status": 404,
                                                     "code": "nicht_gefunden", "detail": "Pfad unbekannt",
                                                     "detail_code": "pfad_unbekannt"}).encode(), "application/problem+json")
            status, liste = self.json_vom_ziel()
            if status != 200:
                return self.json(status, liste or {})
            liste["eintraege"] = [e for e in liste.get("eintraege", []) if e.get("spur", 0) < 10001] + DATEIEN
            return self.json(200, liste)
        m = re.fullmatch(r"/api/v1/dateien/([^/]+)/untertitel/(\d+)", pfad)
        if m and int(m.group(2)) >= 10001 and self.command in ("GET", "HEAD"):
            d = next((x for x in DATEIEN if x["spur"] == int(m.group(2))), None)
            if d is None:
                return self.problem(404, "untertitel_unbekannt", "Untertitelspur %s gibt es nicht." % m.group(2))
            f = (abfrage.get("format") or [None])[0] or ("webvtt" if "webvtt" in d["angeboten"] else "roh")
            if f not in d["angeboten"]:
                return self.problem(406, "format_nicht_angeboten", "Spur %d bietet %s nicht an." % (d["spur"], f))
            with SPERRE:
                k = "%d %s" % (d["spur"], f)
                STAND["abrufe"][k] = STAND["abrufe"].get(k, 0) + 1
            if f == "webvtt":
                return self.antwort(200, webvtt(d).encode(), "text/vtt; charset=utf-8")
            typ = {"srt": "application/x-subrip", "ass": "text/x-ssa", "webvtt": "text/vtt"}[d["format"]]
            return self.antwort(200, roh(d).encode(), typ + "; charset=utf-8")
        if pfad == "/api/v1/wiedergabe/aushandeln" and self.command == "POST":
            k = self.koerper()
            anfrage = json.loads(k or b"{}")
            kann = set((anfrage.get("faehigkeiten") or {}).get("untertitel") or [])
            status, a = self.json_vom_ziel(k)
            with SPERRE:
                STAND["aushandeln"] += 1
            if status == 200:
                for an in a.get("angebote", []):
                    ut = [x for x in an.get("untertitel", []) if x.get("spur", 0) < 10001]
                    for d in DATEIEN:
                        weg = "webvtt" if "webvtt" in kann else "datei" if d["format"] in kann else None
                        if weg:
                            e = {"spur": d["spur"], "sprache": d["sprache"], "weg": weg, "datei": d["datei"]}
                            if d["erzwungen"]:
                                e["erzwungen"] = True
                            if d["sdh"]:
                                e["sdh"] = True
                            ut.append(e)
                    an["untertitel"] = ut
            return self.json(status, a)
        return self.durchreichen(self.koerper())

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.bearbeite()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8786)
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--ohne-liste", action="store_true", help="GET /dateien/{id}/untertitel 404 (nur das Angebot)")
    ARGS = p.parse_args()
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Weiter)
    print("Untertiteldateien-Attrappe: http://127.0.0.1:%d -> %s" % (ARGS.port, ARGS.ziel), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
