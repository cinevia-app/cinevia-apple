#!/usr/bin/env python3
"""Display mode in the diagnostics: diagnose returns under "display" the mode, measured frame rate, HDR state and the
display criteria the app set for the video.

    scripts/display-check.py [--device "Engine-Test Apple TV 4K"]     # build and install the app first

Against the demo server: before playback (no criteria), during (criteria with frame rate and dynamic range of the
video), after the stop (criteria gone again). The simulator has no HDMI output: switches stays 0 and
adjust_allowed is whatever the simulator reports; on a device it is the setting "Match Frame Rate".
Output: the object "display" per request, then the checks.
"""
import argparse, importlib.util, json, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("completeness", os.path.join(HERE, "control-completeness.py"))
completeness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(completeness)


def display(run, step):
    d = run.call("diagnose", {}, step="diagnose " + step) or {}
    a = d.get("display") or {}
    print("%-12s %s" % (step, json.dumps(a, sort_keys=True, ensure_ascii=False)))
    return a


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--device", default="Engine-Test Apple TV 4K", help="simulator name or UDID")
    p.add_argument("--port", type=int, default=47897)
    p.add_argument("--demo-port", type=int, default=8799)
    a = p.parse_args()
    completeness.restart_demo(a.demo_port)
    completeness.restart_app(a.device, a.port, "display")
    time.sleep(2)
    app = completeness.App("http://127.0.0.1:%d" % a.port, "display")
    app.load_routes()
    run = completeness.Run(app, "rest", os.path.join(completeness.ROOT, "build", "demo", "server.log"))
    r = run.call
    before = display(run, "before")
    time.sleep(1.5)
    before = display(run, "before+1.5s")
    # Keys of the display diagnostics as DisplayMode.swift writes them (mode.width, criteria.frame_rate)
    run.check("Mode with width and height", (before.get("mode") or {}).get("width", 0) > 0, str(before))
    run.check("Frame rate measured", 20 < (before.get("measured_hz") or 0) < 130, str(before.get("measured_hz")))
    run.check("HDR state read", "hdr_active" in before and "edr_current" in before, str(before))
    run.check("Without playback no criteria", "criteria" not in before, str(before.get("criteria")))

    r("connect_server", {"address": "http://127.0.0.1:%d" % a.demo_port})
    lines = len(open(run.demo_log, errors="replace").read().splitlines())
    r("pair_server", {})
    r("pair_server", {"code": run.pairing_code(lines)}, step="pair_server (code)")
    r("start_playback", {"title_id": "tit-2104", "file_id": "dat-2104"})
    time.sleep(2)
    w = display(run, "playback")
    k = w.get("criteria") or {}
    run.check("Playback: criteria set", k.get("frame_rate", 0) > 0 and k.get("dynamic_range") in ("sdr", "hdr10", "hlg", "dolby_vision"), str(k))
    run.check("Playback: criteria at the display manager", w.get("criteria_set") is True, str(w.get("criteria_set")))
    run.check("Playback: no switch pending", w.get("switch_running") is False, str(w.get("switch_running")))
    r("control_playback", {"command": "stop"})
    time.sleep(1)
    n = display(run, "after stop")
    run.check("After stop: criteria withdrawn", "criteria" not in n and n.get("criteria_set") is False, str(n))
    r("forget_server")
    failures = [x for x in run.results if not x[3]]
    for x in run.results:
        print("%s %-45s %s" % ("ok     " if x[3] else "FAILURE", x[1][:45], x[4][:300]))
    print("%d steps, %d failures" % (len(run.results), len(failures)))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
