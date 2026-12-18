#!/usr/bin/env python3
"""Check state restoration in the tvOS simulator: terminate and relaunch via simctl, checks via the control API.

    scripts/demo-server.sh --background
    scripts/restore-check.py [--device <UDID>] [--app build/dd-tv/.../Cinevia.app]

Flow: launch the app (-restore an), open the detail page tit-2005, play tit-2002, pause at 6 s, terminate the app
(like tvOS throwing it out of memory), relaunch: path library > tit-2005 back again, card "Resume at 0:06?", resume
plays tit-2002 from 6 s. Second relaunch after resume and back: no card. Third pass: card, "Library"
closes it, the view stays.
"""
import argparse, json, subprocess, sys, time, urllib.request

BUNDLE = "software.juergenkoller.cinevia"
PORT, TOKEN = 47895, "t"
errors = []


def call(method, path, data=None):
    r = urllib.request.Request("http://127.0.0.1:%d/api/v2%s" % (PORT, path), method=method,
                               data=json.dumps(data).encode() if data is not None else None,
                               headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=40) as a:
            return json.loads(a.read() or b"{}")
    except urllib.error.HTTPError as e:
        return {"status": e.code, "error": e.read().decode()[:200]}


def check(name, ok, detail=""):
    print(("ok    " if ok else "ERROR ") + " " + name + ("" if ok else "  " + str(detail)[:300]))
    if not ok:
        errors.append(name)


def launch(a):
    subprocess.run(["xcrun", "simctl", "terminate", a.device, BUNDLE], capture_output=True)
    subprocess.run(["xcrun", "simctl", "launch", a.device, BUNDLE, "-server", a.server, "-server-token", "demo",
                    "-control-port", str(PORT), "-control-token", TOKEN, "-setup-hints", "off",
                    "-restore", "on"], check=True, capture_output=True)
    for _ in range(60):
        time.sleep(0.5)
        try:
            call("GET", "/view")
            break
        except Exception:
            pass
    time.sleep(3)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--device", default="booted")
    p.add_argument("--server", default="http://127.0.0.1:8799")
    p.add_argument("--app", default="build/dd-tv/Build/Products/Debug-appletvsimulator/Cinevia.app")
    # Large library (Engine 33, item 3): against DEMO_SYNTHETIC=10000 with --server http://127.0.0.1:8780
    # --title tit-s8000 (detail page deep in the catalog) --play tit-0001
    p.add_argument("--title", default="tit-2005", help="Detail page that should come back")
    p.add_argument("--play", default="tit-2002", help="Title that pauses at 6 s")
    a = p.parse_args()
    subprocess.run(["xcrun", "simctl", "install", a.device, a.app], check=True)
    detail_screen = "title"

    # 1. Establish the state
    launch(a)
    call("POST", "/view", {"screen": "library"})
    time.sleep(1)
    v = call("POST", "/view", {"title_id": a.title})
    check("Detail page", v.get("screen") == detail_screen, v.get("path"))
    z = call("POST", "/playback", {"title_id": a.play})
    check("Playback of the play title", z.get("status") == "playing", z)
    call("POST", "/commands", {"command": "jump", "position": 6})
    call("POST", "/commands", {"command": "pause"})
    time.sleep(6.5)
    w = call("GET", "/diagnostics").get("restore", {})
    g = w.get("saved_playback") or {}
    check("saved: play title at 6 s, path with detail page", g.get("title_id") == a.play and 5 <= g.get("position", 0) <= 7
          and "title:" + a.title in w.get("saved_path", []), w)

    # 2. Terminate (like tvOS) and relaunch
    launch(a)
    v = call("GET", "/view")
    check("Relaunch: card resume at 0:06?", v.get("screen") == "restore"
          and any(e["id"] == "restore" and "0:06" in e.get("text", "") for e in v.get("elements", [])), v)
    w = call("GET", "/diagnostics").get("restore", {})
    check("Relaunch: path library > detail page restored", w.get("restored") == ["library", "title:" + a.title], w)
    v = call("POST", "/view", {"activate": "restore_resume"})
    time.sleep(2)
    z = call("GET", "/state")
    check("Resume: play title from 6 s", z.get("title_id") == a.play and 5 <= z.get("position", 0) <= 9, z)
    call("POST", "/commands", {"command": "stop"})
    time.sleep(1.5)

    # 3. After closing (back): no card, the view is back
    launch(a)
    v = call("GET", "/view")
    check("closed, then relaunch: no card, detail page", v.get("screen") == detail_screen
          and v.get("path", [])[-1:] == ["title:" + a.title], v.get("screen") or v)

    # 4. Interrupted, card, "Library"
    call("POST", "/playback", {"title_id": a.play})
    call("POST", "/commands", {"command": "jump", "position": 7})
    call("POST", "/commands", {"command": "pause"})
    time.sleep(6.5)
    launch(a)
    v = call("POST", "/view", {"activate": "restore_library"})
    time.sleep(1)
    v = call("GET", "/view")
    check("Library: card closed, the view stays (detail page)", v.get("screen") == detail_screen, v.get("screen") or v)
    launch(a)
    v = call("GET", "/view")
    check("after library and relaunch: no card any more", v.get("screen") != "restore", v.get("screen"))

    print("%d errors" % len(errors))
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
