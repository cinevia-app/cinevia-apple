#!/usr/bin/env python3
"""Mock in front of the demo server: a server with companion audio (task Engine 54, server 70), as long as the example
server cannot do it yet.

Passes everything on to the demo server. On negotiate it appends a companion audio track to every range offer of the
title (default tit-2001), the way the server delivers it according to docs/server.md (section companion audio):

    {"track": 20001, "codec": "eac3", "language": "ger", "file_id": "dat-companion-audio",
     "url": "/api/v2/files/dat-companion-audio/stream?access=mock"}

but only if the app reports `capabilities.audio_limited` (mode `on`) or always (mode `always`). The mock computes the
audio file once at startup with ffmpeg from the AC-3 track (ger, 5.1) of the demo film: E-AC-3 640 kbit/s, CodecDelay
set to 0 like on the server.
`GET /api/v2/files/dat-companion-audio/stream` serves it with range.

Switch the mode with `POST /mock/mode {"mode": …}`:
- `on` (default): companion audio only for clients with `audio_limited`
- `always`: companion audio for every client
- `off`: answers of the demo server unchanged
- `broken`: companion audio in the offer, but the audio file answers every chunk above `--broken-from` bytes (default
  4096) with 503: the engine still recognizes the file, but then reads nothing (audio file not reachable)
`GET /mock/status`: mode and counters (negotiations, with_restriction, companion_audio_offered, stream_requests);
`POST /mock/reset`.

Usage:
    scripts/demo-server.sh --background
    scripts/companion-audio-mock.py [--port 8790] [--target http://127.0.0.1:8799] [--title tit-2001] &
    App: -server http://127.0.0.1:8790 -server-token demo
    UI test: TEST_RUNNER_CINEVIA_COMPANION_AUDIO=http://127.0.0.1:8790 … -only-testing:Cinevia-tvOS-UITests/CompanionAudioRunTests

Never against the Pi.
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

LOCK = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
MODES = ("on", "always", "off", "broken")
STATUS = {"mode": "on", "negotiations": 0, "with_restriction": 0, "companion_audio_offered": 0, "stream_requests": 0,
          "stream_bytes": 0, "restriction": None}
FILE_ID = "dat-companion-audio"
AUDIO_FILE = None


def make_audio_file(folder, medium):
    target = os.path.join(folder, "companion-audio-mock.eac3.mka")
    if os.path.exists(target) and os.path.getmtime(target) >= os.path.getmtime(medium) and b"\x56\xaa" not in open(target, "rb").read(1 << 16):
        return target
    os.makedirs(folder, exist_ok=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", medium, "-map", "0:a:0", "-c:a", "eac3", "-b:a", "640k",
                    "-metadata:s:a:0", "language=ger", "-metadata:s:a:0", "title=German (companion audio E-AC-3)", target],
                   check=True)
    # Like the server (docs/server.md, companion audio): no CodecDelay, first block = first audible sample. ffmpeg writes
    # 5.333 ms; the value is set to 0 in the file (same length). The block times stay, so the audio lines up like the AC-3
    # track of the demo film, whose CodecDelay the engine does not subtract (as before for main files).
    b = bytearray(open(target, "rb").read())
    i = b.find(b"\x56\xaa", 0, 1 << 16)
    if i >= 0 and b[i + 2] & 0x80:
        length = b[i + 2] & 0x7F
        b[i + 3:i + 3 + length] = bytes(length)
        open(target, "wb").write(bytes(b))
    return target


def companion_track():
    return {"track": 20001, "codec": "eac3", "language": ARGS.language, "file_id": FILE_ID,
            "url": "/api/v2/files/%s/stream?access=mock" % FILE_ID}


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
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def json(self, status, obj):
        self.respond(status, json.dumps(obj, ensure_ascii=False).encode())

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else None

    def mock(self, path):
        if path == "/mock/status":
            with LOCK:
                return self.json(200, dict(STATUS))
        if path == "/mock/reset" and self.command == "POST":
            with LOCK:
                for k in ("negotiations", "with_restriction", "companion_audio_offered", "stream_requests", "stream_bytes"):
                    STATUS[k] = 0
                STATUS["restriction"] = None
            return self.json(200, {"ok": True})
        if path == "/mock/mode" and self.command == "POST":
            m = (json.loads(self.body() or b"{}") or {}).get("mode")
            if m not in MODES:
                return self.json(400, {"error": "mode: " + ", ".join(MODES)})
            with LOCK:
                STATUS["mode"] = m
            return self.json(200, {"mode": m})
        return self.json(404, {"error": "unknown"})

    def negotiate(self):
        k = self.body() or b"{}"
        try:
            request = json.loads(k)
        except ValueError:
            request = {}
        restriction = (request.get("capabilities") or {}).get("audio_limited")
        c, r = self.target("POST", self.path, k)
        data = r.read()
        c.close()
        with LOCK:
            STATUS["negotiations"] += 1
            if restriction:
                STATUS["with_restriction"] += 1
                STATUS["restriction"] = restriction
            mode = STATUS["mode"]
        if r.status != 200 or mode == "off" or request.get("title_id") != ARGS.title:
            return self.respond(r.status, data, r.getheader("Content-Type") or "application/json")
        if mode == "on" and not restriction:
            return self.respond(r.status, data, r.getheader("Content-Type") or "application/json")
        a = json.loads(data)
        n = 0
        for offer in a.get("offers") or []:
            if offer.get("protocol") != "range":
                continue
            audio = offer.get("audio") or []
            if not any(t.get("file_id") == FILE_ID for t in audio):
                audio.append(companion_track())
                n += 1
            offer["audio"] = audio
        with LOCK:
            STATUS["companion_audio_offered"] += n
        self.json(200, a)

    def audio_file(self):
        size = os.path.getsize(AUDIO_FILE)
        start, end = 0, size - 1
        rng = self.headers.get("Range")
        if rng:
            m = re.fullmatch(r"bytes=(\d*)-(\d*)", rng.strip())
            if not m:
                return self.respond(416, b"", headers={"Content-Range": "bytes */%d" % size})
            if m.group(1):
                start = int(m.group(1))
                if m.group(2):
                    end = min(int(m.group(2)), size - 1)
            elif m.group(2):
                start = max(0, size - int(m.group(2)))
        with LOCK:
            STATUS["stream_requests"] += 1
            broken = STATUS["mode"] == "broken"
        # Broken: the head (first bytes for detection) works, every larger chunk does not (the engine reads in blocks)
        if broken and end - start + 1 > ARGS.broken_from:
            return self.json(503, {"code": "not_available", "detail": "Mock: audio file broken on purpose"})
        with open(AUDIO_FILE, "rb") as f:
            f.seek(start)
            data = f.read(end - start + 1) if self.command != "HEAD" else b""
        with LOCK:
            STATUS["stream_bytes"] += len(data)
        headers = {"Accept-Ranges": "bytes"}
        status = 200
        if rng:
            status = 206
            headers["Content-Range"] = "bytes %d-%d/%d" % (start, end, size)
        self.send_response(status)
        self.send_header("Content-Type", "audio/x-matroska")
        self.send_header("Content-Length", str(end - start + 1))
        for k2, v in headers.items():
            self.send_header(k2, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def handle_request(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith("/mock/"):
            return self.mock(path)
        if self.command == "POST" and path == "/api/v2/playback/negotiate":
            return self.negotiate()
        if self.command in ("GET", "HEAD") and path == "/api/v2/files/%s/stream" % FILE_ID:
            return self.audio_file()
        body = self.body()
        c, r = self.target(self.command, self.path, body)
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() not in HOP:
                self.send_header(k, v)
        content_length = r.getheader("Content-Length")
        if r.status in (204, 304) or self.command == "HEAD":
            if content_length is None:
                self.send_header("Content-Length", "0")
            self.end_headers()
            r.read()
            c.close()
            return
        if content_length is None:
            data = r.read()
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        else:
            self.end_headers()
            while True:
                chunk = r.read(1 << 16)
                if not chunk:
                    break
                self.wfile.write(chunk)
        c.close()

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = handle_request


def main():
    global ARGS, AUDIO_FILE
    p = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    p.add_argument("--port", type=int, default=8790)
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--title", default="tit-2001")
    p.add_argument("--language", default="ger")
    p.add_argument("--medium", default=os.path.join(os.path.dirname(__file__), "..", "build", "demo", "test_media",
                                                     "h264-1080p23976-sdr.mkv"))
    p.add_argument("--broken-from", type=int, default=4096,
                   help="in mode broken, the audio file answers chunks above this many bytes with 503")
    p.add_argument("--mode", default="on", choices=MODES)
    ARGS = p.parse_args()
    STATUS["mode"] = ARGS.mode
    AUDIO_FILE = make_audio_file(os.path.join(os.path.dirname(os.path.abspath(ARGS.medium)), "..", "companion-audio"),
                                 os.path.abspath(ARGS.medium))
    print("Companion audio mock on http://%s:%d -> %s, audio file %s (%d bytes)" % (
        ARGS.host, ARGS.port, ARGS.target, AUDIO_FILE, os.path.getsize(AUDIO_FILE)), flush=True)
    ThreadingHTTPServer((ARGS.host, ARGS.port), Forward).serve_forever()


if __name__ == "__main__":
    main()
