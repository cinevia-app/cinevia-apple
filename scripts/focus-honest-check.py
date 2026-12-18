#!/usr/bin/env python3
"""tvOS: `get_view.focus` after `activate` (docs/offen.md 1t (3), 1u (7); job Engine 44, item 3).

Activating via the control API does not move the focus engine. Up to build 9 `focus` named the activated element
afterwards, and a focus request that did not arrive went without a hint. tvOS simulator only.

Before:
    scripts/demo-server.sh --background
    scripts/image-sources-mock.py &                        # port 8792: the first source has links
    scripts/focus-honest-check.py --sim <udid> [--image <png>]

Checks on the server page (server_state):
- `activate source_links:<id>` expands, `focus` stays what it was before (not the button).
- A focus request on a text line (`links:<id>`, not focusable) reports "Focus on … not set".
- A focus request on the button arrives (without a hint, `focus` = button); afterwards `activate` of the same button
  leaves `focus` there, and a request on a text line reports the hint again with the button as focus.
"""
import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--sim", required=True, help="tvOS simulator")
a.add_argument("--mock", default="http://127.0.0.1:8792")
a.add_argument("--port", default="47899")
a.add_argument("--token", default="t")
a.add_argument("--image", help="Screenshot after the focus request on the button (the app's endpoint)")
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


if request(args.mock + "/api/v2/server", token="demo")[0] != 200:
    sys.exit("Mock not reachable: scripts/image-sources-mock.py")
subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
time.sleep(1.5)
subprocess.run(["xcrun", "simctl", "launch", args.sim, APP, "-server", args.mock, "-server-token", "demo",
                "-control-port", args.port, "-control-token", args.token, "-setup-hints", "off",
                "-profile-picker", "off"], capture_output=True)
for _ in range(120):
    if st("GET", "/view")[1].get("screen") == "library":
        break
    time.sleep(0.5)
s, v = st("POST", "/view", {"screen": "server_state"})
check("server_state", s == 200, f"{s}")
q = None
for _ in range(40):
    # list_sources passes the server's source entries on under "items"
    q = next((x for x in st("GET", "/server/sources")[1].get("items", []) if x.get("links")), None)
    if q:
        break
    time.sleep(0.5)
if not q:
    sys.exit("no source with links (mock?)")
button, line = f"source_links:{q['id']}", f"links:{q['id']}"
time.sleep(1)
before = st("GET", "/view")[1].get("focus")
print(f"Focus before: {before}")

s, v = st("POST", "/view", {"activate": button})
# The element text is the control view's own text ("Links ausblenden" = hide links)
expanded = any(e.get("id") == button and e.get("text") == "Links ausblenden" for e in v.get("elements", []))
check("activate expands", s == 200 and expanded, f"{s} {v.get('error')}")
check("focus after activate is not the activated button", v.get("focus") != button or before == button, str(v.get("focus")))
check("focus after activate as before", v.get("focus") == before, f"{v.get('focus')} instead of {before}")

s, v = st("POST", "/view", {"focus": line})
h = v.get("hint") or ""
check("Focus request on a text line: hint not set", s == 200 and h.startswith(f"Focus on {line} not set"), h)

s, v = st("POST", "/view", {"focus": button})
check("Focus request on the button arrives", s == 200 and v.get("focus") == button and not v.get("hint"),
      f"{v.get('focus')} {v.get('hint')}")
if args.image:
    s, png = request(B + "/screenshot", token=args.token, raw=True)
    if s == 200 and isinstance(png, bytes):
        os.makedirs(os.path.dirname(os.path.abspath(args.image)), exist_ok=True)
        open(args.image, "wb").write(png)
        print(f"Image {os.path.relpath(args.image)}")

s, v = st("POST", "/view", {"activate": button})
check("activating the focused button: focus stays there", s == 200 and v.get("focus") == button, str(v.get("focus")))
s, v = st("POST", "/view", {"focus": line})
h = v.get("hint") or ""
check("then text line: hint with the button as focus", h == f"Focus on {line} not set (not focusable); focus is {button}.", h)

print(f"\n{counted[0]} checks, {len(errors)} errors")
sys.exit(1 if errors else 0)
