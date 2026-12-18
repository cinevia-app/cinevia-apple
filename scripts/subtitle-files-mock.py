#!/usr/bin/env python3
"""Mock in front of the demo server: subtitle files next to the film as tracks from 10001 (server from session 40, S72).

The demo catalog has no subtitle files (the example server only at `dat-0001` of its own catalog, there with an
artificial stream without picture). The mock emulates what the server has done for every file since 8051ceb/aec7cd9
and passes everything else on to the demo server (videos with range):

- `GET /files/{id}/subtitles`: the demo server's tracks plus four files:
  10001 `Film.de.srt` (ger), 10002 `Film.en.forced.srt` (eng, forced), 10003 `Film.Deutsch.sdh.ass` (ger, SDH),
  all with `offered: [webvtt, raw]`; 10004 `Film.fr.vtt` (fre) only with `[raw]` (read the original as WebVTT) and
  `detected: true` (field of the list, name without `.ocr.`).
  `--without-list`: 404 `path_unknown` like a server before 0.2.0; the app has to make do with the offer.
- `GET /files/{id}/subtitles/1000n`: without a format or with `format=webvtt` WebVTT, `format=raw` the original (SRT,
  ASS, WebVTT); 600 s long, one cue per second "File 1000n second s" (0.1 to 0.9 s); forced only every tenth. With
  `format=images` 406. Unknown track 404.
- `POST /playback/negotiate`: the demo server's answer, with the files in every offer like the server does it
  (`Negotiate.swift`): if the client supports `webvtt`, mode `webvtt`, otherwise `file` if it supports the format (the
  app reports `srt`: 10001 and 10002 with mode `file`), otherwise the file is left out.
- `GET /mock/status`: fetches per track and format, lists, negotiations. `POST /mock/reset` sets them to zero; with
  `{"without_list": true|false}` it switches --without-list.

Usage:
    scripts/demo-server.sh --background
    scripts/subtitle-files-mock.py [--port 8786] [--target http://127.0.0.1:8799] [--without-list]
    App: -server http://127.0.0.1:8786 -server-token demo

Keeps nothing on disk. Never against the Pi.
"""
import argparse
import http.client
import json
import re
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
STATUS = {"fetches": {}, "lists": 0, "negotiations": 0}
DURATION = 600

FILES = [
    {"track": 10001, "format": "srt", "language": "ger", "forced": False, "standard": False, "sdh": False,
     "offered": ["webvtt", "raw"], "file": "Film.de.srt"},
    {"track": 10002, "format": "srt", "language": "eng", "forced": True, "standard": False, "sdh": False,
     "offered": ["webvtt", "raw"], "file": "Film.en.forced.srt"},
    {"track": 10003, "format": "ass", "language": "ger", "forced": False, "standard": False, "sdh": True,
     "offered": ["webvtt", "raw"], "file": "Film.Deutsch.sdh.ass"},
    {"track": 10004, "format": "webvtt", "language": "fre", "forced": False, "standard": False, "sdh": False,
     "offered": ["raw"], "file": "Film.fr.vtt", "detected": True},
]


def timestamp(s, comma=False):
    h, r = divmod(s, 3600)
    m, r = divmod(r, 60)
    t = "%02d:%02d:%06.3f" % (h, m, r)
    return t.replace(".", ",") if comma else t


def cues(d):
    """(start, end, text) per second; forced files only every tenth second"""
    step = 10 if d["forced"] else 1
    return [(s + 0.1, s + 0.9, "File %d second %d" % (d["track"], s)) for s in range(0, DURATION, step)]


def webvtt(d):
    return "WEBVTT\n\n" + "".join("%s --> %s\n%s\n\n" % (timestamp(a), timestamp(b), t) for a, b, t in cues(d))


def raw(d):
    if d["format"] == "srt":
        return "".join("%d\n%s --> %s\n%s\n\n" % (i + 1, timestamp(a, True), timestamp(b, True), t)
                       for i, (a, b, t) in enumerate(cues(d)))
    if d["format"] == "ass":
        head = "[Script Info]\nScriptType: v4.00+\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
        return head + "".join("Dialogue: 0,%s,%s,Default,,0,0,0,,%s\n" % (timestamp(a)[1:-1], timestamp(b)[1:-1], t)
                              for a, b, t in cues(d))
    return webvtt(d)


