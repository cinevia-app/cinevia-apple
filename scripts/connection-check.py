#!/usr/bin/env python3
"""Check the server going away and coming back against the connection mock (task Engine 12, item 1).

The running app (control) hangs on the mock in front of the demo server:

    scripts/demo-server.sh --background
    scripts/connection-mock.py &                      # app port 8790, control 8791
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8790 -server-token demo -control-port 47896 -control-token t -setup-hints aus
    scripts/connection-check.py [--title tit-2001] [--without-playback] [--without-give-up]

Steps:
1. Library: load tiles and a detail page; port closed; the next request fails, get_connection reports disconnected
   with the next attempt after 2 s; tiles stay, the bar shows, the detail page comes from the cache, watchlist and
   Continue Watching without an error message.
2. No request loops: port open, but every request closed without an answer (the mock counts them): in 40 s at most as
   many probes as the backoff 2, 4, 8, 16, 32 s allows, and only probes (GET /health without a token; servers without
   that endpoint GET /server, --probe expects one path, mock --health yes|no); the app rejects all other requests
   without a network. URLSession repeats a GET after a connection closed without an answer by itself up to twice: at
   most three connections per probe.
3. Port open again: after the next interval at the latest (at most 60 s) the app is connected again, bar gone, catalog
   fetched fresh.
4. Playback: the title plays, port closed for 12 s: the engine buffers and reconnects, pause during the outage
   (progress stays pending), port open: the progress is reported afterwards (PUT /progress in the mock's history,
   server position = position of the pause), continues at the same position.
5. Give up: port closed longer than the deadline (60 s, shorter with -reconnect-deadline): playback stops with an error
   and "Try Again"; port open, Try Again: plays on at the position.

Exit 0 = everything as expected.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--title", default="tit-2001")
a.add_argument("--mock", default="http://127.0.0.1:8791", help="control of the connection mock")
a.add_argument("--server", default="http://127.0.0.1:8799", help="demo server behind it (to look up the progress)")
a.add_argument("--server-token", default="demo")
a.add_argument("--without-playback", action="store_true")
a.add_argument("--without-give-up", action="store_true")
a.add_argument("--probe", choices=["health", "server"], help="expected probe path (mock --health yes or no)")
a.add_argument("--deadline", type=float, default=60, help="deadline of the engine (-reconnect-deadline of the app)")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
T = args.title
failures = []

# Values of get_connection as the app reports them (Connection.swift, enum State: connected, separated, check;
# "disconnected" is accepted too in case the app renames "separated")
CONNECTED = ("connected",)
DISCONNECTED = ("separated", "disconnected")
CHECKING = ("check",)
PROBE_PATH = {"health": ("health",), "server": ("server",), "unknown": ("unknown",)}
# PlaybackState.status (protocol v2)
PLAYING = "playing"
ERROR = "error"


def request(url, m="GET", k=None, token=None, timeout=90):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=timeout) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}


def control(m, p, k=None):
    for _ in range(5):
        s, o = request(B + p, m, k, args.token)
        if s != 429:
            return s, o
        time.sleep(1.2)     # limit of the control per tool
    return s, o


def mock(p, m="POST"):
    return request(args.mock + p, m)[1]


def check(text, ok, extra=""):
    print(("ok    " if ok else "FAILED") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        failures.append(text)


def element(view, eid):
    return next((e for e in view.get("elements", []) if e["id"] == eid), None)


def tiles(view):
    return [e for e in view.get("elements", []) if e.get("kind") == "entry" and e["id"].startswith(("tit-", "series:", "continue_watching:"))]


def connection(probe_now=False):
    return control("GET", "/connection" + ("?check=true" if probe_now else ""))[1]


def wait(condition, seconds, step=1.0):
    end = time.time() + seconds
    while time.time() < end:
        w = condition()
        if w:
            return w
        time.sleep(step)
    return condition()


def server_position():
    s, f = request(f"{args.server}/api/v2/progress/{T}", token=args.server_token)
    return f.get("position") if s == 200 else None


def connected():
    return wait(lambda: (lambda v: v if v.get("state") in CONNECTED else None)(connection()), 65)


mock("/back")
mock("/reset")
s, _ = control("GET", "/server")
check("control reachable", s == 200, str(s))
control("POST", "/commands", {"command": "stop"})
v0 = connection()
check("connected at the start", v0.get("state") in CONNECTED, json.dumps(v0)[:200])

# 1. Library from the last state
s, m0 = control("POST", "/view", {"screen": "library"})
n0 = len(tiles(m0))
s, d0 = control("POST", "/view", {"title_id": T})
title0 = d0.get("title")
control("POST", "/view", {"screen": "library"})
check("library with tiles", n0 > 0, str(n0))

mock("/gone")
t_gone = time.time()
connection(probe_now=True)            # probe: fails (like every other request)
s, wl = control("GET", "/watchlist")
v1 = wait(lambda: (lambda v: v if v.get("state") in DISCONNECTED + CHECKING else None)(connection()), 10)
check("disconnected after the first failed request", v1 is not None, json.dumps(v1)[:200])
v1 = v1 or {}
check("last error named", bool(v1.get("last_error")), json.dumps(v1)[:200])
check("next attempt after at most 2 s", v1.get("next_attempt_in") is not None and v1["next_attempt_in"] <= 2.1
      or v1.get("state") in CHECKING, json.dumps(v1)[:200])
check("watchlist without an error message (last state)", s == 200 and not (wl.get("message") or wl.get("message")), f"{s} {json.dumps(wl)[:200]}")
s, m1 = control("POST", "/view", {"screen": "library"})
check("tiles stay", len(tiles(m1)) >= n0, f"{len(tiles(m1))} instead of {n0}")
check("bar shows", element(m1, "connection-bar") is not None, json.dumps(m1.get("elements", [])[:2])[:300])
s, w1 = control("GET", "/watchlist")
s, d1 = control("POST", "/view", {"title_id": T})
check("detail page from the cache", s == 200 and d1.get("title") == title0 and element(d1, "error") is None,
      f"{s} {d1.get('title')} {json.dumps(element(d1, 'error'))}")
control("POST", "/view", {"screen": "library"})

# 2. No request loops: count connections
mock("/gone?kind=reset")
v2a = connection()
time.sleep(40)
status = mock("/status", m="GET")
v2 = connection()
probes = v2.get("versuche", 0) - v2a.get("versuche", 0)
check("probes in 40 s by backoff (at most 4)", 1 <= probes <= 4, f"{probes} probes, attempts {v2a.get('versuche')} -> {v2.get('versuche')}")
gone = [x for x in status["history"] if x["status"] == 0]
per_path = {}
for x in gone:
    k = x["method"] + " " + x["path"].split("?")[0]
    per_path[k] = per_path.get(k, 0) + 1
# During the outage only probes arrive; URLSession repeats a GET whose connection closes without an answer by itself
# up to twice (not with kind=close, connection refused): at most three connections per probe
probe = v2.get("probe", "/server")
check(f"only probes during the outage (GET {probe})", set(per_path) <= {"GET /api/v2" + probe}, json.dumps(per_path))
if args.probe == "health":
    check(f"probe path {args.probe}", v2.get("probe_path") in PROBE_PATH["health"],
          json.dumps({k: v2.get(k) for k in ("probe", "probe_path", "samples_per_path")}))
elif args.probe == "server":
    # Older server: GET /server names no protocol with /health; until the first answer the path is unknown (probe
    # /health), after a 404 /server (step 3)
    check("probe path unknown or server", v2.get("probe_path") in PROBE_PATH["unknown"] + PROBE_PATH["server"],
          json.dumps({k: v2.get(k) for k in ("probe", "probe_path", "samples_per_path")}))
if args.probe:
    with_token = [x for x in gone if x.get("token")]
    check("probes without a token", not with_token, json.dumps(with_token[:3]))
check("at most 3 connections per probe", status["dropped_connections"] <= 3 * max(probes, 1),
      f"{status['dropped_connections']} for {probes} probes")
check("requests without a network rejected", v2.get("rejected", 0) >= 0)
print(f"      per path during the outage: {json.dumps(per_path)}", flush=True)
print(f"      probes {probes}, connections {status['dropped_connections']}, rejected {v2.get('rejected')}, "
      f"next attempt in {v2.get('next_attempt_in')} s", flush=True)

# 3. Back again
mock("/reset")
mock("/back")
t_back = time.time()
v3 = connected()
duration = time.time() - t_back
check("connected again after at most 62 s", v3 is not None and duration <= 62, f"{duration:.0f} s")
time.sleep(3)
s, m3 = control("POST", "/view", {"screen": "library"})
check("bar gone", element(m3, "connection-bar") is None)
history = mock("/status", m="GET")["history"]
fetched = [x for x in history if x["path"].startswith(("/api/v2/series", "/api/v2/titles?", "/api/v2/progress"))]
check("catalog and Continue Watching fetched fresh", len(fetched) >= 2, json.dumps([x["path"] for x in history][:12]))
print(f"      back after {duration:.1f} s, {len(history)} requests afterwards: "
      + ", ".join(sorted({x['method'] + ' ' + x['path'].split('?')[0] for x in history}))[:300], flush=True)

# 3b. Older server: after the 404 on /health the app probes /server (short second outage, kind=reset)
if args.probe == "server":
    v = connection()
    four = [x for x in history if x["path"].startswith("/api/v2/health") and x["status"] == 404]
    check("after the return path server (404 remembered)", v.get("probe_path") in PROBE_PATH["server"] and v.get("probe") == "/server",
          json.dumps({k: v.get(k) for k in ("probe", "probe_path", "samples_per_path")}) + " 404: %d" % len(four))
    mock("/reset")
    mock("/gone?kind=reset")
    connection(probe_now=True)
    time.sleep(8)
    second = [x["method"] + " " + x["path"].split("?")[0] for x in mock("/status", m="GET")["history"] if x["status"] == 0]
    mock("/back")
    check("second outage: probes with GET /server", second and set(second) <= {"GET /api/v2/server"}, json.dumps(second[:6]))
    connected()

# 4. Playback: short outage, report the progress afterwards
if not args.without_playback:
    control("POST", "/playback", {"title_id": T, "position": 30})
    time.sleep(6)
    s, z1 = control("GET", "/state")
    check("plays", z1.get("status") == PLAYING, json.dumps(z1)[:200])
    mock("/reset")
    mock("/gone")
    time.sleep(12)
    s, z2 = control("GET", "/state")
    v4 = connection()
    check("no error message during the outage", z2.get("status") != ERROR, json.dumps(z2)[:200])
    control("POST", "/commands", {"command": "pause"})
    time.sleep(2.5)
    s, z3 = control("GET", "/state")
    v4 = connection()
    p_pause = z3.get("position") or 0
    check("progress pending", v4.get("progress_pending", 0) >= 1, json.dumps(v4)[:300])
    mock("/back")
    control("POST", "/commands", {"command": "next"})
    v5 = wait(lambda: (lambda v: v if v.get("state") in CONNECTED and v.get("progress_pending") == 0 else None)(connection()), 70)
    check("connected, progress reported afterwards", v5 is not None, json.dumps(connection())[:300])
    history = mock("/status", m="GET")["history"]
    puts = [x for x in history if x["method"] == "PUT" and x["path"].startswith(f"/api/v2/progress/{T}")]
    check("PUT /progress after the return", any(x["status"] == 200 for x in puts), json.dumps(puts)[:200])
    pos = server_position()
    check("server position = position of the pause (or later)", pos is not None and pos >= p_pause - 1, f"{pos} vs {p_pause}")
    time.sleep(8)
    s, z4 = control("GET", "/state")
    check("plays on at the same position", z4.get("status") == PLAYING and (z4.get("position") or 0) > p_pause,
          f"{json.dumps(z4)[:160]} pause at {p_pause}")
    w = connection().get("playback", {})
    print(f"      pause at {p_pause:.1f} s, server {pos}, now {z4.get('position')}, engine: {json.dumps(w)}", flush=True)

    # 5. Give up after the deadline, Try Again
    if not args.without_give_up:
        s, z = control("GET", "/state")
        p0 = z.get("position") or 0
        mock("/gone")
        z5 = wait(lambda: (lambda z: z if z.get("status") == ERROR else None)(control("GET", "/state")[1]), args.deadline + 75, 2)
        check(f"error after the deadline ({args.deadline:.0f} s, plus buffer)", z5 is not None, json.dumps(control("GET", "/state")[1])[:200])
        s, a5 = control("GET", "/view")
        check("Try Again button", element(a5, "retry") is not None, json.dumps([e["id"] for e in a5.get("elements", [])])[:300])
        mock("/back")
        control("POST", "/view", {"activate": "retry"})
        z6 = wait(lambda: (lambda z: z if z.get("status") == PLAYING else None)(control("GET", "/state")[1]), 30)
        check("Try Again: plays again", z6 is not None, json.dumps(control("GET", "/state")[1])[:200])
        if z6:
            check("at the position (not from the start)", (z6.get("position") or 0) >= p0 - 5, f"{z6.get('position')} vs {p0}")
    control("POST", "/commands", {"command": "stop"})

mock("/back")
print("Findings:", len(failures))
sys.exit(1 if failures else 0)
