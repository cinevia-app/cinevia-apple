#!/usr/bin/env python3
"""Check picture in picture against the Mac app (the iOS simulator cannot do picture in picture; iPhone: docs/device-test.md).

    scripts/pip-check.py [--app build/dd-mac/Build/Products/Debug/Cinevia.app]   # build the app first

Flow: demo server, Mac app fresh (-without-server, control with token), pair, play a title, then
get_picture_in_picture/set_picture_in_picture (on, off), button frame_in_frame in the view, diagnose (smoothing idles
during picture in picture), pause in the picture in picture window shows in the state. The app is quit at the end.
"""
import argparse, importlib.util, json, os, subprocess, sys, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("completeness", os.path.join(HERE, "control-completeness.py"))
completeness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(completeness)


def quit_mac_app():
    # Only the Mac app (by path); "pkill -x Cinevia" would also hit the app in the iOS simulator
    subprocess.run(["pkill", "-f", "/Debug/Cinevia.app/Contents/MacOS/Cinevia"], stderr=subprocess.DEVNULL)


def restart_mac_app(path, port, token):
    quit_mac_app()
    time.sleep(1)
    # Started directly so the app's log (stdout) ends up in build/pip-app.log
    log = open(os.path.join(completeness.ROOT, "build", "pip-app.log"), "w")
    subprocess.Popen([os.path.join(path, "Contents", "MacOS", "Cinevia"), "-without-server", "-control-port", str(port),
                      "-control-token", token, "-AppleLanguages", "(de)"], stdout=log, stderr=subprocess.STDOUT)
    for _ in range(60):
        try:
            urllib.request.urlopen("http://127.0.0.1:%d%s/health" % (port, completeness.API), timeout=2)
            break
        except Exception:
            time.sleep(0.5)
    else:
        sys.exit("Mac app does not answer on port %d" % port)
    # Picture in picture needs the display layer in a window; the app opens it by itself with launch arguments too
    time.sleep(2)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--app", default=os.path.join(completeness.ROOT, "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
    p.add_argument("--port", type=int, default=47894)
    p.add_argument("--demo-port", type=int, default=8798)
    a = p.parse_args()
    completeness.restart_demo(a.demo_port)
    restart_mac_app(a.app, a.port, "pip")
    app = completeness.App("http://127.0.0.1:%d" % a.port, "pip")
    app.load_routes()
    run = completeness.Run(app, "rest", os.path.join(completeness.ROOT, "build", "demo", "server.log"))
    r = run.call
    try:
        r("connect_server", {"address": "http://127.0.0.1:%d" % a.demo_port})
        lines = len(open(run.demo_log, errors="replace").read().splitlines())
        r("pair_server", {})
        r("pair_server", {"code": run.pairing_code(lines)}, step="pair_server (code)")
        b = r("get_picture_in_picture", step="get_picture_in_picture without playback")
        run.check("Mac: supported, not possible without playback", b and b.get("supported") and not b.get("possible"), str(b))
        r("set_picture_in_picture", {"on": True}, expected=(409,), step="set_picture_in_picture without playback (409)")
        r("start_playback", {"title_id": "tit-2102", "file_id": "dat-2102"})
        for _ in range(40):
            b = r("get_picture_in_picture", step="get_picture_in_picture (waiting for possible)")
            if b and b.get("possible"):
                break
            time.sleep(0.25)
        run.check("Mac: possible once the video plays", b and b.get("possible"), str(b))
        a1 = run.view()
        run.check("Element frame_in_frame", run.element(a1, "frame_in_frame") is not None, str(run.ids(a1))[:300])
        b = r("set_picture_in_picture", {"on": True}, step="set_picture_in_picture on")
        run.check("Picture in picture on", b and b.get("active"), str(b))
        d = r("diagnose", step="diagnose during picture in picture")
        text = json.dumps(d, ensure_ascii=False).lower()
        # Engine diagnostics: smoothingProblem "idle during picture in picture", or no active smoothing at all
        smoothing = (d or {}).get("activeSmoothing")
        run.check("Smoothing idles or is off", d is not None and ("picture in picture" in text or not smoothing
                  or str(smoothing).lower() == "off"), json.dumps(d, ensure_ascii=False)[:300])
        a1 = run.view()
        run.check("Element shows active", (run.element(a1, "frame_in_frame") or {}).get("details") == "active", str(run.element(a1, "frame_in_frame")))
        r("control_playback", {"command": "pause"})
        z = r("get_state", step="state after pause in picture in picture")
        run.check("Pause during picture in picture", z and z.get("status") == "paused", str(z)[:200])
        r("control_playback", {"command": "next"})
        b = r("set_picture_in_picture", {"on": False}, step="set_picture_in_picture off")
        run.check("Picture in picture off", b and not b.get("active"), str(b))
        run.view(activate="frame_in_frame")
        b = r("get_picture_in_picture", step="get_picture_in_picture after the button")
        run.check("Button frame_in_frame switches on", b and b.get("active"), str(b))
        r("control_playback", {"command": "stop"}, step="stop also ends picture in picture")
        time.sleep(1.5)
        b = r("get_picture_in_picture", step="get_picture_in_picture after stop")
        run.check("No picture in picture after stop", b and not b.get("active"), str(b))
        r("forget_server")
    finally:
        quit_mac_app()
    failures = [x for x in run.results if not x[3]]
    for x in run.results:
        print("%s %-45s %s" % ("ok     " if x[3] else "FAILURE", x[1][:45], x[4][:300]))
    print("%d steps, %d failures" % (len(run.results), len(failures)))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
