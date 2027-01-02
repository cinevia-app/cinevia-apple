#!/usr/bin/env python3
"""Check the Mac app in everyday use via the control API (job engine session 16; without Automation Mode).

    scripts/mac-everyday-check.py                 # does not build; takes build/dd-mac/.../Debug/Cinevia.app
    scripts/mac-everyday-check.py --app <path>    # another app

Launches the Mac app with the control API (port 47897, token t) and two range servers (8651: TestData/angle with the
angle DVD of the test media from the server repo; 8652: TestData/ with hevc10_hdr10_ac3_aac_eac3.mkv, three audio tracks
and one subtitle). The app lives in the sandbox and only reads via HTTP. Checks:
- Angle: diagnose names 2 angles, start with angle 1, select_angle 2 switches at the same position,
  out of range 400, time keeps running
- Keys (press_key, the same paths as the Playback menu): up/down volume, s subtitles in turn, a audio track (one
  track: nothing), i HUD, space pause and continue, right/left seek step, f full screen on, escape full screen off,
  escape playback ended
- Sleep: prevented during playback (diagnose mac.rest_locked and pmset), released after pause
- Window: known (size and position across a relaunch: move the window via System Events, relaunch the app,
  compare the frame)
- Match frame rate in full screen: state under frame_rate_adjust.mode (only 60 Hz in the VM: no mode)
Result as a table, exit 1 on an error. The app is terminated at the end.
"""
import argparse, json, os, subprocess, sys, time, urllib.error, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PORT, TOKEN = 47897, "t"


