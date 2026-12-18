#!/usr/bin/env python3
"""Check self-update on the app's server page (job Engine 19, point 3), against the mock.

    scripts/demo-server.sh --background
    scripts/update-mock.py --step 2.5 --restart 4 &
    scripts/update-check.py --sim <udid> [--mock http://127.0.0.1:8791]

Flow: the app starts against the mock (version 0.3.0, offered 0.3.1). get_server_status and get_server_update
show the offer; the screen server_state has state, "Check now" and "Install" (activate gives 409, only after
confirmation on the screen). Check now sets last_checked. Install with a wrong version 409 version mismatch,
with the offered 0.3.1: running; the page follows the run (steps, restart with port closed, restart_waiting),
afterwards done with version 0.3.1, get_server_status shows 0.3.1 and no offer any more. Without the permission
manage (mock --without-manage, a second mock needed) this does not check; the completeness run does (403).
Exit 0 = everything as expected.

The values of the update run (state, mode, step, error codes) come from the server (protocol v2) and pass
through the app.
"""
import argparse, json, subprocess, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--sim", required=True, help="simulator UDID")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--mock", default="http://127.0.0.1:8791", help="update mock")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
APP = "software.juergenkoller.cinevia"
failures = []

# Values of the update run (protocol v2) and error codes of the control API
AVAILABLE = ("available",)
RUNNING = ("running",)
DONE = ("done",)
FAILED = ("failed",)
AUTOMATIC = ("automatic",)
STEP_LOAD = ("load",)
STEP_RESTART = ("restart",)
VERSION_MISMATCH = ("version_mismatch",)
NO_UPDATE = ("no_update",)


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
    except OSError:
        return 0, {}


def control(m, p, k=None):
    return request(B + p, m, k, args.token)


def check(text, ok, extra=""):
    print(("ok     " if ok else "FAILURE") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        failures.append(text)


def ids(v):
    return [e["id"] for e in v.get("elements", [])]


request(args.mock + "/mock/reset", "POST", {})
port = args.mock.rsplit(":", 1)[1]
subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP, "-server", f"http://127.0.0.1:{port}",
                "-server-token", "demo", "-control-port", args.port, "-control-token", args.token, "-setup-hints", "off"],
               capture_output=True, text=True)
for _ in range(60):
    if control("GET", "/server")[0] == 200:
        break
    time.sleep(0.5)
time.sleep(3)

# Payload keys of get_server_status / get_server_update as ServerPage.swift and ServerUpdate.swift write them
s, sv = control("GET", "/server/status")
ak = sv.get("update") or {}
check("get_server_status: version 0.3.0, update available 0.3.1", s == 200 and sv.get("version") == "0.3.0"
      and ak.get("available_according_to_server") == "0.3.1", json.dumps(sv)[:300])
s, a1 = control("GET", "/server/update")
check("get_server_update: available 0.3.1, mode automatic, may_install", s == 200 and a1.get("snapshot") == "present"
      and (a1.get("available") or {}).get("version") == "0.3.1" and a1.get("mode") in AUTOMATIC
      and a1.get("may_install") is True and a1.get("state") in AVAILABLE, json.dumps(a1)[:300])
s, v = control("POST", "/view", {"screen": "server_state"})
time.sleep(1.5)
s, v = control("GET", "/view")
check("Screen server_state: state, check now, install",
      all(i in ids(v) for i in ("update_state", "update_check", "update_install")), str(ids(v))[:300])
s, _ = control("POST", "/view", {"activate": "update_install"})
check("activate update_install: 409 (only after confirmation)", s == 409, str(s))
s, _ = control("POST", "/view", {"activate": "update_check"})
s, a2 = control("GET", "/server/update")
check("Check now: last_checked set", bool(a2.get("last_checked")), json.dumps(a2)[:200])
s, f = control("POST", "/server/update/install", {"version": "9.9.9"})
check("install 9.9.9: 409 version mismatch", s == 409 and f.get("code") in VERSION_MISMATCH, f"{s} {f}")
s, e = control("POST", "/server/update/install", {"version": "0.3.1"})
check("install 0.3.1: running, followed", s == 200 and e.get("state") in RUNNING and e.get("tracked") is True, f"{s} {json.dumps(e)[:300]}")

steps, restart_seen, end, last = [], False, time.time() + 90, {}
while time.time() < end:
    time.sleep(0.7)
    # Read without reloading: state of the page on the screen (get_server_status only loads /server)
    s, sv = control("GET", "/server/status")
    last = sv.get("update") or {}
    if last.get("step") and (not steps or steps[-1] != last["step"]):
        steps.append(last["step"])
    restart_seen |= last.get("restart_waiting") is True
    if last.get("state") in DONE + FAILED and not last.get("tracked"):
        break
check("Steps seen (load ... restart)", any(x in steps for x in STEP_LOAD) and any(x in steps for x in STEP_RESTART), str(steps))
check("Restart: server briefly gone (restart_waiting)", restart_seen)
check("End: done, version 0.3.1", last.get("state") in DONE and last.get("version") == "0.3.1", json.dumps(last)[:300])
s, sv = control("GET", "/server/status")
check("get_server_status afterwards: version 0.3.1, no offer", sv.get("version") == "0.3.1"
      and (sv.get("update") or {}).get("available_according_to_server") is None, json.dumps(sv)[:300])
s, f = control("POST", "/server/update/install", {"version": "0.3.1"})
check("install afterwards: 409 no update", s == 409 and f.get("code") in NO_UPDATE, f"{s} {f}")

print(f"\n{len(failures)} failures" + (": " + "; ".join(failures) if failures else ""))
sys.exit(1 if failures else 0)
