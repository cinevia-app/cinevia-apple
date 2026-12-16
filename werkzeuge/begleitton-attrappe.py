#!/usr/bin/env python3
"""Attrappe vor dem Demo-Server: ein Server mit Begleitton (Auftrag Engine 54, Server 70), solange der Beispielserver
ihn noch nicht kann.

Reicht alles an den Demo-Server weiter. Beim Aushandeln haengt sie an jedes Range-Angebot des Titels (Standard tit-2001)
eine Begleitton-Spur an, wie der Server sie nach docs/server.md (Abschnitt Begleitton) liefert:

    {"spur": 20001, "codec": "eac3", "sprache": "ger", "datei_id": "dat-begleitton",
     "url": "/api/v1/dateien/dat-begleitton/stream?zugang=attrappe"}

aber nur, wenn die App `faehigkeiten.audio_eingeschraenkt` meldet (Modus `an`) oder immer (Modus `immer`). Die Tondatei
rechnet sie beim Start einmal mit ffmpeg aus der AC-3-Spur (ger, 5.1) des Demo-Films: E-AC-3 640 kbit/s, CodecDelay
auf 0 gesetzt wie am Server.
`GET /api/v1/dateien/dat-begleitton/stream` liefert sie per Range.

Modus umschalten mit `POST /attrappe/modus {"modus": …}`:
- `an` (Standard): Begleitton nur fuer Clients mit `audio_eingeschraenkt`
- `immer`: Begleitton fuer jeden Client
- `aus`: Antworten des Demo-Servers unveraendert
- `kaputt`: Begleitton im Angebot, die Tondatei antwortet auf jedes Stueck ueber `--kaputt-ab` Bytes (Standard 4096) mit
  503: die Engine erkennt die Datei noch, liest dann aber nichts (Tondatei nicht erreichbar)
`GET /attrappe/stand`: Modus und Zaehler (aushandeln, mit_einschraenkung, begleitton_angeboten, stream_anfragen);
`POST /attrappe/zuruecksetzen`.

Aufruf:
    werkzeuge/demo-server.sh --hintergrund
    werkzeuge/begleitton-attrappe.py [--port 8790] [--ziel http://127.0.0.1:8799] [--titel tit-2001] &
    App: -server http://127.0.0.1:8790 -server-token demo
    UI-Test: TEST_RUNNER_FILMHORT_BEGLEITTON=http://127.0.0.1:8790 … -only-testing:Cinevia-tvOS-UITests/BegleittonLaufTests

Gegen den Pi nie.
"""
import argparse
import http.client
import json
import os
import re
import subprocess
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SPERRE = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
STAND = {"modus": "an", "aushandeln": 0, "mit_einschraenkung": 0, "begleitton_angeboten": 0, "stream_anfragen": 0,
         "stream_bytes": 0, "einschraenkung": None}
DATEI_ID = "dat-begleitton"
TONDATEI = None


def tondatei_erzeugen(ordner, medium):
    ziel = os.path.join(ordner, "begleitton-attrappe.eac3.mka")
    if os.path.exists(ziel) and os.path.getmtime(ziel) >= os.path.getmtime(medium) and b"\x56\xaa" not in open(ziel, "rb").read(1 << 16):
        return ziel
    os.makedirs(ordner, exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", medium, "-map", "0:a:0", "-c:a", "eac3", "-b:a", "640k",
                    "-metadata:s:a:0", "language=ger", "-metadata:s:a:0", "title=Deutsch (Begleitton E-AC-3)", ziel],
                   check=True)
    # Wie der Server (docs/server.md, Begleitton): kein CodecDelay, erster Block = erstes hoerbares Sample. ffmpeg schreibt
    # 5,333 ms; der Wert wird in der Datei auf 0 gesetzt (gleiche Laenge). Die Blockzeiten bleiben, damit liegt der Ton
    # wie die AC-3-Spur des Demo-Films, deren CodecDelay die Engine (wie bisher bei Hauptdateien) nicht abzieht.
    b = bytearray(open(ziel, "rb").read())
    i = b.find(b"\x56\xaa", 0, 1 << 16)
    if i >= 0 and b[i + 2] & 0x80:
        laenge = b[i + 2] & 0x7F
        b[i + 3:i + 3 + laenge] = bytes(laenge)
        open(ziel, "wb").write(bytes(b))
    return ziel


