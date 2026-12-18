#!/usr/bin/env python3
"""TMDB section of the server page (job Engine 43, item 2) in the running app, via the control API.

Before:
    scripts/demo-server.sh --background                         # knows tmdb_key since submodule 26959f1
    scripts/convert-mock.py --without-tmdb --port 8794 &        # server before session 65
    scripts/tmdb-check.py [--mac <Cinevia.app>] [--sim <udid>]

Checks:
- Against the mock --without-tmdb (server without the setting): no tmdb_* on server_state, the page as before.
- Against the demo server: tmdb_state "empty", tmdb_save only on the screen (409, nothing set), tmdb_remove
  missing; after a key from outside (PATCH at the demo server) and reloading "set" with origin api, tmdb_remove
  removes it (afterwards not set on the server, "empty" again in the app). Image of the page.
The demo server is the submodule's example server (protocol v2).
"""
import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--mac", default=os.path.join(HERE, "..", "build", "dd-47", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS or tvOS simulator instead of the Mac app")
a.add_argument("--mock", default="http://127.0.0.1:8794", help="convert-mock.py --without-tmdb")
a.add_argument("--demo", default="http://127.0.0.1:8799")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--image", default=os.path.join(HERE, "..", "build", "check-47", "tmdb.png"))
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
APP = "software.juergenkoller.cinevia"
errors = []
counted = [0]


def request(url, m="GET", k=None, token=None, raw=False):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=30) as x:
            d = x.read()
            return x.status, (d if raw else json.loads(d or b"{}"))
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, ConnectionError, TimeoutError):
        return 0, {}


def st(m, p, k=None):
    return request(B + p, m, k, args.token)


def check(text, ok, extra=""):
    counted[0] += 1
    print(("ok    " if ok else "ERROR ") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        errors.append(text)


def launch(server):
    start = ["-server", server, "-server-token", "demo", "-control-port", args.port, "-control-token", args.token,
             "-setup-hints", "off", "-profile-picker", "off"]
    if args.sim:
        subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP] + start, capture_output=True)
    else:
        subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
        time.sleep(1)
        subprocess.run(["open", "-n", "-a", os.path.abspath(args.mac), "--args"] + start, check=True)
    for _ in range(60):
        if st("GET", "/server/status")[0] == 200:
            break
        time.sleep(0.5)


def elements(wait_for=None, absent=False, seconds=10):
    """Elements of server_state; with wait_for until the id is (not) there"""
    end = time.time() + seconds
    while True:
        e = {x.get("id"): x for x in st("GET", "/view")[1].get("elements", [])}
        if wait_for is None or ((wait_for in e) != absent) or time.time() > end:
            return e
        time.sleep(0.3)


def server_page():
    s, z = st("POST", "/view", {"screen": "server_state"})
    check("server_state opened", s == 200, f"{s} {z}")


def demo_set():
    return request(args.demo + "/api/v2/settings", token="demo")[1].get("tmdb_key_set")


# 1. Server without the setting (mock --without-tmdb): none of it
if request(args.mock + "/api/v2/settings", token="demo")[0] != 200:
    sys.exit("Mock not reachable: scripts/convert-mock.py --without-tmdb --port 8794")
launch(args.mock)
server_page()
e = elements("backup_daily")
check("Server without TMDB: backup present (settings read)", "backup_daily" in e, ", ".join(sorted(e))[:300])
check("Server without TMDB: no tmdb_*", not any(k.startswith("tmdb") for k in e), ", ".join(k for k in e if k.startswith("tmdb")))

# 2. Demo server (session 65)
if demo_set():
    request(args.demo + "/api/v2/settings", "PATCH", {"tmdb_key": None}, "demo")
launch(args.demo)
server_page()
e = elements("tmdb_state")
# Element texts are the control view's own (AppFacade: "set" or "empty")
check("tmdb_state empty", e.get("tmdb_state", {}).get("text") == "empty", json.dumps(e.get("tmdb_state")))
check("tmdb_save present, not enabled (screen only)", e.get("tmdb_save", {}).get("enabled") is False,
      json.dumps(e.get("tmdb_save")))
check("tmdb_remove missing without a key", "tmdb_remove" not in e)
s, z = st("POST", "/view", {"activate": "tmdb_save"})
check("activate tmdb_save: 409, nothing set", s == 409 and demo_set() is False, f"{s} {z}")


def image():
    """Image of the app (own endpoint). tvOS scrolls to the focus; Mac shows only the main window, iOS the top of the page."""
    st("POST", "/view", {"focus": "tmdb_remove"})
    time.sleep(1.5)
    s, png = request(B + "/screenshot", token=args.token, raw=True)
    if s == 200 and isinstance(png, bytes):
        os.makedirs(os.path.dirname(args.image), exist_ok=True)
        open(args.image, "wb").write(png)
        print(f"Image {os.path.relpath(args.image)}")


# Key from outside (like the setup in the browser), then reload
s, _ = request(args.demo + "/api/v2/settings", "PATCH", {"tmdb_key": "0123456789abcdef0123456789abcdef"}, "demo")
check("Demo server: key set (PATCH from outside)", s == 200 and demo_set() is True, str(s))
st("POST", "/view", {"screen": "settings"})
time.sleep(0.5)
server_page()
e = elements("tmdb_remove")
check("tmdb_state set, origin api", e.get("tmdb_state", {}).get("text") == "set"
      and "api" in (e.get("tmdb_state", {}).get("details") or ""), json.dumps(e.get("tmdb_state")))
check("tmdb_remove present and enabled", e.get("tmdb_remove", {}).get("enabled") is True, json.dumps(e.get("tmdb_remove")))
image()
s, z = st("POST", "/view", {"activate": "tmdb_remove"})
check("activate tmdb_remove 200", s == 200, f"{s} {z}")
check("Demo server: not set afterwards", demo_set() is False, str(demo_set()))
e = elements("tmdb_remove", absent=True)
check("afterwards tmdb_state empty, tmdb_remove gone", e.get("tmdb_state", {}).get("text") == "empty" and "tmdb_remove" not in e,
      json.dumps(e.get("tmdb_state")))

print(f"\n{counted[0]} checks, {len(errors)} errors")
sys.exit(1 if errors else 0)
