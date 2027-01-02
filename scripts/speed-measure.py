#!/usr/bin/env python3
"""Start and navigation speed on a real device: launches a Debug or Release-Test build many times with `-speed`
(App/Shared/Speed.swift) and prints median and 95th percentile per milestone.

    scripts/speed-measure.py -g <UDID> [-H testmac] [-n 20] [--titles 8] [--label before] [-o out.json]

The first -n launches measure the start only; one more launch with --titles opens titles and changes sections.
Two devices can be measured at the same time (one call each). The app stays installed and its data untouched.
"""
import argparse, json, math, os, shlex, statistics, subprocess, sys, tempfile, time, uuid

p = argparse.ArgumentParser()
p.add_argument("-g", "--device", required=True)
p.add_argument("-H", "--host", default="local", help="Mac where devicectl runs (ssh target)")
p.add_argument("-n", type=int, default=20)
p.add_argument("--wait", type=float, default=3.5, help="seconds after which the app writes its line")
p.add_argument("--titles", type=int, default=8)
p.add_argument("--label", default="")
p.add_argument("--bundle", default="software.juergenkoller.cinevia")
p.add_argument("-o", "--out")
a = p.parse_args()
run = a.label + "-" + uuid.uuid4().hex[:8]


def host(cmd, limit=40):
    line = " ".join(map(shlex.quote, cmd))
    c = cmd if a.host == "local" else ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", a.host, line]
    try:
        return subprocess.run(c, capture_output=True, text=True, timeout=limit)
    except subprocess.TimeoutExpired:
        return subprocess.CompletedProcess(c, 124, "", "timeout")


def launch(wait, *more):
    r = host(["xcrun", "devicectl", "device", "process", "launch", "--terminate-existing", "--device", a.device, a.bundle, "--",
              "-speed", "-speed-wait", str(wait), "-speed-label", run, *more])
    if r.returncode:
        print("launch failed:", (r.stderr or r.stdout).strip()[-400:], file=sys.stderr)
    return r.returncode == 0


def collect():
    """All lines of this run; the last one per launch counts"""
    got = {}
    for folder in ("Documents", "Library/Caches"):
        remote = f"/tmp/speed-{run}.jsonl"
        r = host(["xcrun", "devicectl", "device", "copy", "from", "--device", a.device, "--domain-type", "appDataContainer",
                  "--domain-identifier", a.bundle, "--source", f"{folder}/Diagnostics/speed.jsonl", "--destination", remote])
        if r.returncode:
            continue
        text = host(["cat", remote]).stdout
        host(["rm", "-f", remote])
        for line in text.splitlines():
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if d.get("label") == run:
                got[d["launch"]] = d
    return list(got.values())


def row(name, v):
    v = sorted(x for x in v if x is not None)
    if not v:
        return None
    p95 = v[max(0, math.ceil(0.95 * len(v)) - 1)]
    print(f"  {name:28} n={len(v):3}  median {statistics.median(v):7.0f}  p95 {p95:7.0f}  max {v[-1]:7.0f} ms")
    return {"n": len(v), "median": statistics.median(v), "p95": p95, "max": v[-1]}


ok = 0
for i in range(a.n):
    ok += launch(a.wait)
    time.sleep(a.wait + 1.0)
if a.titles:
    launch(a.wait, "-speed-titles", str(a.titles))
    time.sleep(a.wait + 1 + a.titles * 2.2 + 10)
lines = collect()
start = [d for d in lines if not d["openings"]]
nav = [d for d in lines if d["openings"]]
print(f"{a.label or 'run'} {a.device}: {ok}/{a.n} launches, {len(start)} lines, {lines[0]['tiles'] if lines else 0} tiles")
res = {"label": a.label, "device": a.device, "raw": lines, "start": {}, "nav": {}}
for m in ("app_init", "app_ready", "window", "library", "tile", "header_title", "header_image", "focus", "images"):
    res["start"][m] = row(m, [d["marks"].get(m) for d in start])
res["start"]["gap"] = row("longest main thread gap", [d["start_gap_ms"] for d in start])
changed = sum(len(d["headers"]) > 1 for d in start)
print(f"  header title changed in {changed} of {len(start)} launches")
res["start"]["header_changed"] = changed
for d in nav:
    res["nav"]["open"] = row("open title", [x["ms"] for x in d["openings"]])
    res["nav"]["open_gap"] = row("open title, longest gap", [x["gap_ms"] for x in d["openings"]])
    for name in ("movies", "series", "library", "start"):
        res["nav"][name] = row("section " + name + ", longest gap", [x["gap_ms"] for x in d["sections"] if x["section"] == name])
if a.out:
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    json.dump(res, open(a.out, "w"), indent=1)
sys.exit(0 if start else 1)
