#!/usr/bin/env python3
"""Measure the first opening of Settings > Jobs (stall from app session 34, offen.md 1l (4)).

Starts the app in the simulator (simctl, built debug state from a UI test run), pairs it through -server with the
convert mock, creates a convert job like the tests do (control API POST /jobs, optionally the DVD's detail page
first), opens Settings > Jobs through the control API and measures how long the main thread does not answer
afterwards: the control API serves every request on the main thread, so every response time of GET /state measures
how long it was busy. Plus the app's own measurement (`diagnose.jobs_open`: ms from the first evaluation of the view
until it appears, evaluations of body). Output JSON (open_ms, longest_pause_ms, pauses over 250 ms, appearing);
exit 1 if open_ms, a pause or the appearing is above --limit.

    scripts/demo-server.sh --background
    scripts/convert-mock.py --step 3 &
    scripts/jobs-open-measure.py --device <udid> [--detail-page] [--repeat 3] [--limit 1000]
"""
import argparse
import json
import subprocess
import sys
import time
import urllib.error
import urllib.request

P = argparse.ArgumentParser(description=__doc__.splitlines()[0])
P.add_argument("--device", required=True, help="UDID of the simulator (the app must be installed)")
P.add_argument("--server", default="http://127.0.0.1:8795", help="convert mock")
P.add_argument("--port", type=int, default=47897)
P.add_argument("--token", default="m")
P.add_argument("--detail-page", action="store_true", help="open the detail page of tit-2005 first (path of the iOS audit)")
P.add_argument("--via", choices=["screen", "button"], default="screen",
               help="screen: settings and jobs in one step (navigate screen=jobs); button: settings first, the jobs "
                    "button 2 s later (navigate activate=jobs, like by hand)")
P.add_argument("--target", default="jobs", help="page of the settings (screen or button): jobs, server_state, …")
P.add_argument("--without-job", action="store_true", help="do not create a job")
P.add_argument("--repeat", type=int, default=1, help="restart the app and measure this many times")
P.add_argument("--observe", type=float, default=6, help="seconds after opening during which to measure")
P.add_argument("--limit", type=float, default=0, help="exit 1 if a pause is longer (ms)")
P.add_argument("--sample", type=float, default=0, help="sample the app for this many seconds after opening (one file per run)")
P.add_argument("--folder", default="build", help="folder for the samples")
P.add_argument("--output", help="the app's output (stdout/stderr) into this file, per run with -<n>")
P.add_argument("--arguments", default="", help="further launch arguments of the app, separated by spaces")
A = P.parse_args()
BUNDLE = "software.juergenkoller.cinevia"


def request(method, path, body=None, timeout=30):
    r = urllib.request.Request("http://127.0.0.1:%d/api/v2%s" % (A.port, path), method=method,
                               data=json.dumps(body).encode() if body is not None else None)
    r.add_header("Authorization", "Bearer " + A.token)
    if body is not None:
        r.add_header("Content-Type", "application/json")
    t = time.monotonic()
    try:
        with urllib.request.urlopen(r, timeout=timeout) as a:
            d = a.read()
            return a.status, json.loads(d or b"{}"), (time.monotonic() - t) * 1000
    except urllib.error.HTTPError as f:
        d = f.read()
        try:
            j = json.loads(d)
        except ValueError:
            j = {"raw": d[:200].decode("utf-8", "replace")}
        return f.code, j, (time.monotonic() - t) * 1000


def post_mock(path):
    r = urllib.request.Request(A.server + path, method="POST", data=b"")
    urllib.request.urlopen(r, timeout=10).read()


def wait_control():
    for _ in range(60):
        try:
            s, j, _ = request("GET", "/server", timeout=3)
            if s == 200 and any(x.get("paired") for x in j.get("servers", [])):
                return True
        except (OSError, urllib.error.URLError):
            pass
        time.sleep(0.5)
    return False


def port_free():
    import socket
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", A.port)) != 0


def one_run(n):
    # The port is the same for all simulators (the Mac's loopback): if the app still runs in another simulator,
    # its control API would answer
    if not port_free():
        return {"run": n, "error": "port %d in use (app in another simulator?)" % A.port}
    post_mock("/mock/reset?hold=1")
    args = ["-server", A.server, "-server-token", "demo", "-setup-hints", "off",
            "-control-port", str(A.port), "-control-token", A.token] + A.arguments.split()
    out = ["--stdout=%s-%d.txt" % (A.output, n), "--stderr=%s-%d.txt" % (A.output, n)] if A.output else []
    subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process"] + out + [A.device, BUNDLE] + args,
                   check=True, capture_output=True)
    if not wait_control():
        return {"run": n, "error": "control API unreachable or not paired"}
    time.sleep(1.5)
    if A.detail_page:
        request("POST", "/view", {"title_id": "tit-2005"})
        time.sleep(2)
    job = None
    if not A.without_job:
        s, j, _ = request("POST", "/jobs", {"title_id": "tit-2005"})
        job = j.get("job_id") if s in (200, 201) else "error %d %s" % (s, j)
    time.sleep(1)
    probe = None
    if A.sample > 0:
        pid = subprocess.run(["pgrep", "-f", "Devices/%s/.*/Cinevia.app/Cinevia( |$)" % A.device], capture_output=True,
                             text=True).stdout.split()
        if pid:
            file = "%s/jobs-sample-%d.txt" % (A.folder, n)
            probe = subprocess.Popen(["sh", "-c", "sleep 0.3; sample %s %g 1 -file %s > %s.log 2>&1" % (pid[0], A.sample, file, file)])
    if A.via == "button":
        request("POST", "/view", {"screen": "settings"})
        time.sleep(2)
        s, j, opening = request("POST", "/view", {"activate": A.target})
    else:
        s, j, opening = request("POST", "/view", {"screen": A.target})
    result = {"run": n, "job": job, "open_status": s, "open_ms": round(opening)}
    if s != 200:
        result["open_error"] = j.get("detail") or j.get("code")
    pauses, longest = [], 0
    end = time.monotonic() + A.observe
    while time.monotonic() < end:
        t0 = time.monotonic()
        s2, j2, ms = request("GET", "/state", timeout=120)
        if s2 == 503:
            ms = (time.monotonic() - t0) * 1000
        longest = max(longest, ms)
        if ms > 250:
            pauses.append({"after_ms": round((t0 - end + A.observe) * 1000), "ms": round(ms), "status": s2})
        time.sleep(0.05)
    if probe:
        probe.wait()
    s3, j3, _ = request("GET", "/view")
    s4, j4, _ = request("GET", "/diagnostics")
    result.update(longest_pause_ms=round(longest), pauses=pauses,
                  screen=j3.get("screen"), elements=len(j3.get("elements", [])),
                  appearing=j4.get("jobs_open") if s4 == 200 else None)
    return result


runs = []
for i in range(A.repeat):
    runs.append(one_run(i + 1))
    subprocess.run(["xcrun", "simctl", "terminate", A.device, BUNDLE], capture_output=True)
    time.sleep(1)
print(json.dumps(runs, ensure_ascii=False, indent=1))


def duration(r):
    e = [x.get("ms", 0) for x in (r.get("appearing") or [])]
    return max([r.get("longest_pause_ms", 0), r.get("open_ms", 0)] + e[-1:])


bad = [r for r in runs if "error" in r or duration(r) > A.limit > 0]
sys.exit(1 if bad else 0)
