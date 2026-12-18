#!/usr/bin/env python3
"""Mock for the watchlist and backdrop images in front of the demo server (until the example server supports them).

Forwards everything to the demo server (videos with range too) and emulates what server session 7 announced
(task server 7 in the server repo). Since server c6e8e76 the example server supports the watchlist itself;
the mock stays for backdrop images (the demo catalog has none) and, with --without-watchlist, for a server without a
watchlist (404 "Unknown path" like an older server):

    GET    /api/v2/lists/watchlist              {"items": [{"title_id", "list", "added_at"}], "next": null}, newest first
    PUT    /api/v2/lists/watchlist/{title_id}   200 {"title_id", "list", "added_at"}; unknown title 404
    DELETE /api/v2/lists/watchlist/{title_id}   204
    GET    /api/v2/titles/{id}                  like the server, plus "watchlisted"
    GET    /api/v2/titles/{id}/images/backdrop  for titles in --backdrop the poster in a landscape frame, otherwise 404

Usage:
    scripts/demo-server.sh --background
    scripts/watchlist-mock.py [--port 8798] [--target http://127.0.0.1:8799]            # backdrop images
    scripts/watchlist-mock.py --own-watchlist [--watchlisted tit-2003,tit-2006]          # server before c6e8e76
    scripts/watchlist-mock.py --port 8796 --without-watchlist
    App: -server http://127.0.0.1:8798 -server-token demo

Keeps nothing on disk; every start begins with --watchlisted.
"""
import argparse
import datetime
import http.client
import json
import re
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
WATCHLIST = {}  # title_id -> added_at
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}


def now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def item(title_id, added_at):
    return {"title_id": title_id, "list": "watchlist", "added_at": added_at}


class Forward(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def target(self, method, path, body=None, headers=None):
        u = urllib.parse.urlsplit(ARGS.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (headers if headers is not None else self.headers).items() if k.lower() not in HOP}
        c.request(method, path, body=body, headers=h)
        return c, c.getresponse()

    def respond(self, status, data=b"", content_type="application/json"):
        self.send_response(status)
        if data or status != 204:
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def problem(self, status, code, detail):
        self.respond(status, json.dumps({"type": "about:blank", "title": code, "status": status, "code": code,
                                         "detail": detail}).encode(), "application/problem+json")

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
                if content_length is None:
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
                else:
                    self.wfile.write(chunk)
            if content_length is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def title_exists(self, tid):
        # pass on only the authorization: the Content-Length of the PUT would make the server wait for a body on a GET
        headers = {"Authorization": self.headers.get("Authorization", "")}
        c, r = self.target("GET", "/api/v2/titles/" + urllib.parse.quote(tid), headers=headers)
        r.read()
        c.close()
        return r.status == 200

    def backdrop(self, path):
        """GET /titles/{id}/images/backdrop: the poster for --backdrop, otherwise 404; True if answered"""
        m = re.fullmatch(r"/api/v2/titles/([^/]+)/images/backdrop", path)
        if not (m and self.command in ("GET", "HEAD")):
            return False
        if urllib.parse.unquote(m.group(1)) not in ARGS.backdrop_ids:
            self.problem(404, "not_found", "No backdrop image.")
        else:
            self.path = self.path.replace("/images/backdrop", "/images/poster")
            self.pass_through()
        return True

    def handle_request(self):
        path = urllib.parse.urlsplit(self.path).path
        if ARGS.without_watchlist and path.startswith("/api/v2/lists"):
            return self.problem(404, "not_found", "Unknown path %s" % path)
        if not ARGS.own_watchlist:
            return self.backdrop(path) or self.pass_through()
        if path == "/api/v2/lists/watchlist" and self.command == "GET":
            with LOCK:
                e = [item(t, a) for t, a in sorted(WATCHLIST.items(), key=lambda x: x[1], reverse=True)]
            return self.respond(200, json.dumps({"items": e, "next": None}).encode())
        m = re.fullmatch(r"/api/v2/lists/watchlist/([^/]+)", path)
        if m:
            tid = urllib.parse.unquote(m.group(1))
            if self.command == "PUT":
                length = int(self.headers.get("Content-Length") or 0)
                if length:
                    self.rfile.read(length)
                if not self.title_exists(tid):
                    return self.problem(404, "not_found", "Title %s does not exist." % tid)
                with LOCK:
                    WATCHLIST.setdefault(tid, now())
                    a = WATCHLIST[tid]
                return self.respond(200, json.dumps(item(tid, a)).encode())
            if self.command == "DELETE":
                with LOCK:
                    WATCHLIST.pop(tid, None)
                return self.respond(204)
            if self.command == "GET":
                with LOCK:
                    a = WATCHLIST.get(tid)
                if a is None:
                    return self.problem(404, "not_found", "Not on the watchlist.")
                return self.respond(200, json.dumps(item(tid, a)).encode())
        if self.backdrop(path):
            return
        m = re.fullmatch(r"/api/v2/titles/([^/]+)", path)
        if m and self.command == "GET":
            c, r = self.target("GET", self.path)
            data = r.read()
            c.close()
            if r.status == 200:
                d = json.loads(data)
                with LOCK:
                    d["watchlisted"] = urllib.parse.unquote(m.group(1)) in WATCHLIST
                data = json.dumps(d, ensure_ascii=False).encode()
            return self.respond(r.status, data, r.getheader("Content-Type") or "application/json")
        return self.pass_through()

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.handle_request()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8798)
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--watchlisted", default="", help="title ids on the watchlist at the start")
    p.add_argument("--backdrop", default="tit-2002,tit-2005", help="titles with a backdrop image (others 404)")
    p.add_argument("--own-watchlist", action="store_true", help="emulate the watchlist itself (server before c6e8e76)")
    p.add_argument("--without-watchlist", action="store_true",
                   help="/lists/* with 404 \"Unknown path\" (server without a watchlist)")
    ARGS = p.parse_args()
    ARGS.backdrop_ids = set(filter(None, ARGS.backdrop.split(",")))
    for i, t in enumerate(filter(None, ARGS.watchlisted.split(","))):
        WATCHLIST[t] = "2026-11-09T12:00:%02d.000000Z" % i
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Forward)
    print("Watchlist mock: http://127.0.0.1:%d -> %s" % (ARGS.port, ARGS.target), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
