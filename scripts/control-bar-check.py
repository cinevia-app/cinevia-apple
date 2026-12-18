#!/usr/bin/env python3
"""Control bar during playback: hides after a few seconds without input and comes back with an input.

    scripts/control-bar-check.py [--device "Engine-Test Apple TV 4K"]     # build and install the app first

Two starts against the demo server: (1) through the control API (start_playback), (2) with the launch argument
`-title tit-2104` (like -open without control). It reads the element `control_bar_visible` from get_view
(text yes/no, details: "blendet aus in … s", the app's German detail text). An input here is `reveal: controls`
(the same path as a swipe, click or Play/Pause on the remote). Pause keeps the bar, resume hides it again.
"""
import argparse, importlib.util, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("completeness", os.path.join(HERE, "control-completeness.py"))
completeness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(completeness)

# Detail texts of the element control_bar_visible (AppFacade.swift, German)
HIDES = "blendet aus"
STAYS = "remains"


def bar(run, step):
    a = run.call("get_view", step=step) or {}
    e = run.element(a, "control_bar_visible") or {}
    return e.get("text"), e.get("details") or "", a


def check_hiding(run, how):
    t, d, _ = bar(run, "%s: shortly after the start" % how)
    run.check("%s: bar visible, hiding scheduled" % how, t == "yes" and HIDES in d, "%s %s" % (t, d))
    time.sleep(6.5)
    t, d, a = bar(run, "%s: after 6.5 s" % how)
    z = run.call("get_state", step="%s: state" % how) or {}
    run.check("%s: hidden after 6.5 s" % how, t == "no" and "controls" not in (a.get("revealed") or []),
              "%s %s %s; %s at %s of %s" % (t, d, a.get("revealed"), z.get("status"), z.get("position"), z.get("duration")))


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--device", default="Engine-Test Apple TV 4K", help="simulator name or UDID")
    p.add_argument("--port", type=int, default=47896)
    p.add_argument("--demo-port", type=int, default=8799)
    a = p.parse_args()
    completeness.restart_demo(a.demo_port)
    completeness.restart_app(a.device, a.port, "bar")
    time.sleep(2)
    app = completeness.App("http://127.0.0.1:%d" % a.port, "bar")
    app.load_routes()
    run = completeness.Run(app, "rest", os.path.join(completeness.ROOT, "build", "demo", "server.log"))
    r = run.call
    r("connect_server", {"address": "http://127.0.0.1:%d" % a.demo_port})
    lines = len(open(run.demo_log, errors="replace").read().splitlines())
    r("pair_server", {})
    r("pair_server", {"code": run.pairing_code(lines)}, step="pair_server (code)")
    # (1) Start through the control API; tit-2201 is longer than the episodes (demo media about 10 s each, avoid the end before hiding)
    r("start_playback", {"title_id": "tit-2104", "file_id": "dat-2104"})
    check_hiding(run, "control")
    run.view(reveal=["controls"])
    t, d, _ = bar(run, "after input")
    run.check("Input brings the bar back", t == "yes" and HIDES in d, "%s %s" % (t, d))
    r("control_playback", {"command": "pause"})
    time.sleep(1)
    t, d, _ = bar(run, "while paused")
    run.check("Pause: bar stays", t == "yes" and STAYS in d, "%s %s" % (t, d))
    r("control_playback", {"command": "stop"})
    # (2) Start with -title (launched without control commands, the control API only reads)
    subprocess.run(["xcrun", "simctl", "terminate", a.device, completeness.BUNDLE], stderr=subprocess.DEVNULL)
    subprocess.run(["xcrun", "simctl", "launch", a.device, completeness.BUNDLE, "-control-port", str(a.port), "-control-token",
                    "bar", "-title", "tit-2104", "-file", "dat-2104", "-AppleLanguages", "(de)"], check=True, stdout=subprocess.DEVNULL)
    for _ in range(80):
        z = None
        try:
            z = app.http("GET", completeness.API + "/state")[1]
        except Exception:
            pass
        # get_state keeps the protocol's playback status values
        if isinstance(z, dict) and z.get("status") == "playing":
            break
        time.sleep(0.25)
    # -title resumes at the Continue Watching position of the first start; the demo medium is only 10 s long. A seek
    # through the control API is no input (the bar does not reschedule).
    r("control_playback", {"command": "jump", "position": 0}, step="-title: to the start")
    check_hiding(run, "-title")
    r("control_playback", {"command": "stop"})
    r("forget_server")
    failures = [x for x in run.results if not x[3]]
    for x in run.results:
        print("%s %-45s %s" % ("ok     " if x[3] else "FAILURE", x[1][:45], x[4][:300]))
    print("%d steps, %d failures" % (len(run.results), len(failures)))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