def begleitton_spur():
    return {"spur": 20001, "codec": "eac3", "sprache": ARGS.sprache, "datei_id": DATEI_ID,
            "url": "/api/v1/dateien/%s/stream?zugang=attrappe" % DATEI_ID}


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
        self.send_header("Content-Length", str(len(daten)))
        for k, v in (kopf or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if daten and self.command != "HEAD":
            self.wfile.write(daten)

    def json(self, status, obj):
        self.antwort(status, json.dumps(obj, ensure_ascii=False).encode())

    def koerper(self):
        laenge = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(laenge) if laenge else None

    def attrappe(self, pfad):
        if pfad == "/attrappe/stand":
            with SPERRE:
                return self.json(200, dict(STAND))
        if pfad == "/attrappe/zuruecksetzen" and self.command == "POST":
            with SPERRE:
                for k in ("aushandeln", "mit_einschraenkung", "begleitton_angeboten", "stream_anfragen", "stream_bytes"):
                    STAND[k] = 0
                STAND["einschraenkung"] = None
            return self.json(200, {"ok": True})
        if pfad == "/attrappe/modus" and self.command == "POST":
            m = (json.loads(self.koerper() or b"{}") or {}).get("modus")
            if m not in ("an", "immer", "aus", "kaputt"):
                return self.json(400, {"fehler": "modus an, immer, aus oder kaputt"})
            with SPERRE:
                STAND["modus"] = m
            return self.json(200, {"modus": m})
        return self.json(404, {"fehler": "unbekannt"})

    def aushandeln(self):
        k = self.koerper() or b"{}"
        try:
            anfrage = json.loads(k)
        except ValueError:
            anfrage = {}
        einschraenkung = (anfrage.get("faehigkeiten") or {}).get("audio_eingeschraenkt")
        c, r = self.ziel("POST", self.path, k)
        daten = r.read()
        c.close()
        with SPERRE:
            STAND["aushandeln"] += 1
            if einschraenkung:
                STAND["mit_einschraenkung"] += 1
                STAND["einschraenkung"] = einschraenkung
            modus = STAND["modus"]
        if r.status != 200 or modus == "aus" or anfrage.get("titel_id") != ARGS.titel:
            return self.antwort(r.status, daten, r.getheader("Content-Type") or "application/json")
        if modus == "an" and not einschraenkung:
            return self.antwort(r.status, daten, r.getheader("Content-Type") or "application/json")
        a = json.loads(daten)
        n = 0
        for angebot in a.get("angebote") or []:
            if angebot.get("protokoll") != "range":
                continue
            ton = angebot.get("audio") or []
            if not any(t.get("datei_id") == DATEI_ID for t in ton):
                ton.append(begleitton_spur())
                n += 1
            angebot["audio"] = ton
        with SPERRE:
            STAND["begleitton_angeboten"] += n
        self.json(200, a)

    def tondatei(self):
        groesse = os.path.getsize(TONDATEI)
        start, ende = 0, groesse - 1
        rng = self.headers.get("Range")
        if rng:
            m = re.fullmatch(r"bytes=(\d*)-(\d*)", rng.strip())
            if not m:
                return self.antwort(416, b"", kopf={"Content-Range": "bytes */%d" % groesse})
            if m.group(1):
                start = int(m.group(1))
                if m.group(2):
                    ende = min(int(m.group(2)), groesse - 1)
            elif m.group(2):
                start = max(0, groesse - int(m.group(2)))
        with SPERRE:
            STAND["stream_anfragen"] += 1
            kaputt = STAND["modus"] == "kaputt"
        # Kaputt: der Kopf (erste Bytes zum Erkennen) geht, jedes groessere Stueck nicht (die Engine liest in Bloecken)
        if kaputt and ende - start + 1 > ARGS.kaputt_ab:
            return self.json(503, {"code": "nicht_verfuegbar", "detail": "Attrappe: Tondatei absichtlich kaputt"})
        with open(TONDATEI, "rb") as f:
            f.seek(start)
            daten = f.read(ende - start + 1) if self.command != "HEAD" else b""
        with SPERRE:
            STAND["stream_bytes"] += len(daten)
        kopf = {"Accept-Ranges": "bytes"}
        status = 200
        if rng:
            status = 206
            kopf["Content-Range"] = "bytes %d-%d/%d" % (start, ende, groesse)
        self.send_response(status)
        self.send_header("Content-Type", "audio/x-matroska")
        self.send_header("Content-Length", str(ende - start + 1))
        for k2, v in kopf.items():
            self.send_header(k2, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(daten)

    def bearbeiten(self):
        pfad = urllib.parse.urlsplit(self.path).path
        if pfad.startswith("/attrappe/"):
            return self.attrappe(pfad)
        if self.command == "POST" and pfad == "/api/v1/wiedergabe/aushandeln":
            return self.aushandeln()
        if self.command in ("GET", "HEAD") and pfad == "/api/v1/dateien/%s/stream" % DATEI_ID:
            return self.tondatei()
        koerper = self.koerper()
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
            c.close()
            return
        if lang is None:
            daten = r.read()
            self.send_header("Content-Length", str(len(daten)))
            self.end_headers()
            self.wfile.write(daten)
        else:
            self.end_headers()
            while True:
                stueck = r.read(1 << 16)
                if not stueck:
                    break
                self.wfile.write(stueck)
        c.close()

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = bearbeiten


def main():
    global ARGS, TONDATEI
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--port", type=int, default=8790)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--ziel", default="http://127.0.0.1:8799")
    p.add_argument("--titel", default="tit-2001")
    p.add_argument("--sprache", default="ger")
    p.add_argument("--medium", default=os.path.join(os.path.dirname(__file__), "..", "build", "demo", "testmedien",
                                                     "h264-1080p23976-sdr.mkv"))
    p.add_argument("--kaputt-ab", type=int, default=4096, help="Stuecke ueber so vielen Bytes beantwortet die Tondatei im Modus kaputt mit 503")
    p.add_argument("--modus", default="an", choices=["an", "immer", "aus", "kaputt"])
    ARGS = p.parse_args()
    STAND["modus"] = ARGS.modus
    TONDATEI = tondatei_erzeugen(os.path.join(os.path.dirname(os.path.abspath(ARGS.medium)), "..", "begleitton"),
                                 os.path.abspath(ARGS.medium))
    print("Begleitton-Attrappe auf http://%s:%d -> %s, Tondatei %s (%d Bytes)" % (
        ARGS.host, ARGS.port, ARGS.ziel, TONDATEI, os.path.getsize(TONDATEI)), flush=True)
    ThreadingHTTPServer((ARGS.host, ARGS.port), Weiter).serve_forever()


if __name__ == "__main__":
    main()
