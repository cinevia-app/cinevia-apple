#!/usr/bin/env python3
"""Check a file in motion (503 file_moving) against the connection mock (task Engine 26, item 2).

The running app (control) hangs on the mock in front of the demo server; the mock delivers the stream of dat-2001 from
a long file (the demo media are only 10 s long). The text checks expect the English UI:

    scripts/demo-server.sh --background
    scripts/connection-mock.py --long-file TestData/long_h264_aac.mkv --throttle 16000 &
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8790 -server-token demo -control-port 47896 -control-token t \\
        -setup-hints aus -motion-deadline 20 -AppleLanguages "(en)"
    scripts/motion-check.py [--title tit-2001] [--file dat-2001] [--deadline 20] [--without-give-up]

Steps:
1. During playback: file in motion for 8 s, jump to a new position (new range): no error, the hint "File is being
   moved" shows (view `file_moving`, `get_connection.motion.waiting`), afterwards the same `dat-` plays on at the
   position (exit `next`); the mock saw 503 and then 206 on the same path.
2. Without the header `Retry-After`: the waiting time comes from `detail_values.seconds`.
3. When opening: the file is already in motion; stream, subtitle list and chapters wait, afterwards the title plays at
   the requested position (start position and autoplay stay).
4. Chapters of the detail page: `GET /files/{id}/chapters` waits and comes afterwards (503, then 200 in the history).
5. Gone for good: `404` after the motion: playback closes, the library shows the message `file_path` (exit `weg`), no
   "Try Again" button needed.
6. Give up: motion longer than the deadline (`-motion-deadline`, otherwise 300 s): error with "Try Again" and the
   sentence "The file is still being moved on the server."; after the motion ends "Try Again" plays at the position.

Exit 0 = everything as expected.
"""
import argparse, json, sys, threading, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--server", default="http://127.0.0.1:8799", help="demo server behind it (delete the playback position at the end)")
a.add_argument("--server-token", default="demo")
a.add_argument("--title", default="tit-2001")
a.add_argument("--file", default="dat-2001")
a.add_argument("--mock", default="http://127.0.0.1:8791", help="control of the connection mock")
a.add_argument("--deadline", type=float, default=300, help="deadline of the engine (-motion-deadline of the app)")
a.add_argument("--without-give-up", action="store_true")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
T, D = args.title, args.file
failures = []

# PlaybackState.status (protocol v2)
PLAYING, EMPTY, ERROR = "playing", "empty", "error"
# get_connection.motion as the app reports it (App/Shared/FileMotion.swift, engine FileMotion.Verdict): the exit
# "gone" is the raw value "method" and its counter the key "mode"; path names come from the server path, so the
# singular and plural forms are accepted
EXIT_CONTINUE, EXIT_GONE = "next", "method"
SUBTITLES = ("subtitle", "subtitles")
CHAPTERS = ("chapter", "chapters")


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


def motion():
    return control("GET", "/connection")[1].get("motion", {})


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


def plays_from(position, seconds=25):
    """Waits until playback runs; returns the state"""
    return wait(lambda: (lambda z: z if z.get("status") == PLAYING and (z.get("position") or 0) >= position - 1 else None)(state()),
                seconds)


def file_history(*parts):
    return [x for x in mock("/status", m="GET")["history"] if any(f"/files/{D}/{p}" in x["path"] for p in parts)]


def path_count(paths, names):
    return sum(paths.get(n, 0) for n in names)


mock("/back")
mock("/move/end")
mock("/reset")
s, _ = control("GET", "/server")
check("control reachable", s == 200, str(s))
control("POST", "/commands", {"command": "stop"})
b0 = motion()
check("get_connection names motion", "waiting" in b0 and b0.get("waiting") is False, json.dumps(b0)[:200])

# 1. During playback
control("POST", "/playback", {"title_id": T, "position": 30})
z = plays_from(30)
check("plays from 30 s", z is not None, json.dumps(state())[:200])
mock("/reset")
mock(f"/move?file={D}&seconds=8&then=continue")
t0 = time.time()
control("POST", "/commands", {"command": "jump", "position": 150})
b1 = wait(lambda: (lambda b: b if b.get("waiting") else None)(motion()), 6, 0.5)
check("engine waits (motion.waiting)", b1 is not None, json.dumps(motion())[:300])
b1 = b1 or {}
check("file named", b1.get("file") == D, json.dumps(b1)[:200])
check("next attempt after the server's time (at most 9 s)",
      b1.get("next_attempt_in") is not None and 0 < b1["next_attempt_in"] <= 9.5, json.dumps(b1)[:200])