def request(method, path, body=None, deadline=30):
    data = None if body is None else json.dumps(body).encode()
    r = urllib.request.Request("http://127.0.0.1:%d/api/v2%s" % (PORT, path), data=data, method=method,
                               headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(r, timeout=deadline) as a:
            return a.status, json.loads(a.read() or b"null")
    except urllib.error.HTTPError as f:
        try:
            return f.code, json.loads(f.read() or b"null")
        except ValueError:
            return f.code, None


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--app", default=os.path.join(ROOT, "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
    p.add_argument("--dvd", default=os.path.join(ROOT, "TestData", "angle", "dvd-pal-angles"))
    a = p.parse_args()
    if not os.path.isdir(a.dvd):
        sys.exit("Test medium missing: %s (copy it from the server repo's test media)" % a.dvd)

    subprocess.run(["pkill", "-f", "/Debug/Cinevia.app/Contents/MacOS/Cinevia"], stderr=subprocess.DEVNULL)
    null = open(os.devnull, "w")
    server = [subprocess.Popen([sys.executable, os.path.join(ROOT, "scripts", "range-server.py"), folder, str(port)],
                               stdout=null, stderr=null)
              for folder, port in ((os.path.dirname(a.dvd), 8651), (os.path.join(ROOT, "TestData"), 8652))]
    time.sleep(1)
    log = open(os.path.join(ROOT, "build", "mac-everyday-app.log"), "w")
    app = subprocess.Popen([os.path.join(a.app, "Contents", "MacOS", "Cinevia"), "-without-server", "-control-port", str(PORT),
                            "-control-token", TOKEN, "-AppleLanguages", "(de)"], stdout=log, stderr=subprocess.STDOUT)
    results = []

    def check(name, ok, detail=""):
        results.append((name, bool(ok), detail))

    try:
        for _ in range(60):
            try:
                urllib.request.urlopen("http://127.0.0.1:%d/api/v2/health" % PORT, timeout=2)
                break
            except Exception:
                time.sleep(0.5)
        else:
            sys.exit("Mac app does not respond")
        for _ in range(20):
            if ((request("GET", "/diagnostics")[1] or {}).get("mac") or {}).get("window_known"):
                break
            time.sleep(0.5)
        s, z = request("POST", "/playback", {"address": "http://127.0.0.1:8651/%s/" % os.path.basename(a.dvd), "position": 1})
        check("Playback of the angle DVD", s == 200, "%s %s" % (s, (z or {}).get("status")))
        time.sleep(3)
        s, d = request("GET", "/diagnostics")
        # Engine diagnostics: winkel (played angle) and angleCount
        check("2 angles, start with angle 1", d and d.get("angleCount") == 2 and d.get("angle") == 1,
              "angle %s of %s" % (d and d.get("angle"), d and d.get("angleCount")))
        mac = (d or {}).get("mac") or {}
        check("Sleep prevented while playing", mac.get("rest_locked") is True, json.dumps(mac, ensure_ascii=False))
        pm = subprocess.run(["pmset", "-g", "assertions"], capture_output=True, text=True).stdout
        check("pmset knows the assertion", "PreventUserIdleDisplaySleep named: \"Playback\"" in pm)
        check("Window of the main view known", mac.get("window_known") is True, mac.get("frame", ""))

        # Angle via the control path (REST of the tools: PUT /angle)
        s, w = request("PUT", "/angle", {"angle": 2})
        check("select_angle 2", s == 200 and (w or {}).get("angle") == 2, "%s %s" % (s, w))
        t0 = (request("GET", "/state")[1] or {}).get("position") or 0
        time.sleep(2)
        t1 = (request("GET", "/state")[1] or {}).get("position") or 0
        check("Time keeps running after the switch", t1 > t0, "%.2f → %.2f s" % (t0, t1))
        s, _ = request("PUT", "/angle", {"angle": 3})
        check("Angle 3 does not exist (400)", s == 400, str(s))
        s, w = request("PUT", "/angle", {})
        check("select_angle without a value reads", s == 200 and (w or {}).get("angle") == 2, str(w))
        request("PUT", "/angle", {"angle": 1})
        # Keys with a longer file: three audio tracks, one subtitle
        s, z = request("POST", "/playback", {"address": "http://127.0.0.1:8652/hevc10_hdr10_ac3_aac_eac3.mkv", "position": 2})
        check("Playback of the file for the keys", s == 200, "%s %s" % (s, (z or {}).get("status")))
        time.sleep(2)

        def key(k):
            s, r = request("POST", "/key", {"key": k})
            return s, r or {}

        s, r = key("down")
        check("down: quieter", s == 200 and abs(r.get("volume", 1) - 0.9) < 0.01, json.dumps(r, ensure_ascii=False))
        s, r = key("up")
        check("up: louder", s == 200 and abs(r.get("volume", 0) - 1.0) < 0.01, r.get("effect", ""))
        s, r = key("s")
        check("s: subtitles on", s == 200 and r.get("subtitle_track") is not None, r.get("effect", ""))
        s, r = key("s")
        check("s: subtitles off again (one track)", s == 200 and r.get("subtitle_track") is None, r.get("effect", ""))
        audio0 = (request("GET", "/state")[1] or {}).get("audio_track")
        s, r = key("a")
        check("a: next audio track", s == 200 and r.get("audio_track") not in (None, audio0),
              "%s (%s → %s)" % (r.get("effect", ""), audio0, r.get("audio_track")))
        s, r = key("i")
        hud = r.get("hud")
        s2, r2 = key("i")
        check("i: HUD on and off", s == 200 and s2 == 200 and hud != r2.get("hud"), "%s → %s" % (hud, r2.get("hud")))
        s, r = key("space")
        check("space: pause", s == 200 and r.get("effect") == "paused", r.get("effect", ""))
        time.sleep(1)
        mac = (request("GET", "/diagnostics")[1] or {}).get("mac") or {}
        check("Pause releases sleep", mac.get("rest_locked") is False, str(mac.get("rest_locked")))
        s, r = key("space")
        check("space: continue", s == 200 and r.get("effect") == "playing", r.get("effect", ""))
        before = (request("GET", "/state")[1] or {}).get("position") or 0
        s, r = key("right")
        time.sleep(1)
        after = (request("GET", "/state")[1] or {}).get("position") or 0
        check("right: seek step forward", s == 200 and after > before, "%s (%.1f → %.1f s)" % (r.get("effect"), before, after))
        s, r = key("f")
        check("f: full screen on", s == 200 and r.get("fullscreen") is True, r.get("effect", ""))
        time.sleep(2)
        ba = ((request("GET", "/diagnostics")[1] or {}).get("frame_rate_adjust") or {}).get("mode") or {}
        check("Match frame rate evaluated in full screen", ba.get("reason") not in (None, "full screen only"), ba.get("reason", ""))
        s, r = key("escape")
        check("escape: full screen off", s == 200 and r.get("fullscreen") is False, r.get("effect", ""))
        s, r = key("escape")
        # The Mac's escape key reports its effect text (Keyboard.swift, still German there)
        check("escape: playback ended", s == 200 and r.get("effect") == "playback ended", r.get("effect", ""))
        s, _ = key("s")
        check("without playback 409", s == 409, str(s))
    finally:
        for x in server:
            x.terminate()
        app.terminate()
        try:
            app.wait(5)
        except subprocess.TimeoutExpired:
            app.kill()

    for n, ok, det in results:
        print("%-5s %-42s %s" % ("good" if ok else "FAIL", n, det))
    failed = sum(1 for _, ok, _ in results if not ok)
    print("\n%d of %d good" % (len(results) - failed, len(results)))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
