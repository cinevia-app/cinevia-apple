#!/usr/bin/env python3
"""Mock "server gone/back": passes everything on to the demo server (or another mock) and can close and reopen its port,
like a restart of the server (task Engine 12, item 1).

The app talks to --port (default 8790); the mock is controlled through --control (default 8791), which stays open:

    POST /gone              port closed: running connections (a stream too) break off, new ones are refused
    POST /gone?kind=reset   port stays open, every request is closed without an answer, counted and recorded in the
                            history with status 0 (to count probes)
    POST /back              port open again
    GET  /status            up, kind, since, requests (per pattern), dropped_connections (kind=reset), history (last 200)
    POST /reset             clear counters and history
    POST /move?file=dat-2001&seconds=8&then=continue|gone
                            file in motion (task Engine 26, item 2; server from 1f8de26): for `seconds`, stream, chapters,
                            subtitles, disc image content and HLS of this file answer `503 file_moving` with
                            `Retry-After` (remaining time + 1 s) and `detail_values` {file_id, seconds}; what is already
                            running reads to the end (like the server through the open descriptor). Afterwards the same id
                            delivers again (`continue`) or `404 file_missing` follows (`gone`, until /move/end).
                            `header=no` leaves out `Retry-After` (then `detail_values.seconds` applies).
    POST /move/end          end the motion: all files deliver again

With --health yes it answers `GET /api/v2/health` itself (200, like a server from 0.2.0), with no it answers 404 (like an
older server; then `GET /server` also names protocol 1.0.0-draft.1); without the option that goes to the target too
(the demo server knows the endpoint from submodule fe2d144). The app's watchdog probes with it; the history shows which
path it takes (task Engine 13, item 2).

With --long-file <mkv> it serves the stream of --long-for (default dat-2001) from this file (range), for example
TestData/long_h264_aac.mkv (4 minutes, scripts/test-files.sh): the demo media are only 10 s long. --throttle KBIT
limits this stream (like a network) so the engine does not read everything ahead.

The history lists time, method, path and status per request; `PUT /progress/...` shows whether the app reports
afterwards when the server is back. No TLS (like the demo server).

Usage:
    scripts/demo-server.sh --background
    scripts/connection-mock.py [--port 8790] [--control 8791] [--target http://127.0.0.1:8799]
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
LOCK = threading.Lock()
ARGS = None
STATE = {"up": True, "kind": None, "since": time.time(), "dropped_connections": 0}
REQUESTS = {}
HISTORY = []
OPEN = set()        # sockets of the running connections to the app
MOTION = {}         # file -> {"until": time, "then": "continue"|"gone", "header": bool, "responses": n, "gone": n}
MOVED = re.compile(r"/api/v2/files/([^/]+)/(stream|chapters|subtitles|content|hls)(/|$)")
SERVER = {"s": None}


def pattern(path):
    parts = []
    for t in path.split("?")[0].split("/"):
        parts.append("{id}" if re.fullmatch(r"[a-z]{2,4}-[A-Za-z0-9_.-]+", t) else t)
    return "/".join(parts)


def record(method, path, status, token=False):
    m = "%s %s" % (method, pattern(path))
    with LOCK:
        REQUESTS[m] = REQUESTS.get(m, 0) + 1
        HISTORY.append({"time": round(time.time(), 3), "method": method, "path": path, "status": status, "token": token})
        del HISTORY[:-200]


class Forward(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def setup(self):
        super().setup()
        with LOCK:
            OPEN.add(self.connection)

    def finish(self):
        with LOCK:
            OPEN.discard(self.connection)
        try:
            super().finish()
        except OSError:
            pass

    def handle_request(self):
        with LOCK:
            gone = not STATE["up"]
            if gone and STATE["kind"] == "reset":
                STATE["dropped_connections"] += 1
        if gone:
            # kind=reset: still read the request (history with status 0), then close without an answer
            record(self.command, self.path, 0, token=bool(self.headers.get("Authorization")))
            close_socket(self.connection)
            self.close_connection = True
            return
        if ARGS.health and urllib.parse.urlsplit(self.path).path == "/api/v2/health":
            yes = ARGS.health == "yes"
            record(self.command, self.path, 200 if yes else 404)
            data = json.dumps({"status": "ok", "version": "0.2.0", "runtime_seconds": int(time.time() - STATE["since"]),
                               "catalog_ready": True} if yes else
                              {"code": "not_found", "detail": "Unknown path", "detail_code": "path_unknown"}).encode()
            self.send_response(200 if yes else 404)
            self.send_header("Content-Type", "application/json" if yes else "application/problem+json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if self.motion():
            return
        if ARGS.long_file and self.command in ("GET", "HEAD") and \
                urllib.parse.urlsplit(self.path).path == "/api/v2/files/%s/stream" % ARGS.long_for:
            return self.send_file(ARGS.long_file)
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        u = urllib.parse.urlsplit(ARGS.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in self.headers.items() if k.lower() not in HOP}
        try:
            c.request(self.command, self.path, body=body, headers=h)
            r = c.getresponse()
        except OSError as e:
            record(self.command, self.path, 502)
            data = json.dumps({"code": "server_error", "detail": "Target not reachable: %s" % e}).encode()
            self.send_response(502)
            self.send_header("Content-Type", "application/problem+json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        record(self.command, self.path, r.status)
        if ARGS.health == "no" and self.command == "GET" and urllib.parse.urlsplit(self.path).path == "/api/v2/server" \
                and r.status == 200:
            # Fully an older server: GET /server also names a protocol without /health (otherwise the app infers the
            # path from the version and never probes /server)
            d = json.loads(r.read() or b"{}")
            d["protocol_version"] = "1.0.0-draft.1"
            d["protocol_versions"] = ["1.0.0-draft.1"]
            data = json.dumps(d).encode()
            c.close()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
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
                chunk = r.read(64 * 1024)
                if not chunk:
                    break
                with LOCK:
                    if not STATE["up"]:
                        raise ConnectionResetError("gone")
                if content_length is None:
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
                else:
                    self.wfile.write(chunk)
            if content_length is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True
        finally:
            c.close()

    def motion(self):
        """503 file_moving or 404 file_missing for a file in motion; False: carry on as normal"""
        m = MOVED.match(urllib.parse.urlsplit(self.path).path)
        if not m:
            return False
        file_id = m.group(1)
        with LOCK:
            b = MOTION.get(file_id)
            if not b:
                return False
            remaining = b["until"] - time.time()
            if remaining > 0:
                b["responses"] += 1
            elif b["then"] == "gone":
                b["gone"] += 1
            else:
                del MOTION[file_id]
                return False
            header = b["header"]
        if remaining > 0:
            sec = int(remaining) + 1
            status, o = 503, {"type": "about:blank", "title": "Service Unavailable", "status": 503, "code": "file_moving",
                              "detail": "File %s is no longer at its path; ingest will tell in %d s whether it was only moved." % (file_id, sec),
                              "detail_code": "file_moving", "detail_values": {"file_id": file_id, "seconds": sec}}
        else:
            sec = None
            status, o = 404, {"type": "about:blank", "title": "Not Found", "status": 404, "code": "not_found",
                              "detail": "File %s is gone." % file_id, "detail_code": "file_missing",
                              "detail_values": {"file_id": file_id}}
        record(self.command, self.path, status)
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        data = json.dumps(o).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/problem+json")
        if sec is not None and header:
            self.send_header("Retry-After", str(sec))
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)
        return True

    def send_file(self, path):
        """Local file with range (one span), throttled with --throttle"""
        size = os.path.getsize(path)
        first, last = 0, size - 1
        m = re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", "") or "")
        status = 200
        if m and (m.group(1) or m.group(2)):
            status = 206
            if m.group(1):
                first = int(m.group(1))
                last = min(int(m.group(2)), size - 1) if m.group(2) else size - 1
            else:
                first = max(0, size - int(m.group(2)))
        if first >= size:
            record(self.command, self.path, 416)
            self.send_response(416)
            self.send_header("Content-Range", "bytes */%d" % size)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        record(self.command, self.path, status)
        self.send_response(status)
        self.send_header("Content-Type", "video/x-matroska")
        self.send_header("Accept-Ranges", "bytes")
        if status == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (first, last, size))
        self.send_header("Content-Length", str(last - first + 1))
        self.end_headers()
        if self.command == "HEAD":
            return
        rate = ARGS.throttle * 1000 / 8 if ARGS.throttle else None
        start = time.time()
        sent = 0
        try:
            with open(path, "rb") as f:
                f.seek(first)
                remaining = last - first + 1
                while remaining > 0:
                    with LOCK:
                        if not STATE["up"]:
                            raise ConnectionResetError("gone")
                    chunk = f.read(min(64 * 1024, remaining))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
                    sent += len(chunk)
                    if rate:
                        ahead = sent / rate - (time.time() - start)
                        if ahead > 0:
                            time.sleep(ahead)
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.handle_request()


def close_socket(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    try:
        sock.close()
    except OSError:
        pass


def open_port():
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Forward)
    s.daemon_threads = True
    SERVER["s"] = s
    threading.Thread(target=s.serve_forever, daemon=True).start()


def close_port():
    s = SERVER["s"]
    SERVER["s"] = None
    if s:
        s.shutdown()
        s.server_close()
    with LOCK:
        open_sockets = list(OPEN)
    for c in open_sockets:
        close_socket(c)


class Control(BaseHTTPRequestHandler):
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

    def status(self):
        with LOCK:
            return {"up": STATE["up"], "kind": STATE["kind"], "since": STATE["since"],
                    "dropped_connections": STATE["dropped_connections"], "requests": dict(REQUESTS), "history": list(HISTORY),
                    "open": len(OPEN),
                    "motion": {d: {"remaining": round(max(0, b["until"] - time.time()), 1), "then": b["then"],
                                   "responses": b["responses"], "gone": b["gone"]} for d, b in MOTION.items()}}

    def do_GET(self):
        if urllib.parse.urlsplit(self.path).path == "/status":
            return self.json(200, self.status())
        self.json(404, {"error": "unknown"})

    def do_POST(self):
        u = urllib.parse.urlsplit(self.path)
        q = urllib.parse.parse_qs(u.query)
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        if u.path == "/gone":
            kind = q.get("kind", ["close"])[0]
            with LOCK:
                was_up = STATE["up"]
                STATE.update(up=False, kind=kind, since=time.time(), dropped_connections=0)
            if was_up and kind == "close":
                close_port()
            elif kind == "reset":
                if SERVER["s"] is None:
                    open_port()
                with LOCK:
                    open_sockets = list(OPEN)
                for c in open_sockets:
                    close_socket(c)
            print("CONNECTION-MOCK gone (%s)" % kind, flush=True)
            return self.json(200, self.status())
        if u.path == "/back":
            with LOCK:
                STATE.update(up=True, since=time.time())
            if SERVER["s"] is None:
                for _ in range(50):
                    try:
                        open_port()
                        break
                    except OSError:
                        time.sleep(0.1)
            print("CONNECTION-MOCK back", flush=True)
            return self.json(200, self.status())
        if u.path == "/move":
            file_id = q.get("file", [ARGS.long_for])[0]
            sec = float(q.get("seconds", ["8"])[0])
            then = q.get("then", ["continue"])[0]
            if then not in ("continue", "gone"):
                return self.json(400, {"error": "then: continue or gone"})
            with LOCK:
                MOTION[file_id] = {"until": time.time() + sec, "then": then, "header": q.get("header", ["yes"])[0] != "no",
                                   "responses": 0, "gone": 0}
            print("CONNECTION-MOCK move %s %.0f s, then %s" % (file_id, sec, then), flush=True)
            return self.json(200, self.status())
        if u.path == "/move/end":
            with LOCK:
                MOTION.clear()
            return self.json(200, self.status())
        if u.path == "/reset":
            with LOCK:
                REQUESTS.clear()
                HISTORY.clear()
                STATE["dropped_connections"] = 0
            return self.json(200, self.status())
        self.json(404, {"error": "unknown"})


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8790)
    p.add_argument("--control", type=int, default=8791)
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--long-file", help="local file for the stream of --long-for (range)")
    p.add_argument("--long-for", default="dat-2001")
    p.add_argument("--throttle", type=int, default=0, help="kbit/s for --long-file (0 = unthrottled)")
    p.add_argument("--health", choices=["yes", "no"], help="answer GET /health itself (yes: 200, no: 404)")
    ARGS = p.parse_args()
    open_port()
    st = ThreadingHTTPServer(("127.0.0.1", ARGS.control), Control)
    print("Connection mock: http://127.0.0.1:%d -> %s, control http://127.0.0.1:%d" % (ARGS.port, ARGS.target, ARGS.control),
          flush=True)
    st.serve_forever()


if __name__ == "__main__":
    main()
