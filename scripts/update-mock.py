#!/usr/bin/env python3
"""Mock in front of the demo server: self-update of the server (server session 32, submodule e460019).

The example server has no update channel (`GET /update` reports `state none`, install 409). The mock plays a server
with a channel and passes everything else on to the demo server:

- `GET /server` and `GET /health`: `update_available` with the offered version (--new, default 0.3.1) as long as it is
  not installed; with --setup-open `setup: open`.
- `GET /update` (permission manage; --without-manage: `GET /me` without manage and 403 here): channel, last checked,
  `available` (version, date, hint), `state`, `mode` (--mode, default automatic).
- `POST /update/check`: sets `last_checked` to now.
- `POST /update/install` (`{"version": …}`): another version 409 `no_update`, during a run 409 `update_running`;
  otherwise 202 `running`, then per --step seconds: load 0/40/80 %, check, install, restart. On restart the mock accepts
  no connection for --restart seconds (port closed), afterwards it reports the new version in `GET /server` and
  `state done`. With --error signature_wrong the run ends after loading with `failed` and this `reason`.
- Consideration for viewers (server session 42, extension `restart_announcement`): `POST /mock/stream?running=yes|no`
  tells the mock whether a stream is running. If one is running and `despite_stream` is missing, the run waits after
  the check (`step: wait`, `waiting_until`, --wait seconds instead of 10 minutes) and then ends with `failed`,
  `reason: stream_running`; every further attempt without `despite_stream` gets `409 stream_running` at once while the
  stream is running. Before every restart `step: announcement` with `restart_at` and the event
  `server.restart_announced` (`{seconds, scheduled_at, reason, version}`, --announce seconds) to every stream
  `GET /events` (also right after opening, with the remaining time); with --cancel, `server.restart_canceled` and
  `failed` follow instead of the restart. The mock answers `GET /events` itself (only `server.` events and keep-alive
  comments); on restart it closes all open connections (stream, event stream), like a real restart.
- `GET /mock/status`: state and counters; `POST /mock/reset` back to the old version.

Usage:
    scripts/demo-server.sh --background
    scripts/update-mock.py [--port 8791] [--target http://127.0.0.1:8799] [--step 1.5] [--restart 4]
    App: -server http://127.0.0.1:8791 -server-token demo

Never against the Pi: there the real server updates itself.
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

LOCK = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
STATUS = {"version": None, "installed": False, "run": None, "last_checked": None, "requests": 0, "installs": 0,
          "restarts": 0, "stream": False, "waited": False, "announcements": 0, "cancellations": 0, "event_streams": 0,
          "despite": 0, "rejected_stream": 0}
SERVER = None
OPEN = set()         # sockets of the running connections (closed on restart)
STREAMS = []         # one list of pending events per event stream
ANNOUNCEMENT = {"at": None, "version": None}
EVENT_ID = [0]


def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def event(kind, data):
    """One event to all open streams (LOCK held)"""
    EVENT_ID[0] += 1
    e = {"id": str(EVENT_ID[0]), "type": kind, "time": now(), "data": data}
    for q in STREAMS:
        q.append(e)
    return e


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def update_state():
    """State like GET /update; advances the run by the clock"""
    s = STATUS
    a = {"version": s["version"], "channel": "https://example.invalid/releases.json", "last_checked": s["last_checked"],
         "mode": ARGS.mode, "state": "none"}
    if not s["installed"]:
        a["available"] = {"version": ARGS.new, "date": "2026-11-10", "hint": "Fixes ingesting large disc images."}
        a["state"] = "available"
    run = s["run"]
    if run:
        if run.get("end") == "failed":
            a.update(state="failed", reason=run["reason"], detail="Mock: %s" % run["reason"])
        elif run.get("end") == "done":
            a.update(state="done")
            a.pop("available", None)
        else:
            a.update(state="running", step=run["step"])
            for k in ("percent", "waiting_until", "restart_at"):
                if run.get(k) is not None:
                    a[k] = run[k]
    return a


def close_socket(sock):
    try:
        sock.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    try:
        sock.close()
    except OSError:
        pass


def restart(run):
    """Port closed, all connections closed, wait, port open again (like the restart through systemd)"""
    with LOCK:
        STATUS["restarts"] += 1
        open_sockets = list(OPEN)
    old = SERVER
    old.shutdown()
    old.server_close()
    for c in open_sockets:
        close_socket(c)
    time.sleep(ARGS.restart)
    with LOCK:
        STATUS["version"] = ARGS.new
        STATUS["installed"] = True
        run["end"] = "done"
    start()


def perform_run(run):
    """The run: load, check, [wait], announcement, install, restart"""
    def set_step(**k):
        with LOCK:
            for n in ("percent", "waiting_until", "restart_at"):
                run[n] = None
            run.update(k)

    def fail(reason):
        with LOCK:
            run.update(end="failed", reason=reason)

    S = ARGS.step
    for p in (0, 40, 80):
        set_step(step="load", percent=p)
        time.sleep(S)
    if ARGS.error:
        return fail(ARGS.error)
    set_step(step="check")
    time.sleep(S)
    with_restart = ARGS.mode != "manual"
    with LOCK:
        stream = STATUS["stream"]
    if with_restart and stream and not run["despite"]:
        until = time.time() + ARGS.wait
        set_step(step="wait", waiting_until=iso(until))
        while time.time() < until:
            with LOCK:
                if not STATUS["stream"]:
                    break
            time.sleep(0.2)
        with LOCK:
            still = STATUS["stream"]
            if still:
                STATUS["waited"] = True
        if still:
            return fail("stream_running")
    if with_restart and ARGS.announce > 0:
        at = time.time() + ARGS.announce
        set_step(step="announcement", restart_at=iso(at))
        with LOCK:
            ANNOUNCEMENT.update(at=at, version=run["version"])
            STATUS["announcements"] += 1
            event("server.restart_announced", {"seconds": int(round(ARGS.announce)), "scheduled_at": iso(at),
                                               "reason": "update", "version": run["version"]})
        print("UPDATE-MOCK restart announced in %.0f s" % ARGS.announce, flush=True)
        while time.time() < at:
            if ARGS.cancel and time.time() > at - ARGS.announce / 2:
                with LOCK:
                    ANNOUNCEMENT.update(at=None)
                    STATUS["cancellations"] += 1
                    event("server.restart_canceled", {"reason": "install_failed"})
                print("UPDATE-MOCK restart canceled", flush=True)
                return fail("install_failed")
            time.sleep(0.1)
    set_step(step="install")
    time.sleep(S)
    set_step(step="restart")
    with LOCK:
        ANNOUNCEMENT.update(at=None)
    if with_restart:
        restart(run)
    else:
        with LOCK:
            run["end"] = "done"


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

    def events(self):
        """GET /events: only the mock's server. events; whoever opens during an announcement gets it at once"""
        q = []
        with LOCK:
            STATUS["event_streams"] += 1
            STREAMS.append(q)
            if ANNOUNCEMENT["at"] and ANNOUNCEMENT["at"] > time.time():
                EVENT_ID[0] += 1
                q.append({"id": str(EVENT_ID[0]), "type": "server.restart_announced", "time": now(),
                          "data": {"seconds": int(round(ANNOUNCEMENT["at"] - time.time())), "scheduled_at": iso(ANNOUNCEMENT["at"]),
                                   "reason": "update", "version": ANNOUNCEMENT["version"]}})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        try:
            self.wfile.write(b": alive\n\n")
            self.wfile.flush()
            last = time.time()
            while True:
                with LOCK:
                    out = list(q)
                    del q[:]
                for e in out:
                    self.wfile.write(("id: %s\nevent: %s\ndata: %s\n\n" % (e["id"], e["type"], json.dumps(e))).encode())
                    self.wfile.flush()
                if time.time() - last > 10:
                    self.wfile.write(b": alive\n\n")
                    self.wfile.flush()
                    last = time.time()
                time.sleep(0.1)
        except (BrokenPipeError, ConnectionResetError, OSError, ValueError):
            pass
        finally:
            with LOCK:
                if q in STREAMS:
                    STREAMS.remove(q)

    def target(self, method, path, body=None, headers=None):
        u = urllib.parse.urlsplit(ARGS.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (headers if headers is not None else self.headers).items() if k.lower() not in HOP}
        c.request(method, path, body=body, headers=h)
        return c, c.getresponse()

    def respond(self, status, data=b"", content_type="application/json", headers=None):
        self.send_response(status)
        if data or status != 204:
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

    def pass_through(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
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
                self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk) if content_length is None else chunk)
            if content_length is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError, OSError):
            self.close_connection = True
        finally:
            c.close()

    def json_from_target(self, path):
        c, r = self.target("GET", path, headers={"Authorization": self.headers.get("Authorization", "")})
        data = r.read()
        c.close()
        return r.status, (json.loads(data) if data else None)

    def may_manage(self):
        """Signed in and with manage? Otherwise an answer is sent and False returned"""
        status, d = self.json_from_target("/api/v2/me")
        if status == 401:
            self.problem(401, "not_authenticated", "Not signed in.")
            return False
        if ARGS.without_manage or "manage" not in ((d or {}).get("permissions") or []):
            self.problem(403, "permission_missing", "The permission manage is missing.", values={"permission": "manage"})
            return False
        return True

    def handle_request(self):
        path = urllib.parse.urlsplit(self.path).path
        with LOCK:
            STATUS["requests"] += 1
        if path == "/mock/status":
            with LOCK:
                return self.json(200, dict(STATUS, update=update_state()))
        if path == "/mock/reset" and self.command == "POST":
            with LOCK:
                STATUS.update(version=ARGS.old, installed=False, run=None, last_checked=None, installs=0, stream=False,
                              waited=False, announcements=0, cancellations=0, despite=0, rejected_stream=0, restarts=0)
                ANNOUNCEMENT.update(at=None)
            return self.json(200, {"ok": True})
        if path == "/mock/stream" and self.command == "POST":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            with LOCK:
                STATUS["stream"] = q.get("running", ["yes"])[0] == "yes"
                if not STATUS["stream"]:
                    STATUS["waited"] = False
                return self.json(200, {"stream": STATUS["stream"]})
        if path == "/api/v2/events" and self.command == "GET":
            return self.events()
        if path in ("/api/v2/server", "/api/v2/health") and self.command == "GET":
            status, d = self.json_from_target(self.path)
            if status == 200 and isinstance(d, dict):
                with LOCK:
                    if not STATUS["installed"]:
                        d["update_available"] = ARGS.new
                    if path == "/api/v2/server":
                        if isinstance(d.get("load"), dict):
                            d["load"]["stream_running"] = STATUS["stream"]
                        if ARGS.without_announcement:
                            d["extensions"] = [x for x in d.get("extensions", []) if x != "restart_announcement"]
                        elif "restart_announcement" not in d.get("extensions", []):
                            d.setdefault("extensions", []).append("restart_announcement")
                    if path == "/api/v2/server" and isinstance(d.get("software"), dict):
                        d["software"]["version"] = STATUS["version"]
                    if path == "/api/v2/health":
                        d["version"] = STATUS["version"]
                    if ARGS.setup_open:
                        d["setup"] = "open"
            return self.json(status, d)
        if path == "/api/v2/me" and self.command == "GET" and ARGS.without_manage:
            status, d = self.json_from_target(self.path)
            if status == 200:
                d["permissions"] = [r for r in d.get("permissions", []) if r != "manage"]
            return self.json(status, d)
        if path == "/api/v2/update" and self.command == "GET":
            if not self.may_manage():
                return
            with LOCK:
                return self.json(200, update_state())
        if path == "/api/v2/update/check" and self.command == "POST":
            if not self.may_manage():
                return
            with LOCK:
                STATUS["last_checked"] = now()
                return self.json(200, update_state())
        if path == "/api/v2/update/install" and self.command == "POST":
            length = int(self.headers.get("Content-Length") or 0)
            k = json.loads(self.rfile.read(length) or b"{}") if length else {}
            if not self.may_manage():
                return
            with LOCK:
                a = update_state()
                if a["state"] == "running":
                    return self.problem(409, "update_running", "An update is already running (%s)." % a.get("step"),
                                        values={"step": a.get("step")})
                v = k.get("version") or ARGS.new
                if STATUS["installed"] or v != ARGS.new:
                    return self.problem(409, "no_update", "Version %s is not offered in the update channel." % v,
                                        values={"version": v})
                despite = k.get("despite_stream")
                if despite is not None and not isinstance(despite, bool):
                    return self.problem(400, "invalid_request", "despite_stream as a boolean")
                if STATUS["stream"] and STATUS["waited"] and not despite and ARGS.mode != "manual":
                    STATUS["rejected_stream"] += 1
                    return self.problem(409, "stream_running", "A stream is still running, and the server has already waited 10 minutes. "
                                        "Try again later or install with despite_stream (viewers will be notified of the restart).",
                                        values={"minutes": 10})
                run = {"start": time.time(), "version": v, "despite": bool(despite), "step": "load", "percent": 0}
                STATUS["run"] = run
                STATUS["installs"] += 1
                if despite:
                    STATUS["despite"] += 1
                a = update_state()
            threading.Thread(target=perform_run, args=(run,), daemon=True).start()
            return self.json(202, a)
        return self.pass_through()

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.handle_request()


