#!/usr/bin/env python3
"""Check the servers' capabilities (job Engine 23, point 3; checklist protocol 1.0.0 section 4).

The app offers findings, update and "Add source" only if the server can do them, and does not run into 404.
Against scripts/capabilities-mock.py (in front of the demo server) in all modes:

    scripts/demo-server.sh --background
    scripts/capabilities-mock.py &
    scripts/capabilities-check.py [--mac <Cinevia.app>] [--sim <udid>] [--mock http://127.0.0.1:8789]

Per mode: get_server_status (`capabilities`: per operation, origin, aus_404), get_source_findings,
get_server_update, screen server_state (button "Show findings", form "Add source", update) and the mock's counters:
how many requests went to missing routes (expected 0; in mode lie exactly one per operation, after that the app
learns). Exit 0 = everything as expected.

The app reports its capabilities with the protocol v2 operation names (ServerCapabilities.swift: findings, update,
sources_runtime, setup, angle, match_reason), the same names the mock counts with.
"""
import argparse, json, os, subprocess, sys, time, urllib.error, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--mac", default=os.path.join(HERE, "..", "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS or tvOS simulator instead of the Mac app")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--mock", default="http://127.0.0.1:8789", help="capabilities mock")
a.add_argument("--source", default="src-demo", help="source id for the findings")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
APP = "software.juergenkoller.cinevia"
failures = []

# Operation names of the app (ServerCapabilities.swift) and of the mock (protocol v2)
FINDINGS, UPDATE, SOURCES_RUNTIME = "findings", "update", "sources_runtime"
MOCK_NAME = {FINDINGS: "findings", UPDATE: "update", SOURCES_RUNTIME: "sources_runtime"}
# Origin of the capabilities (ServerCapabilities.Origin)
ORIGIN_LIST, ORIGIN_REFERENCE, ORIGIN_OLDER, ORIGIN_UNKNOWN = "list", "reference_version", "older", "unknown"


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
    except (urllib.error.URLError, ConnectionError):
        return 0, {}


def control(m, p, k=None):
    return request(B + p, m, k, args.token)


def check(text, ok, extra=""):
    print(("ok     " if ok else "FAILURE") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        failures.append(text)


def ids():
    control("POST", "/view", {"screen": "server_state"})
    time.sleep(2)
    return [e["id"] for e in control("GET", "/view")[1].get("elements", [])]


def mock(path, k=None):
    return request(args.mock + path, "POST" if k is not None else "GET", k)[1]


# Start the app against the mock
port = args.mock.rsplit(":", 1)[1]
start = ["-server", f"http://127.0.0.1:{port}", "-server-token", "demo", "-control-port", args.port, "-control-token",
         args.token, "-setup-hints", "off", "-profile-picker", "off"]
mock("/mock/mode", {"mode": "reference"})
if args.sim:
    subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP] + start, capture_output=True)
else:
    subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
    time.sleep(1)
    subprocess.run(["open", "-n", "-a", os.path.abspath(args.mac), "--args"] + start, check=True)
for _ in range(60):
    if control("GET", "/server/status")[0] == 200:
        break
    time.sleep(0.5)
time.sleep(2)


def set_mode(mode, **w):
    mock("/mock/mode", dict(mode=mode, **w))
    s, sv = control("GET", "/server/status")
    f = sv.get("capabilities") or {}
    return f.get("per") or {}, f


