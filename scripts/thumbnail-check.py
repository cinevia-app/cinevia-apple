#!/usr/bin/env python3
"""Check the poster fallback from the thumbnail against the convert mock (job Engine 11, item 4).

    scripts/demo-server.sh --background
    scripts/convert-mock.py --port 8794 &
    scripts/thumbnail-check.py --sim <udid> [--title tit-2003] [--mock http://127.0.0.1:8794]

Flow: the mock takes the poster away from the title (list and detail without a path, image 404, thumbnail job
waiting); the simulator's disk forgets the title's poster, the app relaunches. Detail page: poster "none". Then the
queue open (Settings > Jobs), the thumbnail arrives (job done, path in list and detail): the app notices without a
relaunch, the detail page shows the image ("present"), and the mock saw a new image request.
Finally the overview with running_since and next_done. Exit 0 = everything as expected.
"""
import argparse, glob, json, os, shutil, subprocess, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--sim", required=True)
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--title", default="tit-2003")
a.add_argument("--mock", default="http://127.0.0.1:8794")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
T = args.title
APP = "software.juergenkoller.cinevia"
errors = []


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


def st(m, p, k=None):
    return request(B + p, m, k, args.token)


def mock(p, k=None, m="POST"):
    return request(args.mock + p, m, k)[1]


def check(text, ok, extra=""):
    print(("ok    " if ok else "ERROR ") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        errors.append(text)


def element(view, eid):
    return next((e for e in view.get("elements", []) if e["id"] == eid), None)


def poster_state(wait, expected):
    """Open the detail page and wait for the poster's state (the app's status text: "none", "da ...")"""
    end, d = time.time() + wait, None
    st("POST", "/view", {"title_id": T})
    while time.time() < end:
        _, v = st("GET", "/view")
        d = (element(v, "poster") or {}).get("details")
        if d and d.startswith(expected):
            return d
        time.sleep(0.5)
    return d


def image_requests():
    return mock("/mock/status", m="GET").get("preview", {}).get(T, {}).get("requests", 0)


mock("/mock/reset")
mock("/mock/without-poster", {"title_id": T})

# The simulator's disk: forget the title's poster (all servers) and URLSession's HTTP cache (it would keep the image
# of an earlier run for max-age), then relaunch
subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
data = subprocess.run(["xcrun", "simctl", "get_app_container", args.sim, APP, "data"], capture_output=True, text=True).stdout.strip()
removed = glob.glob(os.path.join(data, "Library/Caches/Poster/*/" + T + ".*")) if data else []
for f in removed:
    os.remove(f)
if data:
    shutil.rmtree(os.path.join(data, "Library/Caches", APP), ignore_errors=True)
print(f"      Disk: {len(removed)} files of {T} removed", flush=True)
port = args.mock.rsplit(":", 1)[1]
subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP, "-server", f"http://127.0.0.1:{port}",
                "-server-token", "demo", "-control-port", args.port, "-control-token", args.token, "-setup-hints", "off",
                "-AppleLanguages", "(en)"],
               capture_output=True, text=True)
for _ in range(60):
    if st("GET", "/servers")[0] == 200:
        break
    time.sleep(0.5)
time.sleep(3)

d = poster_state(10, "none")
check("without a poster: the detail page shows none", d == "none", str(d))
check("image requested at the server (404)", image_requests() >= 1, str(image_requests()))

s, v = st("POST", "/view", {"screen": "jobs"})
check("queue open", v.get("screen") == "jobs", json.dumps(v)[:200])
time.sleep(6)
before = image_requests()
mock("/mock/thumbnail", {"title_id": T})
time.sleep(8)  # the job list polls every 5 s while a job is waiting
_, jobs = st("GET", "/jobs")
# list_jobs passes the server's jobs on with their own field names and values (kind thumbnail, status done)
done = next((x for x in jobs.get("items", []) if x.get("kind") == "thumbnail" and x.get("title_id") == T), None)
check("thumbnail job done in the list", done is not None and done.get("status") == "done", json.dumps(done)[:200])

d = poster_state(10, "present")
check("the detail page shows the thumbnail", d is not None and d.startswith("present"), str(d))
check("new image request after the thumbnail", image_requests() > before, f"{before} -> {image_requests()}")
_, v = st("POST", "/view", {"screen": "library"})
h = v.get("hint") or ""
print("      Library:", h[-160:], flush=True)
# The library hint is the control view's own text ("n renewed")
check("counter renewed", " 0 renewed" not in h and "renewed" in h, h[-120:])

# Overview of the queue: running_since and next_done (the mock has job 2 running)
s, u = st("GET", "/transcoder/overview")
check("overview with running_since and next_done", s == 200 and "running_since" in u and "next_done" in u, json.dumps(u)[:300])
z = u.get("lines", [])
check("lines name both", any("running since" in x for x in z) and any("done around" in x for x in z),
      json.dumps(z, ensure_ascii=False))
print("      Lines:", " | ".join(z), flush=True)

mock("/mock/reset")
print("Findings:", len(errors))
sys.exit(1 if errors else 0)
