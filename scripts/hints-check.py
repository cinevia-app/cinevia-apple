#!/usr/bin/env python3
"""New optional fields from server session 65 in the running app (job Engine 44, point 1), through the control API.

Before:
    scripts/demo-server.sh --background
    scripts/image-sources-mock.py &                        # port 8792: unreadable, runtime hints
    scripts/hints-check.py [--mac <Cinevia.app>] [--sim <udid>] [--image <png>]

Checks:
- Server page: the first source shows unreadable files (143) with the note on permissions, in `get_view`
  (`unreadable:<id>`) and in `list_sources` (`unreadable`, `not_readable_text`); the other sources do not.
- Detail page tit-2006: runtime evidence without a verdict with the hint "other variant" (`runtime_other_variant`),
  the text names the minutes and the cut ("Longer cut: super duper cut"), values in minutes (102 min against 90 min).
- Detail page tit-2008: runtime evidence matches, hint "parts" (`runtime_parts`): "2 parts run 90 min together",
  the value of this file (45 min) against 90 min.
- Detail page tit-2001 and tit-2002: the backdrop credit (server session 66) as `image_credits_background` (Commons
  with author and license, TMDB with its attribution); tit-2003 without a backdrop has no such line.
- Against the demo server directly (without the mock): no `unreadable:*`, no runtime hint (server before that).

The app's texts are localized (UI language of the machine): the checks compare codes, numbers and server data, not
the wording.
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
a.add_argument("--mac", default=os.path.join(HERE, "..", "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS or tvOS simulator instead of the Mac app")
a.add_argument("--mock", default="http://127.0.0.1:8792", help="image-sources-mock.py")
a.add_argument("--demo", default="http://127.0.0.1:8799")
a.add_argument("--port", default="47898")
a.add_argument("--token", default="t")
a.add_argument("--image", help="screenshot of the detail page tit-2006 (the app's endpoint)")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
APP = "software.juergenkoller.cinevia"
# Hint codes of the runtime evidence (server message codes, protocol/messages.md)
HINT_OTHER_CUT = "runtime_other_variant"
HINT_PARTS = "runtime_parts"
failures = []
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


def control(m, p, k=None):
    return request(B + p, m, k, args.token)


def check(text, ok, extra=""):
    counted[0] += 1
    print(("ok     " if ok else "FAILURE") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        failures.append(text)


def unreadable_text(text):
    """Localized note on unreadable files: names the count first (ServerPageStore.unreadableText)"""
    return isinstance(text, str) and text.startswith("143 ") and len(text) > 20


def hint_part(details):
    """Part of the evidence details after " · hint ": "<code> <text in the app's language>" (AppFacade.swift)"""
    return details.split(" · hint ", 1)[1] if " · hint " in details else ""


def minutes_in_order(details, first, second):
    """Value and comparison value of the runtime evidence: "<first> min" before "<second> min" """
    a, b = details.find(f"{first} min"), details.find(f"{second} min")
    return 0 <= a < b


def launch(server):
    start = ["-server", server, "-server-token", "demo", "-control-port", args.port, "-control-token", args.token,
             "-setup-hints", "off", "-profile-picker", "off"]
    if args.sim:
        # Terminate first and wait until the port is free: if the new instance starts while the old one still holds it,
        # its control API only listens once the port is free (since build 11 a new attempt every second, up to 10 s)
        subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
        for _ in range(40):
            if control("GET", "/server/status")[0] == 0:
                break
            time.sleep(0.25)
        time.sleep(1)
        subprocess.run(["xcrun", "simctl", "launch", args.sim, APP] + start, capture_output=True)
    else:
        subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
        time.sleep(1)
        subprocess.run(["open", "-n", "-a", os.path.abspath(args.mac), "--args"] + start, check=True)
    for _ in range(60):
        if control("GET", "/server/status")[0] == 200:
            break
        time.sleep(0.5)
    for _ in range(60):
        if control("GET", "/view")[1].get("screen") == "library":
            break
        time.sleep(0.5)


def elements(condition, seconds=15):
    """Elements of the view as soon as condition(e) holds (or after the time limit)"""
    end = time.time() + seconds
    while True:
        e = {x.get("id"): x for x in control("GET", "/view")[1].get("elements", [])}
        if condition(e) or time.time() > end:
            return e
        time.sleep(0.3)


def runtime_evidence(e):
    # Element text is the evidence field as the app decodes it (protocol field name)
    for k, x in e.items():
        if k and k.startswith("evidence:") and x.get("text") == "runtime":
            return x
    return None


def detail(title_id):
    s, z = control("POST", "/view", {"title_id": title_id})
    check(f"Detail page {title_id} opened", s == 200, f"{s} {z}")
    return elements(lambda e: runtime_evidence(e) is not None and "match" in e)


def sources_page():
    s, z = control("POST", "/view", {"screen": "server_state"})
    check("server_state opened", s == 200, f"{s} {z}")


for target in (args.mock, args.demo):
    if request(target + "/api/v2/server", token="demo")[0] != 200:
        sys.exit(f"{target} unreachable (demo-server.sh --background, image-sources-mock.py)")

# 1. With the mock
launch(args.mock)
sources_page()
e = elements(lambda e: any(k.startswith("unreadable:") for k in e if k))
nl = {k: x for k, x in e.items() if k and k.startswith("unreadable:")}
check("exactly one source with unreadable files", len(nl) == 1, ", ".join(nl))
x = next(iter(nl.values()), {})
check("Text with count and note on permissions", unreadable_text(x.get("text")), x.get("text"))
check("details unreadable 143", x.get("details") == "unreadable 143", x.get("details"))
q = control("GET", "/server/sources")[1].get("items", [])
with_count = [y for y in q if "unreadable" in y]
check("list_sources: unreadable 143 only at the first source",
      len(with_count) == 1 and with_count[0].get("unreadable") == 143 and q and q[0] is with_count[0], json.dumps(with_count)[:200])
check("list_sources: not_readable_text, the same as on the screen", bool(with_count)
      and unreadable_text(with_count[0].get("not_readable_text")) and with_count[0].get("not_readable_text") == x.get("text"))

# Details of the evidence element (AppFacade.swift): verdict, value against comparison value, " · hint <code> <text>".
# The verdict for "no comparison" and the words around the values are app wording: checked are codes, numbers and the
# server's data instead.
e = detail("tit-2006")
b = runtime_evidence(e) or {}
d = b.get("details") or ""
check("tit-2006: runtime without a verdict", d and not d.startswith(("matches", "does not match")), d)
check("tit-2006: values in minutes (102 against 90)", minutes_in_order(d, 102, 90), d)
check("tit-2006: hint other variant with minutes and percent",
      hint_part(d).startswith(HINT_OTHER_CUT + " ") and "12 min (13 %)" in hint_part(d), d)
check("tit-2006: cut in the text", "super duper cut" in hint_part(d), d)
if args.image:
    control("POST", "/view", {"focus": next(k for k, v in e.items() if v is b) if b else "match"})
    time.sleep(1.5)
    s, png = request(B + "/screenshot", token=args.token, raw=True)
    if s == 200 and isinstance(png, bytes):
        os.makedirs(os.path.dirname(os.path.abspath(args.image)), exist_ok=True)
        open(args.image, "wb").write(png)
        print(f"Image {os.path.relpath(args.image)}")

e = detail("tit-2008")
b = runtime_evidence(e) or {}
d = b.get("details") or ""
check("tit-2008: runtime matches", d.startswith("matches"), d)
check("tit-2008: this file 45 min against 90 min", minutes_in_order(d, 45, 90), d)
h = hint_part(d)
check("tit-2008: sum of the parts readable (2 parts, 90 min)", h.startswith(HINT_PARTS + " ")
      and " 2 " in h and "90 min" in h, d)

# Backdrop credit (server session 66, submodule b0b6f07; the demo catalog names it at tit-2001 and tit-2002).
# The prefix ("Background: ") is localized; author, license and source come from the server's data (ImageCredits.swift).
TMDB_NOTE = " · This product uses the TMDB API but is not endorsed or certified by TMDB."
for tid, expected in (("tit-2001", " Mara Beispiel · CC BY-SA 4.0 · Wikimedia Commons"),
                      ("tit-2002", " TMDB" + TMDB_NOTE)):
    control("POST", "/view", {"title_id": tid})
    e = elements(lambda e: "image_credits_background" in e and "match" in e)
    x = e.get("image_credits_background") or {}
    check(f"{tid}: image_credits_background", (x.get("text") or "").endswith(expected), json.dumps(x, ensure_ascii=False)[:300])
control("POST", "/view", {"title_id": "tit-2003"})
e = elements(lambda e: "match" in e)
check("tit-2003 (without backdrop): no image_credits_background", "match" in e and "image_credits_background" not in e)

# 2. Demo server directly (knows neither)
launch(args.demo)
sources_page()
e = elements(lambda e: any(k.startswith("source:") for k in e if k))
check("Demo server: sources loaded", any(k.startswith("source:") for k in e if k))
check("Demo server: no unreadable files", not any(k.startswith("unreadable:") for k in e if k))
e = detail("tit-2006")
d = (runtime_evidence(e) or {}).get("details") or ""
check("Demo server: tit-2006 runtime in minutes, without hint", "90 min" in d and " · hint " not in d, d)

# Quit the instance: otherwise it holds the control port, and a later run (PathTests, same port 47898; the simulator
# shares the Mac's loopback) talks to it instead of its own app (docs/offen.md 1w (1))
if args.sim:
    subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
else:
    subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)

print(f"\n{counted[0]} checks, {len(failures)} failures")
sys.exit(1 if failures else 0)