def run(name, mode, origin, offered, rejected_expected, **w):
    """offered: operations the app should offer (app names)"""
    print(f"\n--- {name} ---", flush=True)
    per, f = set_mode(mode, **w)
    check(f"{name}: get_server_status origin {origin}", f.get("origin") == origin, json.dumps(f))
    s, b = control("GET", f"/server/sources/findings?source={args.source}")
    if FINDINGS in offered:
        check(f"{name}: get_source_findings 200", s == 200, f"{s} {json.dumps(b)[:200]}")
    else:
        check(f"{name}: get_source_findings 409 not_supported", s == 409 and b.get("code") == "not_supported",
              f"{s} {json.dumps(b)[:200]}")
    s, ak = control("GET", "/server/update")
    want = "present" if UPDATE in offered else "not_supported"
    check(f"{name}: get_server_update snapshot {want}", s == 200 and ak.get("snapshot") == want, f"{s} {json.dumps(ak)[:200]}")
    # After the requests (mode lie only learns from the 404): what the app offers now
    s, sv = control("GET", "/server/status")
    f = sv.get("capabilities") or {}
    per = f.get("per") or {}
    for o in (FINDINGS, UPDATE, SOURCES_RUNTIME):
        check(f"{name}: {o} {'offered' if o in offered else 'not offered'}", per.get(o) is (o in offered), json.dumps(per))
    v = ids()
    check(f"{name}: findings button {'there' if FINDINGS in offered else 'gone'}",
          (f"source_findings:{args.source}" in v) is (FINDINGS in offered), str([i for i in v if "source" in i or "source" in i])[:300])
    check(f"{name}: add source {'there' if SOURCES_RUNTIME in offered else 'gone'}",
          ("source_create" in v) is (SOURCES_RUNTIME in offered), str([i for i in v if "source" in i or "source" in i])[:300])
    check(f"{name}: no error message about findings", not any(i.startswith("findings_message") for i in v), str(v)[:300])
    if UPDATE not in offered:
        check(f"{name}: update section gone", not any(i.startswith("update_") for i in v),
              str([i for i in v if i.startswith("update")]))
    z = mock("/mock/status")
    want_rejected = {MOCK_NAME[k]: n for k, n in rejected_expected.items()}
    check(f"{name}: requests to missing routes {want_rejected or 'none'}", (z.get("rejected") or {}) == want_rejected,
          json.dumps(z.get("rejected")))
    return f


ALL = {FINDINGS, UPDATE, SOURCES_RUNTIME}
run("Reference (sample server 0.3.0, without a list)", "reference", ORIGIN_REFERENCE, ALL, {})
run("Old server (cinevia-server 0.2.0)", "old", ORIGIN_OLDER, set(), {})
run("Foreign server without a list", "foreign", ORIGIN_UNKNOWN, set(), {})
# Claims 0.3.0 but does not know the routes: exactly one request per operation, then hidden
f = run("Server claims 0.3.0, routes missing", "lie", ORIGIN_REFERENCE, {SOURCES_RUNTIME}, {FINDINGS: 1, UPDATE: 1})
check("lie: aus_404 findings and update", sorted(f.get("off_404") or []) == sorted([UPDATE, FINDINGS]), json.dumps(f))
# Once more: the app does not ask again (counters stay 0 after the reset)
mock("/mock/reset", {})
control("GET", f"/server/sources/findings?source={args.source}")
control("GET", "/server/update")
ids()
check("lie, second time: no more requests", (mock("/mock/status").get("rejected") or {}) == {},
      json.dumps(mock("/mock/status")))
f = run("List in extensions: findings only", "list", ORIGIN_LIST, {FINDINGS}, {}, list=["findings"])
check("list: aus_404 cleared (the list applies)", not f.get("off_404"), json.dumps(f))
run("List in the field capabilities: all three", "list", ORIGIN_LIST, ALL, {},
    list=["findings", "update", "sources_runtime"], field=True)
# Server state 7b67be9 (job Engine 24, point 4): the Pi names twelve names, the demo server seven
f = run("Pi state 7b67be9: twelve names in extensions", "pi", ORIGIN_LIST, ALL, {})
per = f.get("per") or {}
check("pi: all six operations of the app (also setup, angle, match reason)",
      all(per.get(o) is True for o in (FINDINGS, UPDATE, SOURCES_RUNTIME, "setup", "angle", "match_reason")),
      json.dumps(per))
v = ids()
check("pi: notice 'Restored from the backup' visible", "backup_restored" in v,
      str([i for i in v if i.startswith("backup")]))
s, sv = control("GET", "/server/status")
w = (sv.get("backup") or {}).get("restored") or {}
check("pi: get_server_status backup.restored (snapshot, at, version, text)",
      w.get("snapshot") == "2026-11-10T02:30:04Z" and w.get("version") == "0.3.0" and bool(w.get("text")),
      json.dumps(w, ensure_ascii=False))
f = run("Demo server unchanged (sample server 7b67be9, seven names)", "passthrough", ORIGIN_LIST, ALL, {})
check("passthrough: setup named, angle and match reason not (sample server without the fields)",
      (f.get("per") or {}).get("setup") is True and (f.get("per") or {}).get("angle") is False, json.dumps(f.get("per")))
run("Back to the reference", "reference", ORIGIN_REFERENCE, ALL, {})
check("reference: no restore notice", "backup_restored" not in ids(), "")

print(f"\n{len(failures)} failures" + (": " + "; ".join(failures) if failures else ""))
sys.exit(1 if failures else 0)
