#!/usr/bin/env python3
"""Offset against a server without /files/{id}/offset (like the Pi before 968fa43): the app keeps remembering it locally.

    scripts/offset-legacy-check.py [--device "iPhone 18 Pro Max"]     # build and install the app first

A small proxy sits in front (port --proxy) that passes everything on to the demo server except the offset route:
there it answers 404 `path_unknown` like an old server. Expected: playback works, `set_offset` takes effect,
`on_server` is false, `saved` true, after restarting the version the value is back (locally); the proxy counts at
most one request to the route per start (afterwards the app no longer asks this server).
"""
import argparse, http.server, importlib.util, json, os, re, sys, threading, time, urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("completeness", os.path.join(HERE, "control-completeness.py"))
completeness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(completeness)
# Offset route of the media server, protocol v2
OFFSET = re.compile(r"^/api/v2/files/[^/]+/offset")
rejected = []


def proxy(port, target):
    class H(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):
            pass

        def forward(self):
            path = self.path
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else None
            if OFFSET.match(path):
                rejected.append(self.command + " " + path)
                # Problem details as an old server sends them for an unknown path (protocol v2 names)
                d = json.dumps({"code": "not_found", "detail": "Unknown path " + path.split("?")[0],
                                "detail_code": "path_unknown", "detail_values": {"path": path.split("?")[0]},
                                "status": 404, "title": "Not Found", "type": "about:blank"}).encode()
                self.send_response(404)
                self.send_header("Content-Type", "application/problem+json")
                self.send_header("Content-Length", str(len(d)))
                self.end_headers()
                self.wfile.write(d)
                return
            headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection", "content-length")}
            q = urllib.request.Request(target + path, data=body, method=self.command, headers=headers)
            try:
                a = urllib.request.urlopen(q, timeout=30)
                status, response_headers, data = a.status, a.headers, a.read()
            except urllib.error.HTTPError as e:
                status, response_headers, data = e.code, e.headers, e.read()
            self.send_response(status)
            for k, v in response_headers.items():
                if k.lower() not in ("transfer-encoding", "connection", "content-length"):
                    self.send_header(k, v)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        do_GET = do_PUT = do_POST = do_PATCH = do_DELETE = forward

    s = http.server.ThreadingHTTPServer(("127.0.0.1", port), H)
    threading.Thread(target=s.serve_forever, daemon=True).start()
    return s


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--device", default="iPhone 18 Pro Max", help="simulator name or UDID")
    p.add_argument("--port", type=int, default=47895)
    p.add_argument("--demo-port", type=int, default=8799)
    p.add_argument("--proxy", type=int, default=8796, help="port of the proxy in front of the demo server")
    a = p.parse_args()
    completeness.restart_demo(a.demo_port)
    proxy(a.proxy, "http://127.0.0.1:%d" % a.demo_port)
    completeness.restart_app(a.device, a.port, "offsetlegacy")
    time.sleep(2)
    app = completeness.App("http://127.0.0.1:%d" % a.port, "offsetlegacy")
    app.load_routes()
    run = completeness.Run(app, "rest", os.path.join(completeness.ROOT, "build", "demo", "server.log"))
    r = run.call
    r("connect_server", {"address": "http://127.0.0.1:%d" % a.proxy})
    lines = len(open(run.demo_log, errors="replace").read().splitlines())
    r("pair_server", {})
    r("pair_server", {"code": run.pairing_code(lines)}, step="pair_server (code)")
    r("start_playback", {"title_id": "tit-2104", "file_id": "dat-2104"}, step="start_playback (old server)")
    z = r("get_state")
    run.check("Plays despite 404 for the offset", z and z.get("status") in ("playing", "paused") and z.get("file_id") == "dat-2104", str(z)[:200])
    v = r("set_offset", {"audio_ms": -80, "subtitle_ms": 200})
    time.sleep(1.2)
    v = r("get_offset", step="offset after setting")
    run.check("Remembered locally, not on the server", v and v.get("audio_ms") == -80 and v.get("saved") and v.get("on_server") is False, str(v))
    n = len(rejected)
    run.check("After the first 404 the app no longer asks", n == 1, str(rejected))
    r("start_playback", {"title_id": "tit-2104", "file_id": "dat-2104"}, step="start_playback (same version)")
    v = r("get_offset", step="offset after restart")
    run.check("After restart back locally", v and v.get("audio_ms") == -80 and v.get("subtitle_ms") == 200, str(v))
    r("set_offset", {"audio_ms": 0, "subtitle_ms": 0}, step="offset reset")
    r("control_playback", {"command": "stop"})
    r("forget_server")
    failures = [x for x in run.results if not x[3]]
    for x in run.results:
        print("%s %-45s %s" % ("ok     " if x[3] else "FAILURE", x[1][:45], x[4][:300]))
    print("%d steps, %d failures; offset route rejected: %s" % (len(run.results), len(failures), rejected))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
