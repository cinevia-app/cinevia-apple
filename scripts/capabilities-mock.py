#!/usr/bin/env python3
"""Mock in front of the demo server: older and foreign servers for the app's capabilities (task Engine 23, item 3).

The app offers newer operations (findings, update, sources at runtime) only if the server supports them
(App/Shared/ServerCapabilities.swift). The mock plays different servers and counts whether the app asks anyway.
Everything else goes on to the demo server. Switch the kind with `POST /mock/mode {"mode": …}`:

- `reference`: like the demo server (`mcp-example-server` 0.3.0, without a list): everything present.
- `old`: `software` `cinevia-server` 0.2.0, without a list; the newer routes answer 404 `path_unknown`.
- `foreign`: `software` `other-server` 2.1, without a list; the newer routes 404 without a body.
- `lie`: `cinevia-server` 0.3.0 (the app offers everything), but the newer routes 404 `path_unknown`.
- `list`: `extensions` with the names from --list (default `findings`); only these routes go through, the others 404.
  With `"field": true` the list is in the field `capabilities` instead of `extensions`.
- `pi`: like the Pi at server state 7b67be9: `cinevia-server` 0.3.0 with the twelve names in `extensions` (three old,
  nine since 0.2.0), everything present; `GET /settings` names `backup_restored` (Pi after `--restore`).
- `passthrough`: the demo server's self-description unchanged (example server from 7b67be9: seven names).
Since 7b67be9 the demo server names extensions itself; `reference`, `old`, `foreign`, `lie` and `list` take them out so
they keep playing servers without a list (or with exactly the list).

Newer routes: `GET /sources/{id}/findings` (findings), `/update…` (update), `POST /sources` and `DELETE /sources/{id}`
(sources_runtime). `GET /mock/status`: kind and requests per capability (let through and rejected); `POST /mock/reset`
resets the counters.

Usage:
    scripts/demo-server.sh --background
    scripts/capabilities-mock.py [--port 8789] [--target http://127.0.0.1:8799] &
    App: -server http://127.0.0.1:8789 -server-token demo; check: scripts/capabilities-check.py

Never against the Pi.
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
NAMES = ("findings", "update", "sources_runtime")
# Added since 0.2.0 (server session 38, protocol extension list); the Pi also names the three old ones
NEW_NAMES = ("findings", "update", "sources_runtime", "setup", "angle", "match_reason", "health", "metrics",
             "pairing_waiting")
PI_NAMES = ["hls_remux", "disc_image_content", "subtitle_images"] + list(NEW_NAMES)
RESTORED = {"snapshot": "2026-11-10T02:30:04Z", "at": "2026-11-10T19:12:40Z", "version": "0.3.0"}
MODES = ("reference", "old", "foreign", "lie", "list", "pi", "passthrough")
STATUS = {"mode": "reference", "list": ["findings"], "field": False, "requests": {}, "rejected": {}}


def capability(method, path):
    """Which newer operation the request is (or None)"""
    p = urllib.parse.urlsplit(path).path
    if not p.startswith("/api/v2/"):
        return None
    p = p[len("/api/v2"):]
    if re.fullmatch(r"/sources/[^/]+/findings", p):
        return "findings"
    if p == "/update" or p.startswith("/update/"):
        return "update"
    if (method == "POST" and p == "/sources") or (method == "DELETE" and re.fullmatch(r"/sources/[^/]+", p)):
        return "sources_runtime"
    return None


def allowed(name):
    m = STATUS["mode"]
    if m in ("reference", "pi", "passthrough"):
        return True
    if m == "list":
        return name in STATUS["list"]
    return False


class Forward(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def target(self, method, path, body=None):
        u = urllib.parse.urlsplit(ARGS.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        c.request(method, path, body=body, headers=h)
        return c, c.getresponse()

    def respond(self, status, data=b"", content_type="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def json(self, status, obj):
        self.respond(status, json.dumps(obj, ensure_ascii=False).encode())

    def unknown(self):
        """404 like a server that does not know the route"""
        if STATUS["mode"] == "foreign":
            return self.respond(404, b"", "text/plain")
        path = urllib.parse.urlsplit(self.path).path
        p = {"type": "about:blank", "title": "Not Found", "status": 404, "code": "not_found",
             "detail": "Path %s does not exist." % path, "detail_code": "path_unknown", "detail_values": {"path": path}}
        self.respond(404, json.dumps(p, ensure_ascii=False).encode(), "application/problem+json")

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else None

    def server_info(self):
        c, r = self.target("GET", self.path)
        data = r.read()
        c.close()
        if r.status != 200:
            return self.respond(r.status, data)
        a = json.loads(data)
        with LOCK:
            m = STATUS["mode"]
            if m == "passthrough":
                return self.json(200, a)
            if m == "pi":
                a["software"] = {"name": "cinevia-server", "version": "0.3.0"}
                a["extensions"] = list(PI_NAMES)
                return self.json(200, a)
            a["extensions"] = [e for e in (a.get("extensions") or []) if e not in NEW_NAMES]
            if m == "old":
                a["software"] = {"name": "cinevia-server", "version": "0.2.0"}
            elif m == "foreign":
                a["software"] = {"name": "other-server", "version": "2.1"}
            elif m == "lie":
                a["software"] = {"name": "cinevia-server", "version": "0.3.0"}
            elif m == "list":
                if STATUS["field"]:
                    a["capabilities"] = list(STATUS["list"])
                else:
                    a["extensions"] = list(a.get("extensions") or []) + list(STATUS["list"])
        self.json(200, a)

    def pi_settings(self):
        c, r = self.target("GET", self.path)
        data = r.read()
        c.close()
        # The demo server does not know /settings everywhere: then a small answer like from the Pi
        e = json.loads(data) if r.status == 200 else {
            "conversion_order": "continue_watching", "backup_daily": "03:30",
            "last_backup": "2026-11-11T03:30:02+01:00 2026-11-11_0330", "next_backup": "2026-11-12T03:30:00+01:00",
            "origin": {"backup_daily": "configuration", "conversion_order": "standard"}}
        e["backup_restored"] = dict(RESTORED)
        self.json(200, e)

    def handle_request(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith("/mock/"):
            return self.mock(path)
        if self.command == "GET" and path == "/api/v2/server":
            return self.server_info()
        if self.command == "GET" and path == "/api/v2/settings" and STATUS["mode"] == "pi":
            return self.pi_settings()
        name = capability(self.command, self.path)
        body = self.body()
        if name:
            with LOCK:
                ok = allowed(name)
                counter = STATUS["requests"] if ok else STATUS["rejected"]
                counter[name] = counter.get(name, 0) + 1
            if not ok:
                return self.unknown()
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
            return c.close()
        if content_length is None:
            self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            # Piece by piece (event stream /events, streams)
            while True:
                chunk = r.read1(256 * 1024) if content_length is None else r.read(256 * 1024)
                if not chunk:
                    break
                self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk) if content_length is None else chunk)
                self.wfile.flush()
            if content_length is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def mock(self, path):
        k = self.body()
        if path == "/mock/status":
            with LOCK:
                return self.json(200, STATUS)
        if path == "/mock/reset" and self.command == "POST":
            with LOCK:
                STATUS["requests"], STATUS["rejected"] = {}, {}
                return self.json(200, STATUS)
        if path == "/mock/mode" and self.command == "POST":
            w = json.loads(k or b"{}")
            if w.get("mode") not in MODES:
                return self.json(400, {"error": "mode: " + ", ".join(MODES)})
            with LOCK:
                STATUS["mode"] = w["mode"]
                STATUS["list"] = [n for n in w.get("list", ARGS.list.split(",")) if n]
                STATUS["field"] = bool(w.get("field"))
                STATUS["requests"], STATUS["rejected"] = {}, {}
                return self.json(200, STATUS)
        self.json(404, {"error": "unknown"})

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = handle_request


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8789)
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--list", default="findings", help="names for the kind list (comma-separated), from " + ", ".join(NAMES))
    ARGS = p.parse_args()
    STATUS["list"] = [n for n in ARGS.list.split(",") if n]
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Forward)
    print("Capabilities mock on http://127.0.0.1:%d in front of %s" % (ARGS.port, ARGS.target), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