class Forward(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def target(self, method, path, body=None):
        u = urllib.parse.urlsplit(ARGS.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        if body is not None:
            h["Content-Length"] = str(len(body))
        c.request(method, path, body=body, headers=h)
        return c, c.getresponse()

    def respond(self, status, data=b"", content_type="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def json(self, status, obj):
        self.respond(status, json.dumps(obj, ensure_ascii=False).encode())

    def problem(self, status, code, detail, detail_code=None, values=None):
        p = {"type": "about:blank", "title": code, "status": status, "code": code, "detail": detail,
             "detail_code": detail_code or code}
        if values:
            p["detail_values"] = values
        self.respond(status, json.dumps(p, ensure_ascii=False).encode(), "application/problem+json")

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else None

    def pass_through(self, body=None):
        c, r = self.target(self.command, self.path, body)
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() not in HOP:
                self.send_header(k, v)
        content_length = r.getheader("Content-Length")
        if content_length is None:
            self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            while True:
                chunk = r.read(256 * 1024)
                if not chunk:
                    break
                self.wfile.write(chunk if content_length is not None else b"%x\r\n%s\r\n" % (len(chunk), chunk))
            if content_length is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def json_from_target(self, body=None):
        c, r = self.target(self.command, self.path, body)
        data = r.read()
        c.close()
        return r.status, (json.loads(data) if data else None)

    def handle_request(self):
        u = urllib.parse.urlsplit(self.path)
        path, query = u.path, urllib.parse.parse_qs(u.query)
        if path == "/mock/status":
            with LOCK:
                return self.json(200, STATUS)
        if path == "/mock/reset":
            k = json.loads(self.body() or b"{}")
            with LOCK:
                STATUS.update(fetches={}, lists=0, negotiations=0)
                if "without_list" in k:
                    ARGS.without_list = bool(k["without_list"])
            return self.json(200, STATUS)
        m = re.fullmatch(r"/api/v2/files/([^/]+)/subtitles", path)
        if m and self.command in ("GET", "HEAD"):
            with LOCK:
                STATUS["lists"] += 1
            if ARGS.without_list:
                return self.respond(404, json.dumps({"type": "about:blank", "title": "Not Found", "status": 404,
                                                     "code": "not_found", "detail": "Unknown path",
                                                     "detail_code": "path_unknown"}).encode(), "application/problem+json")
            status, listing = self.json_from_target()
            if status != 200:
                return self.json(status, listing or {})
            listing["items"] = [e for e in listing.get("items", []) if e.get("track", 0) < 10001] + FILES
            return self.json(200, listing)
        m = re.fullmatch(r"/api/v2/files/([^/]+)/subtitles/(\d+)", path)
        if m and int(m.group(2)) >= 10001 and self.command in ("GET", "HEAD"):
            d = next((x for x in FILES if x["track"] == int(m.group(2))), None)
            if d is None:
                return self.problem(404, "not_found", "Subtitle track %s does not exist." % m.group(2),
                                    "subtitle_track_unknown", {"track": int(m.group(2)), "file_id": m.group(1)})
            f = (query.get("format") or [None])[0] or ("webvtt" if "webvtt" in d["offered"] else "raw")
            if f not in d["offered"]:
                return self.problem(406, "format_not_available", "Track %d does not offer %s." % (d["track"], f))
            with LOCK:
                k = "%d %s" % (d["track"], f)
                STATUS["fetches"][k] = STATUS["fetches"].get(k, 0) + 1
            if f == "webvtt":
                return self.respond(200, webvtt(d).encode(), "text/vtt; charset=utf-8")
            content_type = {"srt": "application/x-subrip", "ass": "text/x-ssa", "webvtt": "text/vtt"}[d["format"]]
            return self.respond(200, raw(d).encode(), content_type + "; charset=utf-8")
        if path == "/api/v2/playback/negotiate" and self.command == "POST":
            k = self.body()
            request = json.loads(k or b"{}")
            supported = set((request.get("capabilities") or {}).get("subtitles") or [])
            status, a = self.json_from_target(k)
            with LOCK:
                STATUS["negotiations"] += 1
            if status == 200:
                for offer in a.get("offers", []):
                    subs = [x for x in offer.get("subtitles", []) if x.get("track", 0) < 10001]
                    for d in FILES:
                        mode = "webvtt" if "webvtt" in supported else "file" if d["format"] in supported else None
                        if mode:
                            e = {"track": d["track"], "language": d["language"], "mode": mode, "file": d["file"]}
                            if d["forced"]:
                                e["forced"] = True
                            if d["sdh"]:
                                e["sdh"] = True
                            subs.append(e)
                    offer["subtitles"] = subs
            return self.json(status, a)
        return self.pass_through(self.body())

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.handle_request()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8786)
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--without-list", action="store_true", help="GET /files/{id}/subtitles 404 (only the offer)")
    ARGS = p.parse_args()
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Forward)
    print("Subtitle files mock: http://127.0.0.1:%d -> %s" % (ARGS.port, ARGS.target), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
