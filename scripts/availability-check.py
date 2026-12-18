#!/usr/bin/env python3
"""Check unavailable titles against the convert mock (job Engine 11, point 1): file gone, file back.

The running app (control API) is connected to the mock in front of the demo server:

    scripts/demo-server.sh --background
    scripts/convert-mock.py --port 8794 &
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8794 -server-token demo -control-port 47896 -control-token t -setup-hints aus
    scripts/availability-check.py [--title tit-2001] [--mock http://127.0.0.1:8794]

Flow: add the title to the watchlist, set progress on the server (PUT /progress, token of the demo server like the
app); file gone (disc image missing) -> list_unavailable names the title with its reason, the detail page shows
not_available, playing is 409 title unavailable and does not request the stream; the other two reasons appear the
same way. Only the file gone (list and negotiation do not know yet): the stream gets 404, playing ends with 409
title unavailable, and nobody asks again (the mock's counter stays). File back: id, progress and watchlist unchanged,
playing works again. Exit 0 = everything as expected.

The reasons come from the server and pass through the app (protocol v1 German, v2 English); the checks accept both.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--title", default="tit-2001")
a.add_argument("--mock", default="http://127.0.0.1:8794", help="convert mock")
a.add_argument("--server-token", default="demo")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
T = args.title
failures = []

# Error code of the app for an unavailable title (contract: title_unavailable; Availability.swift: title_not_available)
TITLE_UNAVAILABLE = ("title_unavailable", "title_not_available")


def request(url, m="GET", k=None, token=None):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=60) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}


def control(m, p, k=None):
    return request(B + p, m, k, args.token)


def mock(p, k=None, m="POST"):
    return request(args.mock + p, m, k)[1]


def server(p, m="GET", k=None):
    """Media server through the mock (protocol v2)"""
    return request(args.mock + "/api/v2" + p, m, k, token=args.server_token)


def check(text, ok, extra=""):
    print(("ok     " if ok else "FAILURE") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        failures.append(text)


def progress():
    s, f = server(f"/progress/{T}")
    return round(f.get("position", -1)) if s == 200 else None


def element(view, eid):
    return next((e for e in view.get("elements", []) if e["id"] == eid), None)


mock("/mock/reset")
s, _ = control("GET", "/server")
check("Control API reachable", s == 200, str(s))
control("POST", "/view", {"screen": "library"})
control("PUT", "/watchlist", {"title_id": T, "watchlisted": True})
now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
s, f = server(f"/progress/{T}", "PUT", {"position": 4, "duration": 6420, "watched": False, "changed_at": now})
pos_before = progress()
check("Progress set", pos_before == 4, f"{s} {pos_before}")

# File gone
for reason in ["being_copied", "source_unreachable", "disc_image_missing"]:
    mock("/mock/gone", {"title_id": T, "reason": reason})
    s, n = control("GET", "/unavailable")
    e = next((x for x in n.get("items", []) if x["title_id"] == T), None)
    check(f"list_unavailable names {T} with {reason}", s == 200 and e is not None and e.get("reason") == reason, json.dumps(n)[:300])
    check(f"Count {reason}", n.get("count") == 1 and n.get("per_reason", {}).get(reason) == 1, json.dumps(n.get("per_reason")))
s, v = control("POST", "/view", {"title_id": T})
el = element(v, "not_available")
check("Detail page shows not_available (disc image missing)", el is not None and el.get("details") == "disc_image_missing",
      json.dumps(el))
s, v = control("POST", "/view", {"screen": "not_playable"})
check("Screen not_playable with an entry", v.get("screen") == "not_playable" and element(v, f"not_playable:{T}") is not None,
      json.dumps(v)[:300])
control("POST", "/view", {"screen": "library"})
before_404 = mock("/mock/status", m="GET").get("stream_404", {})
s, f = control("POST", "/playback", {"title_id": T})
check("Play: 409 title unavailable", s == 409 and f.get("code") in TITLE_UNAVAILABLE, f"{s} {json.dumps(f)[:200]}")
check("no stream requested", mock("/mock/status", m="GET").get("stream_404", {}) == before_404)
s, m = control("GET", "/watchlist")
check("Watchlist keeps the title", any(x["title_id"] == T for x in m.get("items", [])))
check("Progress stays", progress() == pos_before, f"{progress()} instead of {pos_before}")

# File back
mock("/mock/back", {"title_id": T})
s, n = control("GET", "/unavailable")
check("back: list_unavailable empty", s == 200 and n.get("count") == 0, json.dumps(n)[:200])
s, v = control("POST", "/view", {"title_id": T})
check("Detail page without notice", element(v, "not_available") is None)
s, z = control("POST", "/playback", {"title_id": T, "position": pos_before})
check("playable again, same id", s == 200 and z.get("title_id") == T, f"{s} {json.dumps(z)[:200]}")

time.sleep(3)
control("POST", "/commands", {"command": "stop"})
time.sleep(1)

# Only the file gone (list and negotiation do not know yet): stream 404, no new attempt
mock("/mock/gone", {"title_id": T, "reason": "disc_image_missing", "stream_only": True})
s, f = control("POST", "/playback", {"title_id": T})
check("Stream 404: play 409 title unavailable", s == 409 and f.get("code") in TITLE_UNAVAILABLE, f"{s} {json.dumps(f)[:200]}")
z1 = sum(mock("/mock/status", m="GET").get("stream_404", {}).values())
time.sleep(10)
z2 = sum(mock("/mock/status", m="GET").get("stream_404", {}).values())
s, w = control("GET", "/state")
check("Stream 404 arrived", z1 >= 1, str(z1))
check("no new attempt after 404", z2 == z1, f"{z1} -> {z2}")
check("Playback stopped with an error", w.get("status") == "error", json.dumps(w)[:200])
print("       Requests with 404:", z2, "| Message:", (w.get("message") or "")[:140])
control("POST", "/commands", {"command": "stop"})
mock("/mock/back", {})
control("PUT", "/watchlist", {"title_id": T, "watchlisted": False})
print("Findings:", len(failures))
sys.exit(1 if failures else 0)