s, view = control("GET", "/view")
h = element(view, "file_moving")
check("hint \"File is being moved\" in playback", h is not None and "being moved" in h.get("text", ""),
      json.dumps([e["id"] for e in view.get("elements", [])])[:300])
check("no \"buffering\" next to it", element(view, "buffering") is None)
z1 = state()
check("no error during the motion", z1.get("status") != ERROR and z1.get("title_id") == T, json.dumps(z1)[:200])
b2 = wait(lambda: (lambda b: b if not b.get("waiting") and b.get("last_exit") else None)(motion()), 20, 0.5)
duration = time.time() - t0
check("motion over with exit next", (b2 or {}).get("last_exit") == EXIT_CONTINUE, json.dumps(motion())[:300])
check("after about 8 s (at most 14)", 6 <= duration <= 14, f"{duration:.1f} s")
z2 = plays_from(150, 20)
check("plays on at the position (from 150 s)", z2 is not None and (z2.get("position") or 0) < 190, json.dumps(state())[:200])
check("the same file", (z2 or {}).get("file_id") == D, json.dumps(z2)[:200])
v = file_history("stream")
n503 = len([x for x in v if x["status"] == 503])
n206 = len([x for x in v if x["status"] == 206 and x["time"] > t0 + 7])
check("mock: 503 on the stream, then 206", n503 >= 1 and n206 >= 1, f"503: {n503}, 206 afterwards: {n206}")
check("no loop (at most 6 responses 503)", n503 <= 6, str(n503))
s, view = control("GET", "/view")
check("hint gone again", element(view, "file_moving") is None)
print(f"      motion {duration:.1f} s, 503: {n503}, state {json.dumps(motion())}", flush=True)

# 2. Without Retry-After: detail_values.seconds
mock("/reset")
mock(f"/move?file={D}&seconds=6&then=continue&header=no")
t0 = time.time()
control("POST", "/commands", {"command": "jump", "position": 60})
b3 = wait(lambda: (lambda b: b if b.get("waiting") else None)(motion()), 6, 0.5)
check("without header: waits by detail_values.seconds", b3 is not None and 0 < (b3.get("next_attempt_in") or 0) <= 7.5,
      json.dumps(motion())[:300])
z3 = plays_from(60, 25)
check("without header: plays on from 60 s", z3 is not None and (z3.get("position") or 0) < 100, json.dumps(state())[:200])
control("POST", "/commands", {"command": "stop"})
time.sleep(1.5)

# 3. Already in motion when opening
mock("/reset")
mock(f"/move?file={D}&seconds=7&then=continue")
t0 = time.time()
# start_playback answers only once playback stands: poll on the side
start = threading.Thread(target=lambda: control("POST", "/playback", {"title_id": T, "position": 90}), daemon=True)
start.start()
b4 = wait(lambda: (lambda b: b if b.get("waiting") else None)(motion()), 6, 0.5)
check("opening: waits", b4 is not None, json.dumps(motion())[:300])
z4 = state()
check("opening: no error, the title stays", z4.get("status") != ERROR and z4.get("title_id") == T, json.dumps(z4)[:200])
start.join(40)
z5 = plays_from(90, 30)
check("opening: plays by itself from 90 s afterwards", z5 is not None and (z5.get("position") or 0) < 130, json.dumps(state())[:200])
paths = motion().get("paths", {})
check("stream and subtitle list have waited", paths.get("stream", 0) >= 1 and path_count(paths, SUBTITLES) >= 1, json.dumps(paths))
v = file_history("subtitles")
check("subtitle list: 503, then 200", any(x["status"] == 503 for x in v) and any(x["status"] == 200 for x in v),
      json.dumps([(x["path"][-24:], x["status"]) for x in v])[:300])
control("POST", "/commands", {"command": "stop"})
time.sleep(1.5)

