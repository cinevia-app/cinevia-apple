#!/usr/bin/env python3
"""Count the app's requests to the server (job Engine 10, step 4; abgleich.md 16).

Drives the running app through the library via the control API: opens three titles and two series and goes back each
time, and compares the requests per pattern (diagnose: request_limit.requests) with upper limits. Before, every way
back reloaded watchlist and continue watching (up to 60 GET /titles at once), followed by 429 on watchlist and
episodes.

    DEMO_RATE_LIMIT=2 DEMO_PORT=8793 scripts/demo-server.sh --background
    xcrun simctl launch --terminate-running-process <sim> software.juergenkoller.cinevia \\
        -server http://127.0.0.1:8793 -server-token demo -control-port 47896 -control-token t
    scripts/requests-check.py [--port 47896] [--token t] [-v]

Cold start (job Engine 11, item 3): with --cold-start <simulator> the script terminates the app, launches it again
against --server and evaluates the first seconds: requests in the first second, duplicate queries, 429 and given up
ones, the order (diagnose: startup_sequence) and whether continue watching, genres and watchlist are in the library
when the server has something for them (no gaps after 429). Measured on 10.11.2026 against the demo server with
2 requests/s: before 15 queries in the first 150 ms (catalog, genres, progress and /ich twice), 15 times 429,
one given up.

    scripts/requests-check.py --cold-start <sim> [--server http://127.0.0.1:8793]

Two rounds: the first fills the caches (and catches up on what failed at the limit during launch), the second is
evaluated. Measured on 10.11.2026 (iOS simulator): before 46 requests per round (watchlist 5, progress 10, progress
per title 9; against the watchlist mock without a watchlist), afterwards against the demo server with 2 requests/s in
the second round 7 (watchlist 1, progress 1, progress per title 3), 0 given up.
The request patterns are the server's paths (protocol v1, as the app requests them).
Exit 0 = all limits kept, 1 = a limit exceeded.
"""
import argparse, json, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("-v", action="store_true", help="Show the history of the last 40 requests")
a.add_argument("--cold-start", metavar="SIM", help="Relaunch the app in the simulator and evaluate the launch")
a.add_argument("--server", default="http://127.0.0.1:8793", help="Server for --cold-start (token demo)")
a.add_argument("--wait", type=float, default=25, help="Seconds after launch until the evaluation")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"