def start():
    global SERVER
    ThreadingHTTPServer.allow_reuse_address = True
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Forward)
    s.daemon_threads = True
    SERVER = s
    threading.Thread(target=s.serve_forever, daemon=True).start()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8791)
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--old", default="0.3.0", help="running version before the install")
    p.add_argument("--new", default="0.3.1", help="offered version")
    p.add_argument("--mode", default="automatic", choices=["automatic", "self", "manual"])
    p.add_argument("--step", type=float, default=1.5, help="seconds per step of the run")
    p.add_argument("--restart", type=float, default=4.0, help="how long the port stays closed on restart")
    p.add_argument("--error", help="the run ends after loading with this reason (e.g. signature_wrong)")
    p.add_argument("--announce", type=float, default=3.0,
                   help="seconds between announcement and restart (server: 10, with a stream 30; 0 = none)")
    p.add_argument("--wait", type=float, default=6.0, help="how long a run waits for the stream to end (server: 10 minutes)")
    p.add_argument("--cancel", action="store_true", help="server.restart_canceled and failed instead of the restart")
    p.add_argument("--without-announcement", action="store_true", help="GET /server without the extension restart_announcement")
    p.add_argument("--without-manage", action="store_true", help="GET /me without manage, update 403")
    p.add_argument("--setup-open", action="store_true", help="setup: open in /server and /health")
    ARGS = p.parse_args()
    STATUS["version"] = ARGS.old
    start()
    print("Update mock: http://127.0.0.1:%d -> %s (%s -> %s, mode %s)" % (ARGS.port, ARGS.target, ARGS.old, ARGS.new, ARGS.mode),
          flush=True)
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