# 4. Chapters of the detail page
control("POST", "/view", {"screen": "library"})
mock("/reset")
mock(f"/move?file={D}&seconds=5&then=continue")
control("POST", "/view", {"title_id": T})
k = wait(lambda: (lambda v: v if any(x["status"] == 200 for x in v) else None)(file_history("chapters")), 20)
v = file_history("chapters")
if not v:
    print("      (chapters already loaded: the detail page did not ask again)", flush=True)
else:
    check("chapters: 503, then 200", any(x["status"] == 503 for x in v) and k is not None,
          json.dumps([(x["path"][-20:], x["status"]) for x in v])[:300])
    check("chapters counted as a path", path_count(motion().get("paths", {}), CHAPTERS) >= 1, json.dumps(motion().get("paths")))
mock("/move/end")
wait(lambda: not motion().get("waiting"), 15)

# 5. Gone for good: 404 after the motion
gone0 = motion().get("mode", 0)
control("POST", "/playback", {"title_id": T, "position": 30})
check("plays again from 30 s", plays_from(30) is not None, json.dumps(state())[:200])
mock("/reset")
mock(f"/move?file={D}&seconds=6&then=gone")
control("POST", "/commands", {"command": "jump", "position": 200})
b5 = wait(lambda: (lambda b: b if b.get("waiting") else None)(motion()), 6, 0.5)
check("gone: waits first", b5 is not None, json.dumps(motion())[:300])
closed = wait(lambda: (lambda z: z if z.get("status") == EMPTY else None)(state()), 25)
check("gone: playback closed", closed is not None, json.dumps(state())[:200])
b6 = motion()
check("gone: exit gone counted", b6.get("last_exit") == EXIT_GONE and b6.get("mode", 0) == gone0 + 1, json.dumps(b6)[:300])
s, view = control("GET", "/view")
m = element(view, "file_path")
check("gone: message in the library", view.get("screen") != "playback" and m is not None and "no longer on the server" in m.get("text", ""),
      f"{view.get('screen')} {json.dumps([e['id'] for e in view.get('elements', [])][:8])}")
v = file_history("stream")
n404 = len([x for x in v if x["status"] == 404])
check("gone: 404 not repeated (at most 3 fetches)", 1 <= n404 <= 3, str(n404))
print(f"      message: {json.dumps(m, ensure_ascii=False)}, 404: {n404}", flush=True)
mock("/move/end")

# 6. Give up after the deadline
if not args.without_give_up:
    time.sleep(2)
    gave_up0 = motion().get("gave_up", 0)
    control("POST", "/playback", {"title_id": T, "position": 30})
    check("plays again from 30 s (before giving up)", plays_from(30) is not None, json.dumps(state())[:200])
    mock("/reset")
    mock(f"/move?file={D}&seconds={int(args.deadline) + 120}&then=continue")
    control("POST", "/commands", {"command": "jump", "position": 100})
    zf = wait(lambda: (lambda z: z if z.get("status") == ERROR else None)(state()), args.deadline + 30, 2)
    check(f"error after the deadline ({args.deadline:.0f} s)", zf is not None, json.dumps(state())[:200])
    check("message names file_moving", "file_moving" in ((zf or {}).get("message") or ""), json.dumps(zf)[:300])
    s, view = control("GET", "/view")
    check("stays in playback with Try Again", element(view, "retry") is not None,
          json.dumps([e["id"] for e in view.get("elements", [])])[:300])
    f = element(view, "error") or {}
    check("sentence \"still being moved on the server\"", "still being moved" in (f.get("details") or ""), json.dumps(f, ensure_ascii=False)[:300])
    check("exit gave_up counted", motion().get("gave_up", 0) == gave_up0 + 1, json.dumps(motion())[:300])
    n503 = len([x for x in file_history("stream") if x["status"] == 503])
    check("no loop while waiting (at most 1 fetch per second)", 1 <= n503 <= args.deadline + 5, str(n503))
    mock("/move/end")
    control("POST", "/view", {"activate": "retry"})
    z6 = plays_from(95, 30)
    check("Try Again: plays at the position", z6 is not None and (z6.get("position") or 0) < 160, json.dumps(state())[:200])

control("POST", "/commands", {"command": "stop"})
mock("/move/end")
# The demo server has no playback position for the title; the UI tests expect the Continue Watching row as in the catalog
time.sleep(2)
request(f"{args.server}/api/v2/progress/{T}", "DELETE", token=args.server_token)
print("Findings:", len(failures))
sys.exit(1 if failures else 0)