def st(m, p, k=None):
    r = urllib.request.Request(B + p, method=m, data=json.dumps(k).encode() if k is not None else None,
                               headers={"Authorization": f"Bearer {args.token}", "Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=60) as x:
        return json.loads(x.read() or b"{}")


def cold_start():
    import subprocess
    sim, bundle = args.cold_start, "software.juergenkoller.cinevia"
    subprocess.run(["xcrun", "simctl", "terminate", sim, bundle], stderr=subprocess.DEVNULL)
    time.sleep(6)  # the server's limit recovers (burst full again)
    subprocess.run(["xcrun", "simctl", "launch", sim, bundle, "-server", args.server, "-server-token", "demo",
                    "-control-port", args.port, "-control-token", args.token, "-setup-hints", "off"],
                   check=True, stdout=subprocess.DEVNULL)
    t0 = time.time()
    while time.time() - t0 < 20:
        try:
            st("GET", "/servers")
            break
        except Exception:
            time.sleep(0.2)
    time.sleep(max(0, args.wait - (time.time() - t0)))
    d = st("GET", "/diagnostics")
    # Request limit state as the app writes it (CineviaControl RequestLimit.Status, camelCase keys)
    g = d.get("request_limit") or {}
    history = g.get("history", [])

    def sec(z):
        h, m, s_ = z.split()[0].split(":")
        return int(h) * 3600 + int(m) * 60 + float(s_)
    begin = sec(history[0]) if history else 0
    first = [z.split(" ", 1)[1] for z in history if sec(z) - begin < 1.0]
    duplicate = sorted({m for m in first if first.count(m) > 1 and "{id}" not in m})
    print("Cold start against", args.server)
    print("\n".join("  " + z for z in history))
    print("Startup sequence:", ", ".join(d.get("startup_sequence", [])))
    print(f"first second: {len(first)} requests, {len(set(first))} different; duplicate: {', '.join(duplicate) or '-'}")
    print(f"429: {g.get('rejections')}, given up: {g.get('givenUp')}")
    # Rows of the library against what the server has
    def server(p):
        # The same token as the app: slowly and wait after 429, otherwise the script itself would hit the limit
        for _ in range(5):
            time.sleep(0.8)
            r = urllib.request.Request(args.server + "/api/v2" + p, headers={"Authorization": "Bearer demo"})
            try:
                with urllib.request.urlopen(r, timeout=30) as x:
                    return json.loads(x.read() or b"{}")
            except urllib.error.HTTPError as e:
                if e.code != 429:
                    raise
                time.sleep(float(e.headers.get("Retry-After") or 1.5))
        raise RuntimeError("429 " + p)
    time.sleep(1.5)
    ids = [e["id"] for e in st("GET", "/view").get("elements", [])]
    expected = {}
    try:
        # Direct reads from the demo server (example server of the submodule, protocol v2)
        expected["continue_watching:"] = any(not f.get("watched") and f.get("position", 0) > 5 for f in server("/progress").get("items", []))
        expected["genre:"] = bool(server("/genres").get("items"))
        expected["watchlist:"] = bool(server("/lists/watchlist").get("items"))
    except Exception as e:
        print("Server not readable:", e)
    gaps = [k for k, should in expected.items() if should and not any(i.startswith(k) for i in ids)]
    print("Rows:", ", ".join(f"{k.rstrip(':')} {'present' if any(i.startswith(k) for i in ids) else ('empty' if not should else 'MISSING')}"
                             for k, should in expected.items()))
    errors = []
    if gaps:
        errors.append("Gaps: " + ", ".join(gaps))
    if g.get("givenUp"):
        errors.append(f"{g.get('givenUp')} requests given up")
    if duplicate:
        errors.append("duplicate in the first second: " + ", ".join(duplicate))
    if errors:
        print("FINDINGS:\n  " + "\n  ".join(errors))
        sys.exit(1)
    print("ok")
    sys.exit(0)


if args.cold_start:
    cold_start()

for _ in range(30):
    try:
        if any(x.get("paired") for x in st("GET", "/servers").get("servers", [])):
            break
    except Exception:
        pass
    time.sleep(1)
else:
    sys.exit("App not paired or control API not reachable")
time.sleep(4)


def counters():
    return st("GET", "/diagnostics").get("request_limit") or {}


if "requests" not in counters():
    sys.exit("The app counts no requests (request_limit.requests missing): too old?")
ids = [e["id"] for e in st("POST", "/view", {"screen": "library"}).get("elements", [])]
titles = [i for i in ids if i.startswith("title:")][:3]
series = [i for i in ids if i.startswith("series:")][:2]


def run_round(name):
    before = counters()
    for k in titles + series:
        st("POST", "/view", {"activate": k})
        time.sleep(2)
        st("POST", "/view", {"activate": "back"})
        time.sleep(2)
    after = counters()
    a0, a1 = before.get("requests", {}), after.get("requests", {})
    diff = {k: a1.get(k, 0) - a0.get(k, 0) for k in a1 if a1.get(k, 0) != a0.get(k, 0)}
    print(f"{name}: {sum(diff.values())} requests, 429 {after.get('rejections', 0) - before.get('rejections', 0)}, "
          f"given up {after.get('givenUp', 0) - before.get('givenUp', 0)}")
    for k, v in sorted(diff.items(), key=lambda x: -x[1]):
        print("%4d %s" % (v, k))
    return diff, after.get("givenUp", 0) - before.get("givenUp", 0), after


print("Round:", ", ".join(titles + series))
# First round: fill the caches (titles, episodes); what failed at the limit during launch is caught up here.
# The second round is evaluated (settled).
run_round("Round 1 (warm-up)")
diff, given_up, after = run_round("Round 2")
if args.v:
    print("\n".join(after.get("history", [])))

nt, ns = len(titles), len(series)
# Server paths of protocol v2, as the app counts them
limits = {
    "GET /lists/watchlist": 1,          # at most once (older than 30 s), not per way back
    "GET /progress": 1,               # continue watching likewise
    "GET /progress/{id}": nt,         # once per title page
    "GET /series/{id}/episodes": ns,       # at most once per series
    "GET /files/{id}/chapters": 2 * nt, # once per version
}
errors = [f"{k}: {diff.get(k, 0)} > {g}" for k, g in limits.items() if diff.get(k, 0) > g]
if given_up:
    errors.append(f"{given_up} requests given up after 429")
print("429 since launch:", after.get("rejections"), "· given up since launch:", after.get("givenUp"))
if errors:
    print("TOO MANY REQUESTS:\n  " + "\n  ".join(errors))
    sys.exit(1)
print("ok")
