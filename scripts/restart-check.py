#!/usr/bin/env python3
"""Check the server's restart announcement in the app (job Engine 26, point 3), against the mocks.

Chain: app -> update mock (8787: update, event stream, restart) -> connection mock (8790: long stream for
dat-2001) -> demo server (8799).

    scripts/demo-server.sh --background
    scripts/connection-mock.py --long-file TestData/long_h264_aac.mkv --throttle 16000 &
    scripts/update-mock.py --port 8787 --target http://127.0.0.1:8790 --step 1 --restart 6 --announce 8 --wait 5 &
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8787 -server-token demo -control-port 47896 -control-token t \\
        -setup-hints off -restart-clock 1 -connection-interval 0.25 -AppleLanguages "(en)"
    scripts/restart-check.py [--mock http://127.0.0.1:8787] [--cancel]

Flow:
1. Event stream: without a device account the app keeps its own stream (`get_connection.restart.strom` own).
2. Library: install without a running stream. The announcement arrives (`restart.state` announced, remaining
   time), above the library it says "Server restarts in n s" (instead of the bar "Server unreachable"), after the
   time "Server is restarting …", after the return the notice is gone (`again_present`), the library says
   "The server is running again.".
3. Playback, stream running: install waits (step wait, `waiting_until`) and ends with reason stream_running; the page
   remembers the question (`stream_confirmation`); a second attempt gets `409 stream_running`. With
   `ignore_streams` it runs: announcement over playback, the engine waits longer (`deadline_playback` >= 300 s), a
   seek to a new position during the restart (new range, server gone): no error, afterwards the same title keeps
   playing at that position.
4. With --cancel (mock started with --cancel): after the announcement `server.restart_canceled` follows; the notice
   goes, `cancelled` counts, no restart.

Exit 0 = everything as expected.

The values of the update run (state, step, reason, error codes) come from the server and pass through the app:
protocol v1 sends them in German, v2 in English; the checks accept both.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--server", default="http://127.0.0.1:8799", help="demo server behind the mocks (deletes the playback position at the end)")
a.add_argument("--server-token", default="demo")
a.add_argument("--title", default="tit-2001")
a.add_argument("--mock", default="http://127.0.0.1:8787", help="update mock")
a.add_argument("--new", default="0.3.1", help="version the mock offers")
a.add_argument("--cancel", action="store_true", help="the mock runs with --cancel: only step 4")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
T = args.title
failures = []

# Values of the update run (protocol v2)
AVAILABLE = ("available",)
RUNNING = ("running",)
DONE = ("done",)
FAILED = ("failed",)
STEP_ANNOUNCEMENT = ("announcement",)
STEP_WAIT = ("wait",)
STREAM_RUNNING = ("stream_running",)
# Restart state of the app (Restart.swift, enum State) and the app's English texts (launch with -AppleLanguages "(en)")
R_NONE, R_ANNOUNCED, R_RUNNING = "none", "announced", "running"
RESTARTS_IN = ("restarts in",)
RESTARTING = ("is restarting",)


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
    except (urllib.error.URLError, OSError):
        return 0, {}


def control(m, p, k=None):
    for _ in range(5):
        s, o = request(B + p, m, k, args.token)
        if s != 429:
            return s, o
        time.sleep(1.2)     # limit of the control API per tool
    return s, o


def mock(p, m="POST"):
    """The mock is unreachable during its restart: then {}"""
    return request(args.mock + p, m, timeout=5)[1]


def check(text, ok, extra=""):
    print(("ok     " if ok else "FAILURE") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        failures.append(text)


def element(view, eid):
    return next((e for e in view.get("elements", []) if e["id"] == eid), None)


def contains(text, options):
    return any(o in (text or "") for o in options)


def restart():
    return control("GET", "/connection")[1].get("restart", {})


def state():
    return control("GET", "/state")[1]


def wait(condition, seconds, step=1.0):
    end = time.time() + seconds
    while time.time() < end:
        w = condition()
        if w:
            return w
        time.sleep(step)
    return condition()


def restart_is(z):
    return lambda: (lambda n: n if n.get("state") == z else None)(restart())


def plays_from(position, seconds=30):
    # get_state keeps the protocol's playback status values
    return wait(lambda: (lambda z: z if z.get("status") == "playing" and (z.get("position") or 0) >= position - 1 else None)(state()),
                seconds)


def install(despite=None):
    k = {"version": args.new}
    if despite is not None:
        k["ignore_streams"] = despite
    return control("POST", "/server/update/install", k)


def update():
    return control("GET", "/server/update")[1]


def update_available():
    return wait(lambda: (lambda x: x if x.get("state") in AVAILABLE else None)(control("GET", "/server/update?check_now=true")[1]), 15, 1.5)


mock("/mock/reset")
s, _ = control("GET", "/server")
check("Control API reachable", s == 200, str(s))
control("POST", "/commands", {"command": "stop"})
control("POST", "/view", {"screen": "library"})

# 1. Event stream
n0 = wait(lambda: (lambda n: n if n.get("power") == "own" else None)(restart()), 15)
check("own event stream (without device account)", n0 is not None, json.dumps(restart())[:300])
check("Mock sees the stream", mock("/mock/status", "GET").get("event_streams", 0) >= 1)
n0 = n0 or restart()
check("no restart announced", n0.get("state") == R_NONE and n0.get("text") is None, json.dumps(n0)[:200])

if args.cancel:
    # 4. Cancellation
    control("GET", "/server")
    update_available()
    s, r = install()
    check("Install started", s in (200, 202), f"{s} {json.dumps(r)[:200]}")
    n1 = wait(restart_is(R_ANNOUNCED), 20, 0.5)
    check("Announcement arrives", n1 is not None, json.dumps(restart())[:300])
    s, v = control("GET", "/view")
    check("Notice shown", element(v, "restart_announced") is not None)
    n2 = wait(lambda: (lambda n: n if n.get("state") == R_NONE and n.get("cancelled", 0) >= 1 else None)(restart()), 20, 0.5)
    check("cancelled: notice gone, counted", n2 is not None, json.dumps(restart())[:300])
    s, v = control("GET", "/view")
    check("Notice gone, message \"not restarting after all\"", element(v, "restart_announced") is None
          and element(v, "restart_cancelled") is not None, json.dumps([e["id"] for e in v.get("elements", [])][:6]))
    check("no restart of the mock", mock("/mock/status", "GET").get("restarts") == 0)
    check("Playback deadline back to 60 s", wait(lambda: restart().get("deadline_playback") == 60, 5) is True,
          str(restart().get("deadline_playback")))
    print("Findings:", len(failures))
    sys.exit(1 if failures else 0)

# 2. Library: install without a stream (the page reads the server and the offer first, like on the screen)
control("GET", "/server")
ak0 = update_available()
check("Offer read", ak0 is not None, json.dumps(update())[:300])
s, r = install()
check("Install started (without stream)", s in (200, 202) and r.get("state") in RUNNING, f"{s} {json.dumps(r)[:200]}")
n1 = wait(restart_is(R_ANNOUNCED), 20, 0.5)
check("Announcement arrives (state angekuendigt)", n1 is not None, json.dumps(restart())[:300])
n1 = n1 or {}
check("Remaining time named (at most 8 s)", n1.get("in_seconds") is not None and 0 < n1["in_seconds"] <= 8.5, json.dumps(n1)[:200])
check("Version and reason", n1.get("version") == args.new and n1.get("reason") == "update", json.dumps(n1)[:200])
check("Engine waits longer (deadline_playback >= 300)", (n1.get("deadline_playback") or 0) >= 300, str(n1.get("deadline_playback")))
s, v = control("GET", "/view")
h = element(v, "restart_announced")
check("Library: notice \"Server restarts in n s\"", h is not None and contains(h.get("text"), RESTARTS_IN),
      json.dumps(h, ensure_ascii=False))
ak = update()
check("Update: step announcement with restart_at", ak.get("step") in STEP_ANNOUNCEMENT and ak.get("restart_at"),
      json.dumps(ak)[:300])
n2 = wait(restart_is(R_RUNNING), 15, 0.5)
check("after the time: state running", n2 is not None, json.dumps(restart())[:300])
time.sleep(3)
s, v = control("GET", "/view")
h = element(v, "restart_announced")
check("Library: \"Server is restarting\" instead of the bar \"unreachable\"",
      h is not None and contains(h.get("text"), RESTARTING) and element(v, "connection-bar") is None,
      json.dumps([(e["id"], e.get("text")) for e in v.get("elements", [])][:3], ensure_ascii=False))
n3 = wait(lambda: (lambda n: n if n.get("state") == R_NONE and n.get("again_present", 0) >= 1 else None)(restart()), 60)
check("back: notice gone, again_present counted", n3 is not None, json.dumps(restart())[:300])
s, v = control("GET", "/view")
check("Library: message \"The server is running again.\"", element(v, "restart_done") is not None
      and element(v, "restart_announced") is None, json.dumps([e["id"] for e in v.get("elements", [])][:6]))
c = wait(lambda: (lambda x: x if x.get("state") == "connected" else None)(control("GET", "/connection")[1]), 20)
check("Connection back", c is not None)
ak = wait(lambda: (lambda x: x if x.get("state") in DONE else None)(update()), 20)
check("Update done with the new version", ak is not None and ak.get("version") == args.new, json.dumps(update())[:300])
status = mock("/mock/status", "GET")
check("Mock: one announcement, one restart", status.get("announcements") == 1 and status.get("restarts") == 1,
      json.dumps({k: status.get(k) for k in ("announcements", "restarts")}))
print(f"        Restart bridged in {(n3 or {}).get('last_duration')} s (announcement to return)", flush=True)

# 3. Playback, stream running
mock("/mock/reset")
time.sleep(1)
control("GET", "/server/update?check_now=true")
control("POST", "/playback", {"title_id": T, "position": 30})
check("plays from 30 s", plays_from(30) is not None, json.dumps(state())[:200])
mock("/mock/stream?running=yes")
s, r = install()
check("Install without ignore_streams started", s in (200, 202), f"{s} {json.dumps(r)[:200]}")
ak = wait(lambda: (lambda x: x if x.get("step") in STEP_WAIT else None)(update()), 15, 1.1)
check("step wait with waiting_until", ak is not None and (ak or {}).get("waiting_until"), json.dumps(update())[:300])
check("Text \"Waiting for playback to end\"", contains((ak or {}).get("text"), ("Waiting",)),
      json.dumps((ak or {}).get("text"), ensure_ascii=False))
ak = wait(lambda: (lambda x: x if x.get("state") in FAILED else None)(update()), 20, 1.1)
check("ends with reason stream_running", (ak or {}).get("reason") in STREAM_RUNNING, json.dumps(update())[:300])
check("Page remembers the question (stream_confirmation)", (ak or {}).get("stream_confirmation") is True, json.dumps(ak)[:300])
check("no announcement without install", restart().get("state") == R_NONE)
s, r = install()
check("second attempt: 409 stream_running", s == 409 and contains(json.dumps(r), STREAM_RUNNING), f"{s} {json.dumps(r)[:300]}")
z = state()
check("Playback keeps running untouched", z.get("status") == "playing", json.dumps(z)[:200])
net0 = control("GET", "/connection")[1].get("playback", {})
s, r = install(despite=True)
check("with ignore_streams: started", s in (200, 202) and r.get("state") in RUNNING, f"{s} {json.dumps(r)[:200]}")
n4 = wait(restart_is(R_ANNOUNCED), 20, 0.5)
check("Announcement during playback", n4 is not None, json.dumps(restart())[:300])
s, v = control("GET", "/view")
h = element(v, "restart_announced")
check("Playback: notice \"Server restarts in n s\"", v.get("screen") == "playback" and h is not None
      and contains(h.get("text"), RESTARTS_IN), f"{v.get('screen')} {json.dumps(h, ensure_ascii=False)}")
check("plays during the announcement", state().get("status") == "playing")
n5 = wait(restart_is(R_RUNNING), 15, 0.5)
check("Restart running", n5 is not None, json.dumps(restart())[:300])
# The server is gone: a seek needs a new range
gone = wait(lambda: mock("/mock/status", "GET") == {}, 10, 0.3)
check("Mock is gone (port closed)", gone is True)
control("POST", "/commands", {"command": "jump", "position": 180})
time.sleep(2)
z = state()
check("no error during the restart", z.get("status") not in ("error", "error") and z.get("title_id") == T, json.dumps(z)[:200])
n6 = wait(lambda: (lambda n: n if n.get("state") == R_NONE else None)(restart()), 60)
check("Restart over", n6 is not None and n6.get("again_present", 0) >= 2, json.dumps(restart())[:300])
z = plays_from(180, 40)
check("keeps playing at the new position (from 180 s)", z is not None and (z.get("position") or 0) < 230, json.dumps(state())[:200])
p1 = (z or {}).get("position") or 0
z2 = wait(lambda: (lambda x: x if x.get("status") == "playing" and (x.get("position") or 0) > p1 + 1.5 else None)(state()), 15)
check("keeps running (position grows)", z2 is not None, f"{p1} -> {state().get('position')}")
net1 = control("GET", "/connection")[1].get("playback", {})
check("Engine reconnected, did not give up", net1.get("reconnected", 0) > net0.get("reconnected", 0)
      and net1.get("gave_up", 0) == net0.get("gave_up", 0), f"{json.dumps(net0)} -> {json.dumps(net1)}")
s, v = control("GET", "/view")
check("Notice gone, no error", element(v, "restart_announced") is None and element(v, "error") is None)
status = mock("/mock/status", "GET")
check("Mock: once ignore_streams, once 409", status.get("despite") == 1 and status.get("rejected_stream") == 1,
      json.dumps({k: status.get(k) for k in ("despite", "rejected_stream", "announcements", "restarts")}))
print(f"        Playback across the restart: {json.dumps(net1)}, duration {(n6 or {}).get('last_duration')} s", flush=True)
control("POST", "/commands", {"command": "stop"})
mock("/mock/stream?running=no")

# The demo server has no playback position for the title; the UI tests expect the Continue Watching row as in the catalog
time.sleep(2)
request(f"{args.server}/api/v2/progress/{T}", "DELETE", token=args.server_token)
print("Findings:", len(failures))
sys.exit(1 if failures else 0)
