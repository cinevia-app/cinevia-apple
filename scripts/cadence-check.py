#!/usr/bin/env python3
"""Check the playback cadence (docs/offen.md 0s (1), run AL): plays via the control API, reads diagnose and checks thresholds.

    # Mac app or simulator with -control-port 47896 -control-token t, test file via scripts/range-server.py:
    scripts/cadence-check.py --address http://127.0.0.1:47896 --token t --file http://127.0.0.1:8642/pal_film.vob
    # Device on the LAN (token remembered or pairing by PIN like device-test-control.py), title from the server:
    scripts/cadence-check.py --address https://192.168.178.127:47812 --fingerprint <sha256> --title tit-215 --start 600
    scripts/cadence-check.py … --title tit-215 --version dat-215     # a specific version (e.g. the DVD original)

Flow: HUD on (set_diagnostics_overlay, only for this launch), playback from --start, 8 s startup, then for --seconds
every 5 s diagnose. Counted over the measurement time: frames discarded by the renderer (counter, not the rate), shown
frames per second, spread of the presentation intervals (cadence from the HUD, 5 s window) and whether the display runs
a multiple of the content rate. At the end HUD off and playback stopped (--keep-playing keeps it).

Thresholds (change with --max-discarded, --max-spread-ms):
- discarded per second over the measurement time at most 0.1 (one frame in 10 s; startup and seeking do not count)
- shown per second at the output rate +-3 %
- burst: at most 2 discarded frames per half second (one dropout; finding run AL: 6 at once)
- main thread: no stall over 100 ms (the app's stutter log, `stutter` in diagnose)
- spread: if the display fits (whole ticks per frame), at most 2 ms (the shown buffer is read half a tick after the tick,
  off the main thread; a single frame one tick late in 5 s already gives 2.5 ms at 50 Hz). Plus the target from the
  timebase (`target_*`): if it is clean and the measurement is not, the renderer shows too late; otherwise only
  reported, with the value expected from the pattern (25 at 120 Hz: 3.3 ms; 25 at 60 Hz: 8.2 ms)
Smoothing during playback (owner's finding: display stayed on the mode for 23.976, position afterwards 751 instead of
about 6020 s): --smoothing high_quality switches after --smoothing-after seconds of the measurement (set_smoothing) and checks
- the display follows the new output rate (`cadence.display_follows_output`; in full screen a switched mode with a whole
  multiple of the output, `frame_rate_adjust.mode.now_hz`), 3 s after switching
- the position stays (first query afterwards: position before plus elapsed time, +-5 s) and the restart names smoothing
The cadence thresholds then apply from 10 s after switching. If smoothing does not arrive (VM: no frame processor), the
checks are shown as info.

    scripts/cadence-check.py … --title tit-30 --start 6020 --seconds 60 --smoothing high_quality --smoothing-after 15
Without audio (audio system broken, job Engine 23): --audio-off switches on test mode without audio before the start
(`app.audio_off`, Debug and release test only; the launch argument -audio off does the same). The result names the audio
path in any case ("Audio": with audio or "off (test mode, source …)"), so the finding notes that it was measured without audio.
Run profiles (job Engine 23, item 4): --profile sets title, version, start and duration and checks the target fields
of the run (content, output with smoothing, display as a whole multiple with even ticks per frame, deinterlacer, cuts),
plus --pause (memory and pools during the pause, startup afterwards). Values given explicitly take precedence.
    scripts/cadence-check.py --address … --profile blade-runner      # tit-30 from 1500 s, 24p -> 59.94, 120 Hz: 2 ticks
    scripts/cadence-check.py --address … --profile running-man       # tit-215 dat-1025 from 600 s, 25p -> 50, 100 Hz: 2 ticks
    scripts/cadence-check.py --address … --profile running-man-dvd   # tit-215 dat-215 (DVD ISO, Mac only) from 600 s
Hidden (job Engine 24, item 2): when the window is covered, the screen off or the app in the background, the converter
idles (`smoothingPowerSavingIdle`, reason `smoothingPowerSavingReason`) and starts again without a restart when visible.
Checked in every query ("Hidden -> smoothing idles"); with --hide SEC the tool hides the app (this Mac only, System
Events) after --hide-after seconds of the measurement for that long and then checks "Visible -> restart without
restart" (idle over, no new restarts, interpolated frames grow again). Cadence and discarded then count from 10 s after
becoming visible (otherwise before hiding); choose --seconds long enough (about 60).
    scripts/cadence-check.py --address http://127.0.0.1:47896 --token t --file … --seconds 60 --hide 15
Result as a table and with --json as a file. Exit 1 when a threshold is exceeded.
"""
import subprocess
import argparse, json, math, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from control_connection import Aborted, Control, obtain_token  # noqa: E402

# Run profiles for the Mac run (Pi catalog, as of 11.11.2026). Running Man: the DVD conversion was dat-995 until
# 09.11. (deleted on the Pi), now dat-1025 (MKV, H.264 25p progressive, AC-3); dat-215 is the DVD image
# (interlaced MPEG-2, Mac only). interlaced: False = progressive source, no deinterlacer; "precedence" = interlaced
# source, with smoothing the converter works on the woven frames (deinterlacer off), without smoothing the
# deinterlacer weaves film to 25p.
# output_panel (finding iPad 9): on iPhone and iPad the panel only runs fixed steps (iPad Pro 120, 60, 40, 30, 24 Hz;
# 100 and 50 Hz do not exist), smoothing computes 25 frames/s up to 60/s there (120 Hz: 2 ticks per frame). The app
# names the steps in `frame_rate_adjust.panel_hz`; then output_panel applies instead of output.
PROFILES = {
    "blade-runner": {"title": "tit-30", "start": 1500, "seconds": 160, "pause": 15, "content": 23.976, "output": 59.94,
                     "interlaced": False, "text": "Blade Runner 2049, 24p with smoothing to 59.94/s (120 Hz: 2 ticks per frame)"},
    "running-man": {"title": "tit-215", "version": "dat-1025", "start": 600, "seconds": 160, "pause": 15, "content": 25,
                    "output": 50, "output_panel": 60, "interlaced": False,
                    "text": "Running Man, DVD conversion (formerly dat-995) 25p with smoothing to 50/s (100 Hz: 2 ticks per frame), "
                            "on iPhone and iPad to 60/s (120 Hz: 2 ticks per frame)"},
    "running-man-dvd": {"title": "tit-215", "version": "dat-215", "start": 600, "seconds": 160, "pause": 15, "content": 25,
                        "output": 50, "interlaced": "precedence",
                        "text": "Running Man, DVD image (interlaced MPEG-2, Mac only) with smoothing to 50/s"},
}

# The engine reports its smoothing mode with its raw values (Smoothing: off, lowLatency, highQuality)
ENGINE_OFF = "off"


def tick_share(pattern, n):
    """Share of frames with n ticks from the HUD pattern ("2:60 3:59": ticks:count)"""
    counter = {}
    for part in str(pattern or "").split():
        try:
            t, c = part.split(":")
            counter[int(t)] = counter.get(int(t), 0) + int(c)
        except ValueError:
            continue
    total = sum(counter.values())
    return (counter.get(n, 0) / total if total else None), counter


def expected_spread_ms(hz, rate):
    """Spread the grid alone already produces (frames placed on whole ticks), in ms"""
    if not hz or not rate:
        return None
    n = 600
    times = [math.ceil(i / rate * hz - 1e-9) / hz for i in range(n)]
    a = [(b - c) * 1000 for b, c in zip(times[1:], times)]
    m = sum(a) / len(a)
    return math.sqrt(sum((x - m) ** 2 for x in a) / len(a))


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--address", required=True, help="The app's control API: http://127.0.0.1:<port> or https://<ip>:47812")
    p.add_argument("--fingerprint")
    p.add_argument("--token")
    p.add_argument("--state-file", default=os.path.expanduser("~/.cinevia-device-test.json"))
    p.add_argument("--pin-command")
    p.add_argument("--device-name", default="Cadence check")
    p.add_argument("--profile", choices=sorted(PROFILES), help="Run profile: title, version, start, duration, pause and target fields")
    p.add_argument("--pause", type=float, help="Pause this many seconds after the measurement: memory and pools during the pause, "
                   "startup afterwards (profiles: 15)")
    source = p.add_mutually_exclusive_group()
    source.add_argument("--file", help="Address of a file (http/file), without a server")
    source.add_argument("--title", help="Title id on the connected server")
    p.add_argument("--version", help="file_id of a specific version (otherwise the app negotiates)")
    p.add_argument("--start", type=float, help="Start position in seconds (default 0)")
    p.add_argument("--seconds", type=float, help="Measurement duration (default 60)")
    p.add_argument("--max-discarded", type=float, default=0.1, help="Discarded per second over the measurement time")
    p.add_argument("--max-spread-ms", type=float, default=2.0, help="Spread when the display fits")
    p.add_argument("--max-burst", type=int, default=2, help="At most this many discarded frames in one burst (0.5 s)")
    p.add_argument("--max-main-thread-ms", type=float, default=100, help="Longest main thread stall")
    p.add_argument("--json", help="Result as a JSON file")
    p.add_argument("--keep-playing", action="store_true")
    p.add_argument("--window", action="store_true", help="Mac: measure in the window; otherwise a profile run sets full screen "
                   "(key f), because the Mac switches the display mode only in full screen (finding afd5091-5), and leaves it at the end")
    p.add_argument("--export", help="At the end fetch export_diagnostics and save it as this file (stutter log, cadence, "
                   "listening test, feedback attachment in one file; app from engine session 19)")
    p.add_argument("--smoothing", help="Switch to this mode during the measurement (high_quality, low_latency, off)")
    p.add_argument("--smoothing-after", type=float, default=15, help="Switch this many seconds after the measurement starts")
    p.add_argument("--audio-off", action="store_true", help="Switch on test mode without audio first (app.audio_off, stays until "
                   "the app ends; Debug and release test only)")
    p.add_argument("--hide", type=float, help="Hide the app for this many seconds during the measurement (this Mac only, "
                   "System Events): smoothing idles, then restarts without a restart")
    p.add_argument("--hide-after", type=float, default=20, help="Hide this many seconds after the measurement starts")
    p.add_argument("--process", default="Cinevia", help="Process name of the app for --hide")
    a = p.parse_args()
    profile = PROFILES.get(a.profile) or {}
    if not a.file and not a.title:
        a.title = profile.get("title")
        if a.version is None:
            a.version = profile.get("version")
    if not a.file and not a.title:
        p.error("--file, --title or --profile required")
    # The profile's start applies to its title, not to a --file of your own
    a.start = a.start if a.start is not None else (0 if a.file else profile.get("start", 0))
    a.seconds = a.seconds if a.seconds is not None else profile.get("seconds", 60)
    a.pause = a.pause if a.pause is not None else profile.get("pause", 0)
    if profile:
        print("Profile %s: %s; %s from %s s, %s s, pause %s s" % (a.profile, profile["text"], a.file or "%s %s" % (a.title, a.version or ""),
                                                                a.start, a.seconds, a.pause))

    st = Control(a.address, a.fingerprint)
    obtain_token(st, a)
    s, _ = st.json("PATCH", "/diagnostics/overlay", {"on": True})
    if s != 200:
        raise Aborted("Switching the HUD on: status %s" % s)
    if a.audio_off:
        s, e = st.json("PATCH", "/settings", {"name": "app.audio_off", "value": True})
        if s != 200:
            raise Aborted("Audio off (app.audio_off): status %s %s (release build? Only Debug and release test know it)" % (s, e))
        print("Audio: off (test mode, app.audio_off)")
    body = {"position": a.start}
    if a.file:
        body["address"] = a.file
    else:
        body["title_id"] = a.title
        if a.version:
            body["file_id"] = a.version
    s, z = st.json("POST", "/playback", body)
    # The playback state keeps the protocol's own field names and status values
    if s != 200 or (z or {}).get("status") not in ("playing", "loading", "paused"):
        raise Aborted("Starting playback: status %s %s" % (s, z))
    print("Playback: %s, version %s, duration %s s" % (z.get("status"), z.get("file_id") or "-", z.get("duration")))
    # Mac: profile run in full screen (match frame rate switches the display mode only there). fullscreen = state
    # afterwards; None: not a Mac (tvOS/iPad answer 409 or without the field)
    fullscreen, fullscreen_set = None, False
    if profile and not a.window:
        s, t = st.json("POST", "/key", {"key": "f"})
        if s == 200 and (t or {}).get("fullscreen") is not None:
            if t["fullscreen"] is False:
                # was already in full screen, f left it: back again
                s, t = st.json("POST", "/key", {"key": "f"})
            fullscreen = bool((t or {}).get("fullscreen"))
            fullscreen_set = fullscreen
            print("Full screen: %s" % ("on" if fullscreen else "not possible (%s)" % (t or {}).get("effect")))
    elif a.window:
        fullscreen = False
    time.sleep(8)

    rows = []
    begin = None   # the app's clock at the first query: anything before is startup
    stutter = {}   # entries of the stutter log by (t, kind), collected over all queries
    end = time.time() + a.seconds
    measure_start = time.time()
    switch = None  # {"t", "position_before", "response"} after set_smoothing
    hide = None    # {"from", "until", "restarts_before"} with --hide

    def set_visible(on):
        r = subprocess.run(["osascript", "-e", 'tell application "System Events" to set visible of process "%s" to %s'
                            % (a.process, "true" if on else "false")], capture_output=True, text=True, timeout=10)
        if on:
            subprocess.run(["osascript", "-e", 'tell application "%s" to activate' % a.process], capture_output=True, timeout=10)
        return r.returncode, (r.stderr or "").strip()
    while True:
        if a.hide and hide is None and time.time() - measure_start >= a.hide_after:
            _, d0 = st.json("GET", "/diagnostics")
            rc, error = set_visible(False)
            hide = {"from": round(time.time(), 2), "until": None, "rc": rc, "error": error,
                    "restarts_before": len((d0 or {}).get("restartReasons") or [])}
            print("  App hidden (%s s)%s" % (a.hide, (" error: %s" % error) if rc else ""))
        if hide and hide["until"] is None and time.time() >= hide["from"] + a.hide:
            set_visible(True)
            hide["until"] = round(time.time(), 2)
            print("  App visible again")
        if a.smoothing and switch is None and time.time() - measure_start >= a.smoothing_after:
            _, z0 = st.json("GET", "/state")
            t0 = time.time()
            s, g = st.json("POST", "/smoothing", {"mode": a.smoothing})
            switch = {"t": round(t0, 2), "position_before": (z0 or {}).get("position"), "status": s, "response": g,
                      "duration_s": round(time.time() - t0, 2)}
            print("  Smoothing %s: status %s, active %s%s (position before %s, response after %.1f s)" % (
                a.smoothing, s, (g or {}).get("active"), (" problem: %s" % g["problem"]) if (g or {}).get("problem") else "",
                switch["position_before"], switch["duration_s"]))
            time.sleep(3)
        s, d = st.json("GET", "/diagnostics")
        if s == 200 and d:
            k = d.get("cadence") or {}
            h = d.get("hud") or {}
            rows.append({"t": round(time.time(), 2), "time": d.get("time"), "state": d.get("state"), "cadence": k,
                         "renderer_accepted": h.get("renderer_accepted"), "version_picker": d.get("version_picker"),
                         "frame_rate_adjust": {x: y for x, y in (d.get("frame_rate_adjust") or {}).items() if x != "events"},
                         "videoFormat": d.get("videoFormat"), "picture_format": h.get("picture_format"),
                         "activeSmoothing": d.get("activeSmoothing"), "restartReasons": d.get("restartReasons"),
                         "smoothing_numbers": d.get("smoothing_numbers"), "audio_off": d.get("audio_off"),
                         "audioOff": d.get("audioOff"), "audioProblem": d.get("audioProblem"), "interlacing": d.get("interlacing"),
                         "memory": d.get("memory"), "mac": d.get("mac"),
                         "saving_idle": d.get("smoothingPowerSavingIdle"), "saving_reason": d.get("smoothingPowerSavingReason"),
                         "display_hidden": (d.get("smoothingPowerSaving") or {}).get("display")})
            print("  t=%6.1f %-8s display %5s Hz, target %5s, output %4s/s, discarded %s (%s/s), shown %s/s, spread %s ms, ticks %s" % (
                d.get("time") or 0, d.get("state"), k.get("display_hz"), k.get("target_hz"), k.get("output_frames_s"),
                k.get("discarded"), k.get("discarded_frames_s"), k.get("shown_frames_s"), k.get("spread_ms"), k.get("pattern")))
            if k.get("target_pattern"):
                # Target from the timebase (app from engine session 19): clean here but not measured = renderer or measurement
                print("           target (timebase) ticks %s, spread %s ms; offset measured-target %s; distance to tick edge >= %s ms" % (
                    k.get("target_pattern"), k.get("target_spread_ms"), k.get("target_offset"), k.get("target_limit_min_ms")))
            # Stutter log (app from engine session 16, docs/offen.md 0t): show the new entries of this query
            r = d.get("stutter") or {}
            if begin is None and r.get("now") is not None:
                begin = r["now"]
            for e in r.get("items") or []:
                if begin is None or e.get("t", 0) < begin:
                    continue
                key = (round(e.get("t", 0), 2), e.get("kind"))
                if key in stutter:
                    continue
                stutter[key] = e
                if e.get("kind") in ("discarded", "main_thread") or (e.get("ms") or 0) >= 20:
                    print("           %-11s pos %7s  %6s ms  %s" % (e.get("kind"), e.get("position"), e.get("ms", "-"), e.get("detail", "")))
        if time.time() >= end and not (hide and hide["until"] is None):
            break
        time.sleep(5)
    if hide and hide["until"] is None:
        set_visible(True)
        hide["until"] = round(time.time(), 2)

    # Pause (Mac run engine 22): after 1.5 s without access the converter empties the pools, the footprint drops after
    # 1-3 s; then a cold startup without new peaks except the cold one
    pause = None
    if a.pause and a.pause > 0:
        def memory_state(d):
            gz = (d or {}).get("smoothing_numbers") or {}
            sp = gz.get("memory") or {}
            br = sp.get("ranges") or ((d or {}).get("memory") or {}).get("ranges") or {}
            return {"footprint_mb": br.get("footprint_mb"), "pools_purged": sp.get("pools_purged"),
                    "reason": sp.get("pools_purged_reason"), "cold_startups": gz.get("cold_startups"),
                    "activeSmoothing": (d or {}).get("activeSmoothing"), "state": (d or {}).get("state"),
                    "peaks_total": gz.get("peaks_total")}
        _, d0 = st.json("GET", "/diagnostics")
        s0, _ = st.json("POST", "/commands", {"command": "pause"})
        time.sleep(a.pause)
        _, d1 = st.json("GET", "/diagnostics")
        s1, _ = st.json("POST", "/commands", {"command": "next"})
        time.sleep(10)
        _, d2 = st.json("GET", "/diagnostics")
        pause = {"seconds": a.pause, "status": [s0, s1], "before": memory_state(d0), "during": memory_state(d1),
                 "next": memory_state(d2)}
        print("Pause %s s: before %s, during the pause %s, 10 s after %s" % (a.pause, pause["before"], pause["during"], pause["next"]))

    all_rows = rows

    def while_hidden(r):
        return bool(hide) and hide["from"] - 1 <= r["t"] <= (hide["until"] or r["t"]) + 10
    if hide:
        # Cadence and discarded without the hiding window: the counters are cumulative, so only one contiguous
        # section, preferably from 10 s after becoming visible, otherwise the one before hiding
        after = [r for r in rows if r["t"] > (hide["until"] or 0) + 10]
        before = [r for r in rows if r["t"] < hide["from"] - 1]
        if len(after) >= 2:
            rows = after
        elif len(before) >= 2:
            rows = before
    if switch:
        # Cadence only from 10 s after switching (restart and mode change before do not count)
        after = [r for r in rows if r["t"] >= switch["t"] + 10]
        if len(after) >= 2:
            rows = after
    first, last = rows[0], rows[-1]
    k = last["cadence"]
    duration = max(1e-3, (last["time"] or 0) - (first["time"] or 0))
    v0, v1 = first["cadence"].get("discarded"), k.get("discarded")
    discarded_s = (v1 - v0) / duration if v0 is not None and v1 is not None else None
    rate = k.get("output_frames_s") or k.get("content_frames_s")
    hz = k.get("display_hz")
    fits = bool(hz and rate and abs(hz / rate - round(hz / rate)) < hz / rate * 0.005)
    expected = expected_spread_ms(hz, rate)
    shown = [r["cadence"].get("shown_frames_s") for r in rows[1:] if r["cadence"].get("shown_frames_s")]
    spread = [r["cadence"].get("spread_ms") for r in rows[1:] if r["cadence"].get("spread_ms") is not None]

    checks = []

    def check(name, ok, detail):
        checks.append({"check": name, "ok": ok, "detail": detail})
    check("Measurement running (HUD)", k.get("measurement") == "hud", "measurement %s" % k.get("measurement"))
    # Finding 556e014-4 (testmac): no sampling of the display tick during playback (display_hz missing), renderer
    # discards 7-8/s. Reproduced in the VM: window hidden -> 5.4/s discarded, but display_hz stays. So visibility
    # counts too (mac.window_visible, macOS only); otherwise cadence and discarded are not meaningful
    ticks = [r["cadence"].get("display_hz") for r in rows if r["cadence"].get("display_hz")]
    covered = [r for r in rows if (r.get("mac") or {}).get("window_visible") is False and not while_hidden(r)]
    mac = last.get("mac") or {}
    check("Display visible and delivers ticks", bool(ticks) and not covered,
          "%s of %s queries with display_hz, %s covered%s" % (len(ticks), len(rows), len(covered), "" if ticks and not covered else
          "; window covered or hidden, screen off/locked or WindowServer hangs (window_visible %s, "
          "app_active %s): cadence and discarded not meaningful" % (mac.get("window_visible"), mac.get("app_active"))))
    # Job Engine 24, item 2: when hidden (window, screen, background) the converter idles; queries in the first
    # second after hiding do not count (the app waits 1 s, a short glance should not cost a cold startup)

    def concealed(r):
        return (r.get("mac") or {}).get("window_visible") is False or bool(r.get("display_hidden"))
    with_converter = [r for r in all_rows if concealed(r) and (r.get("activeSmoothing") or ENGINE_OFF) != ENGINE_OFF
                      and not (hide and r["t"] < hide["from"] + 2)]
    if with_converter:
        if all(r.get("saving_idle") is None for r in with_converter):
            checks.append({"check": "Hidden -> smoothing idles", "ok": None,
                           "detail": "app without power saving (smoothingPowerSavingIdle missing, older than engine 24)"})
        else:
            idle = [r for r in with_converter if r.get("saving_idle")]
            check("Hidden -> smoothing idles", len(idle) == len(with_converter),
                  "%s of %s hidden queries with smoothing idle; reason %s" % (
                      len(idle), len(with_converter), sorted({r.get("saving_reason") for r in with_converter if r.get("saving_reason")})))
    elif hide:
        checks.append({"check": "Hidden -> smoothing idles", "ok": None,
                       "detail": "no hidden query with smoothing (VM without frame processor? hide rc %s %s)" % (
                           hide.get("rc"), hide.get("error") or "")})
    if hide and hide["until"]:
        later = [r for r in all_rows if r["t"] >= hide["until"] + 3]
        on_before = any((r.get("activeSmoothing") or ENGINE_OFF) != ENGINE_OFF for r in all_rows if r["t"] < hide["from"])
        if later and on_before:
            def interp(r):
                return ((r.get("smoothing_numbers") or {}).get("interpolated")) or 0
            restarts = len(later[-1].get("restartReasons") or []) - hide["restarts_before"]
            grows = len(later) >= 2 and interp(later[-1]) > interp(later[0])
            check("Visible -> resumes without restart",
                  not later[-1].get("saving_idle") and restarts == 0 and grows,
                  "idle afterwards %s, %s new restarts %s, interpolated frames %s -> %s" % (
                      later[-1].get("saving_idle"), restarts, (later[-1].get("restartReasons") or [])[-2:],
                      interp(later[0]), interp(later[-1])))
        else:
            checks.append({"check": "Visible -> resumes without restart", "ok": None,
                           "detail": "smoothing not active before or no query afterwards (measurement too short?)"})
    check("discarded per s <= %.2f" % a.max_discarded, discarded_s is not None and discarded_s <= a.max_discarded,
          "%s in %.0f s (%s/s)" % (None if v0 is None else v1 - v0, duration, None if discarded_s is None else round(discarded_s, 3)))
    if shown and rate:
        mean = sum(shown) / len(shown)
        check("shown per s = output rate +-3 %", abs(mean - rate) <= rate * 0.03, "%.2f/s at %s/s" % (mean, rate))
    if spread:
        s_mean = sum(spread) / len(spread)
        # Finding iPad 8: display 119.93 Hz, target 119.88: the phase wanders through the tick edges every ~20 s, the
        # target from the timebase alone spreads 1.4 ms. The measurement cannot be better than the target; so the limit
        # is target + 1 ms, at least --max-spread-ms (clean target: 2 ms as before).
        target = [r["cadence"].get("target_spread_ms") for r in rows[1:] if r["cadence"].get("target_spread_ms") is not None]
        target_mean = sum(target) / len(target) if target else None
        limit = max(a.max_spread_ms, (target_mean or 0) + 1.0)
        if fits:
            check("Spread <= %.1f ms (display fits%s)" % (limit, ", target %.2f + 1" % target_mean if limit > a.max_spread_ms else ""),
                  s_mean <= limit, "%.2f ms, %s ticks per frame%s" % (
                      s_mean, round(hz / rate, 2), "" if target_mean is None else ", target from the timebase %.2f ms" % target_mean))
            # Silently skipped frames: shown below the output rate, the renderer reports nothing (two frames in the same
            # tick, the layer shows only the later one). Holds beyond the ticks per frame that the target does not have.
            per = round(hz / rate)

            def long_holds(pattern):
                n = 0
                for part in (pattern or "").split():
                    t, _, c = part.partition(":")
                    if t.isdigit() and c.isdigit() and int(t) >= 2 * per:
                        n += int(c)
                return n
            measured_long = sum(long_holds(r["cadence"].get("pattern")) for r in rows[1:])
            target_long = sum(long_holds(r["cadence"].get("target_pattern")) for r in rows[1:])
            if shown:
                missing = rate - sum(shown) / len(shown)
                checks.append({"check": "Silently skipped frames (reported only)", "ok": None,
                               "detail": "%.2f/s not shown with 0 discarded; holds from %s ticks: measured %s, target %s" % (
                                   max(0, missing), 2 * per, measured_long, target_long)})
        else:
            checks.append({"check": "Spread (display not a multiple, reported only)", "ok": None,
                           "detail": "%.2f ms, expected from the grid %.2f ms (%s Hz / %s)" % (s_mean, expected or 0, hz, rate)})
    # Dropouts: bursts of discarded frames and main thread stalls, with the nearest work (+-1 s)
    entries = sorted(stutter.values(), key=lambda e: e.get("t", 0))
    if (switch or hide) and rows is not all_rows and first.get("time") is not None:
        # like the cadence: dropouts only from the first query 10 s after switching, or only in the evaluated section
        # outside the hiding
        entries = [e for e in entries if first["time"] <= (e.get("position") or 0) <= (last.get("time") or 1e12) + 5]
    if entries:
        def count(e):
            try:
                return int(str(e.get("detail", "0")).split()[0])
            except ValueError:
                return 0
        bursts = [e for e in entries if e.get("kind") == "discarded"]
        main_stalls = [e for e in entries if e.get("kind") == "main_thread"]
        largest = max([count(e) for e in bursts] or [0])
        check("Burst of discarded frames <= %d" % a.max_burst, largest <= a.max_burst,
              "%d bursts, largest %d frames" % (len(bursts), largest))
        longest = max([e.get("ms") or 0 for e in main_stalls] or [0])
        check("Main thread stall <= %.0f ms" % a.max_main_thread_ms, longest <= a.max_main_thread_ms,
              "%d stalls over 50 ms, longest %.0f ms" % (len(main_stalls), longest))
        for e in bursts + [h for h in main_stalls if (h.get("ms") or 0) > a.max_main_thread_ms]:
            near = [x for x in entries if x is not e and x.get("kind") != "discarded" and (x.get("ms") is None or x["ms"] >= 5) and abs(x.get("t", 0) - e.get("t", 0)) <= 1.0]
            checks.append({"check": "Dropout at pos %s" % e.get("position"), "ok": None,
                           "detail": "%s %s; nearby: %s" % (e.get("kind"), e.get("detail") or "%s ms" % e.get("ms"),
                               ", ".join("%s%s %+.2f s" % (x.get("detail") or x.get("kind"), " %s ms" % x["ms"] if x.get("ms") else "",
                                                           x.get("t", 0) - e.get("t", 0)) for x in near) or "nothing")})
    else:
        checks.append({"check": "Stutter log", "ok": None, "detail": "none (app before engine session 16)"})
    # Response deadline of the control API (W20): 503 app_not_responding means the main thread stood for 5 s (with time)
    check("App responds (no 503 app_not_responding/app_stalled)", not st.stalls,
          "%d times app stalled: %s" % (len(st.stalls), st.stalls_text()) if st.stalls else "no 503")
    if k.get("target_pattern") is not None:
        checks.append({"check": "Target from the timebase", "ok": None,
                       "detail": "ticks %s (spread %s ms), offset %s, distance to tick edge >= %s ms" % (
                           k.get("target_pattern"), k.get("target_spread_ms"), k.get("target_offset"), k.get("target_limit_min_ms"))})
    if switch:
        g = switch["response"] or {}
        on = g.get("active") == a.smoothing
        checks.append({"check": "Smoothing switched", "ok": None if not on else True,
                       "detail": "%s -> active %s%s" % (a.smoothing, g.get("active"), (", problem: %s" % g["problem"]) if g.get("problem") else "")})
        after = [r for r in all_rows if r["t"] >= switch["t"] + 3]
        follows = [r["cadence"].get("display_follows_output") for r in after]

        def mode(r):
            m = (r.get("frame_rate_adjust") or {}).get("mode") or {}
            return m.get("now_hz") if m.get("switched") else None
        multiple = [(mode(r), r["cadence"].get("output_frames_s")) for r in after if mode(r)]
        bad = [(hz, out) for hz, out in multiple if not (out and abs(hz / out - round(hz / out)) < hz / out * 0.002)]
        check("Display follows the output rate" if on else "Display follows the output rate (smoothing not active)",
              bool(follows) and all(follows) and not bad,
              "display_follows_output %s; mode/output %s" % (follows, sorted(set(multiple)) or "no mode change"))
        if after and switch["position_before"] is not None:
            r = after[0]
            expected = switch["position_before"] + (r["t"] - switch["t"])
            check("Position stays when switching (+-5 s)", r["time"] is not None and abs(r["time"] - expected) <= 5,
                  "before %.1f s, after %.1f s, expected %.1f s; restarts %s" % (
                      switch["position_before"], r["time"] or 0, expected, (r.get("restartReasons") or [])[-3:]))
            if on:
                check("Restart names smoothing", any("Smoothing" in x for x in (r.get("restartReasons") or [])),
                      "%s" % (r.get("restartReasons") or [])[-3:])
    gz = last.get("smoothing_numbers")
    if gz:
        # Cut detection of smoothing (app from engine session 19): at cuts the old frame instead of a blend
        checks.append({"check": "Smoothing: cuts", "ok": None,
                       "detail": "%s detected, %s brightness jumps, %s repeated, %s interpolated, last at %s s" % (
                           gz.get("cuts_detected"), gz.get("brightness_jumps"), gz.get("repeated"),
                           gz.get("interpolated"), gz.get("last_cut_s"))})
        # Safety net (finding 8051163: smoothing switched itself off during startup) and compute time of the signature
        sn = gz.get("safety_net") or {}
        checks.append({"check": "Smoothing: signature per frame", "ok": None,
                       "detail": "mean %s us, at most %s us" % (gz.get("signature_us"), gz.get("signature_us_max"))})
        if sn:
            check("Smoothing stays on (safety net)", sn.get("verdict") not in ("disabled", "would_disable")
                  and gz.get("converter_active") is not False,
                  "%s (mode %s, %s messages); during startup (%s) %s too late, window %s of %s, highest share %s%s" % (
                      sn.get("verdict"), sn.get("mode"), sn.get("messages"), sn.get("startup_reason"), sn.get("too_late_in_startup"),
                      sn.get("window_too_late"), sn.get("window_output"), sn.get("highest_share"),
                      ("; " + sn["reason"]) if sn.get("reason") else ""))
            # Renderer view and pipeline latency separately (finding 36bca63)
            checks.append({"check": "Smoothing: renderer and pipeline", "ok": None,
                           "detail": "renderer discarded %s (counter %s); pipeline when enqueuing: %s past their time (%s over one frame), "
                                     "lateness mean %s ms, at most %s ms; lead mean %s ms, smallest %s ms" % (
                               sn.get("renderer_discarded"), sn.get("renderer_counter"), sn.get("pipeline_late_queued"),
                               sn.get("pipeline_late_over_one_frame"), sn.get("pipeline_lateness_ms_mean"),
                               sn.get("pipeline_lateness_ms_max"), sn.get("pipeline_lead_ms_mean"),
                               sn.get("pipeline_lead_ms_min"))})
        checks.append({"check": "Smoothing: latency limit", "ok": None,
                       "detail": "%s pairs skipped (%s frames, %s catch-up phases), processor %s ms (max %s, estimate %s), "
                                 "latency %s ms, lead last %s ms, smallest %s ms" % (
                           gz.get("skipped_pairs"), gz.get("skipped_frames"), gz.get("catch_up_phases"),
                           gz.get("processor_ms_mean"), gz.get("processor_ms_max"), gz.get("processor_ms_estimate"),
                           gz.get("latency_ms_mean"), gz.get("lead_ms_last"), gz.get("lead_ms_min"))})
        sp = gz.get("memory") or {}
        if sp:
            holders = sp.get("holder") or {}
            # Rest = process - before the converter - frame buffers. Negative (finding afd5091-5: -225.7 MB) when the
            # state before the converter was higher than the process now (memory freed since: run before, pause with
            # emptied pools, volatile buffers); then it is not a number but uncertain

            def rest(x):
                return "uncertain (%s; the process was higher before the converter, freed since)" % x \
                    if isinstance(x, (int, float)) and x < 0 else "%s MB" % x
            checks.append({"check": "Smoothing: memory per holder", "ok": None,
                           "detail": "process %s MB (footprint %s MB, before the converter %s, setup %s), frame buffers %s pieces "
                                     "%s MB, rest %s; %s" % (
                               sp.get("process_mb"), ((last.get("memory") or {}).get("ranges") or {}).get("footprint_mb"),
                               sp.get("reason_mb"), sp.get("setup_mb"), sp.get("frame_buffer_count"),
                               sp.get("frame_buffer_mb"), rest(sp.get("rest_mb")),
                               ", ".join("%s %s/%s MB (%s)" % (n, h.get("count"), h.get("mb"), h.get("formats") or "-")
                                         for n, h in sorted(holders.items())))})
            pools = sp.get("pools") or {}
            if pools:
                # Finding f657137: rest 608 MB; the pools show how much of it circulates in smoothing
                # Engine 22: live surfaces per pool, of them free, new allocations; emptied when idle and at rest
                checks.append({"check": "Smoothing: pools", "ok": None,
                               "detail": "holders and pools %s MB, rest without pools %s, emptied %s (%s); %s" % (
                                   sp.get("with_pools_mb"), rest(sp.get("rest_without_pools_mb")), sp.get("pools_purged", "-"),
                                   sp.get("pools_purged_reason") or "-",
                                   ", ".join("%s %s/%s MB free %s/%s volatile %s/%s new %s (%s)" % (
                                       n, h.get("count"), h.get("mb"), h.get("free", "-"), h.get("free_mb", "-"),
                                       h.get("volatile", "-"), h.get("volatile_mb", "-"),
                                       h.get("new", "-"), h.get("formats") or "-")
                                             for n, h in sorted(pools.items())))})
                # Engine 24, item 3: free buffers of the own pools volatile (do not count in the footprint)
                fl = sp.get("pools_volatile")
                if fl:
                    checks.append({"check": "Smoothing: pools volatile", "ok": None,
                                   "detail": "on %s, now %s MB volatile; %s set, %s made fixed again, %s purged by the kernel" % (
                                       fl.get("on"), fl.get("mb"), fl.get("set"), fl.get("fixed"), fl.get("by_kernel_purged"))})
            br = sp.get("ranges") or {}
            if br:
                # Engine 22 item 2: memory per range (ledger and regions by tag); target below 800 MB at 1080p
                reg = br.get("regions") or {}
                checks.append({"check": "Memory below 800 MB (process)", "ok": (br.get("footprint_mb") or 0) < 800,
                               "detail": "footprint %s MB (peak %s): internal %s, graphics %s, media %s, neural %s, purgeable %s; "
                                         "regions %s" % (
                                   br.get("footprint_mb"), br.get("footprint_peak_mb"), br.get("intern_mb"),
                                   br.get("graphics_mb"), br.get("media_mb"), br.get("neural_mb"), br.get("purgeable_mb"),
                                   ", ".join("%s %s" % (n, r.get("mb")) for n, r in
                                             sorted(reg.items(), key=lambda x: -(x[1].get("mb") or 0))[:8]))})
        su = gz.get("startup") or {}
        if gz.get("cold_startups") is not None:
            checks.append({"check": "Smoothing: startup after a gap (pause, rest)", "ok": None,
                           "detail": "%s startups; last %s after %s s: first call %s ms, %s source frames" % (
                               gz.get("cold_startups"), su.get("mode"), su.get("after_gap_s"), su.get("first_call_ms"),
                               su.get("source_frames"))})
        if gz.get("overdue_calls") is not None:
            # Finding f657137-2: a call over the limit (500 ms) must not stop the clock; emergency mode, then rest
            checks.append({"check": "Smoothing: no processor call over %s ms" % gz.get("call_limit_ms"),
                           "ok": gz.get("overdue_calls") == 0,
                           # The processor watchdog (not the clock queue counter "clock calls overdue" in the stall
                           # log); processor_ms_max is the real duration of the longest call
                           "detail": "processor watchdog: %s calls overdue (last %s ms, longest %s ms), %s pairs in "
                                     "emergency mode%s" % (
                               gz.get("overdue_calls"), gz.get("last_overdue_call_ms", "-"),
                               gz.get("processor_ms_max", "-"), gz.get("emergency_pairs"),
                               ", then rest" if gz.get("overdue_calls") and gz.get("rest") else "")})
        ko = gz.get("compact") or {}
        if ko:
            checks.append({"check": "Smoothing: compact output", "ok": None,
                           "detail": "active %s, %s, %s frames, %s ms mean, at most %s ms, errors %s%s" % (
                               ko.get("active"), ko.get("format", "-"), ko.get("frames"), ko.get("ms_mean"), ko.get("ms_max"),
                               ko.get("error"), ("; " + ko["reason"]) if ko.get("reason") else "")})
        ei = gz.get("inbound") or {}
        if ei:
            checks.append({"check": "Smoothing: compact input", "ok": None if not ei.get("active") else ei.get("error", 0) == 0,
                           "detail": "active %s, decoder %s, %s frames converted, %s reused, %s ms mean, at most %s ms, "
                                     "errors %s%s" % (ei.get("active"), ei.get("decoder_format", "-"), ei.get("frames"),
                                                      ei.get("reused"), ei.get("ms_mean"), ei.get("ms_max"), ei.get("error"),
                                                      ("; " + ei["reason"]) if ei.get("reason") else "")})
        # Start and seeking (job Engine 20, item 3): target below 1 s to the first frame on the Mac at 1080p
        for ps in (last.get("playback_start") or [])[-4:]:
            su = ps.get("startup") or {}
            g = ps.get("shown_ms")
            checks.append({"check": "Start %s %s s" % (ps.get("kind"), ps.get("target_s")), "ok": None if g is None else g < 1000,
                           "detail": "%s; ready %s, reserve %s, clock %s, frame %s, interpolated frame %s ms; startup %s: first call %s ms from %s ms, %s source frames, %s hidden" % (
                               ps.get("mode"), ps.get("ready_ms"), [x.get("reserve_ms") for x in ps.get("resume") or []], ps.get("play_ms"),
                               g, ps.get("interpolated_frame_shown_ms"), su.get("mode", "-"), su.get("first_call_ms"),
                               su.get("first_call_start_ms"), su.get("source_frames"), su.get("hidden"))})
            zg = ps.get("interpolated_frame_shown_ms")
            if str(ps.get("mode", "")).startswith("smoothing"):
                # Target engine 21: first interpolated frame below 1.2 s also when continuing; source frames during
                # startup at most 4 (preroll), more only when prewarming takes long with the clock running
                checks.append({"check": "Start %s %s s: first interpolated frame" % (ps.get("kind"), ps.get("target_s")),
                               "ok": None if zg is None else zg < 1200,
                               "detail": "shown %s ms, %s source frames during startup, waited from %s ms" % (
                                   zg, su.get("source_frames"), su.get("wait_from_ms"))})
        if gz.get("peaks_total") is not None:
            checks.append({"check": "Smoothing: processor peaks", "ok": None,
                           "detail": "%s over 80 ms, %s calls not continuous; last: %s" % (
                               gz.get("peaks_total"), gz.get("not_continuous"),
                               "; ".join("%s ms %s at %s s (lead %s ms, %s MB)" % (x.get("ms"), x.get("kind"), x.get("pts"),
                                         x.get("lead_ms"), x.get("memory_mb")) for x in (gz.get("peaks") or [])[-5:]) or "-")})
        history = gz.get("history") or []
        if history:
            print("\nHistory of the converter (per 10 s):")
            print("%7s %6s %6s %6s %8s %8s %8s %8s %8s %4s %4s %4s %8s" % ("t", "pairs", "interp", "skip", "proc_ms", "proc_max",
                  "latency", "sig_us", "lead", "wP", "wO", "dec", "MB") + " %8s %4s" % ("frameMB", "rend"))
            for h in history:
                print("%7.0f %6s %6s %6s %8s %8s %8s %8s %8s %4s %4s %4s %8s" % (h.get("t", 0), h.get("pairs"), h.get("interpolated"),
                      h.get("skipped"), h.get("processor_ms"), h.get("processor_ms_max"), h.get("latency_ms"),
                      h.get("signature_us"), h.get("lead_ms_min"), h.get("waiting_pairs"), h.get("waiting_output"),
                      h.get("decodes"), h.get("memory_mb")) + " %8s %4s" % (h.get("frame_buffer_mb", "-"), h.get("renderer_frames", "-")))
    ba = last.get("frame_rate_adjust") or {}
    checks.append({"check": "Match frame rate", "ok": None,
                   "detail": "setting %s, target %s Hz, %s" % (ba.get("setting"), ba.get("target_hz"), ba.get("reason"))})
    if last.get("version_picker"):
        checks.append({"check": "Version", "ok": None, "detail": last["version_picker"]})
    if pause:
        v, i, n = pause["before"], pause["during"], pause["next"]
        if v["pools_purged"] is not None:
            check("Pause: pools emptied (idle)", (i["pools_purged"] or 0) > (v["pools_purged"] or 0) and i["reason"] == "idle",
                  "emptied %s -> %s, reason %s" % (v["pools_purged"], i["pools_purged"], i["reason"]))
        if v["footprint_mb"] is not None and i["footprint_mb"] is not None:
            check("Pause: memory drops", i["footprint_mb"] < v["footprint_mb"],
                  "footprint %s -> %s MB (10 s after %s MB)" % (v["footprint_mb"], i["footprint_mb"], n["footprint_mb"]))
        check("After the pause: playing%s" % (" with smoothing" if v["activeSmoothing"] not in (None, ENGINE_OFF) else ""),
              n["state"] == "playing" and n["activeSmoothing"] == v["activeSmoothing"],
              "%s, smoothing %s (before %s), cold startups %s -> %s, peaks %s -> %s" % (
                  n["state"], n["activeSmoothing"], v["activeSmoothing"], v["cold_startups"], n["cold_startups"],
                  v["peaks_total"], n["peaks_total"]))
    if profile:
        # Target fields of the run profile (job Engine 23, item 4)
        content, output_target = profile["content"], profile["output"]
        panel = (last.get("frame_rate_adjust") or {}).get("panel_hz")
        if panel and profile.get("output_panel"):
            output_target = profile["output_panel"]
            print("info   Profile: display with fixed steps %s Hz, output target %s/s instead of %s/s" % (
                ", ".join("%g" % x for x in panel), output_target, profile["output"]))
        ir, ar = k.get("content_frames_s"), k.get("output_frames_s")
        check("Profile: content %s/s" % content, ir is not None and abs(ir - content) < 0.05, "%s/s" % ir)
        gl = last.get("activeSmoothing")
        check("Profile: smoothing on, output %s/s" % output_target, gl not in (None, ENGINE_OFF) and ar is not None and abs(ar - output_target) < 0.1,
              "smoothing %s, output %s/s" % (gl, ar))
        hz = k.get("display_hz")
        n = hz / output_target if hz else None
        whole = n is not None and abs(n - round(n)) < 0.01 * n
        detail = "%s Hz / %s = %s ticks per frame" % (hz, output_target, None if n is None else round(n, 2))
        if fullscreen is False and not whole:
            # In a window the Mac does not switch the display mode: no check, information only
            checks.append({"check": "Profile: display a whole multiple of %s" % output_target, "ok": None,
                           "detail": detail + " (window: the Mac switches the display mode only in full screen)"})
            print("info   Profile: display a whole multiple of %s: %s (window)" % (output_target, detail))
        else:
            check("Profile: display a whole multiple of %s" % output_target, whole,
                  detail + ("" if whole else " (not a multiple: match frame rate on?%s)" % ("" if fullscreen else " full screen?")))
        if whole:
            share, z = tick_share(k.get("pattern"), int(round(n)))
            check("Profile: cadence %d:%d (even, >= 95 %%)" % (round(n), round(n)), share is not None and share >= 0.95,
                  "share %s, ticks %s" % (None if share is None else round(share, 3), z or k.get("pattern")))
        zs, kz = last.get("interlacing"), k.get("interlacing")
        if profile["interlaced"] is False:
            check("Profile: no deinterlacer (progressive source)", not zs and not kz, "interlacing %s, cadence %s" % (zs, kz))
        else:
            with_smoothing = gl not in (None, ENGINE_OFF)
            check("Profile: deinterlacer %s" % ("off, converter takes precedence" if with_smoothing else "on (film -> 25p)"),
                  (not zs) if with_smoothing else bool(zs), "smoothing %s, interlacing %s, cadence %s %s" % (
                      gl, json.dumps(zs)[:160] if zs else None, kz, k.get("interlacing_method")))
        g0, g1 = (first.get("smoothing_numbers") or {}).get("cuts_detected"), (last.get("smoothing_numbers") or {}).get("cuts_detected")
        check("Profile: cuts detected (measurement time)", g1 is not None and g1 > (g0 or 0),
              "%s -> %s, repeated %s" % (g0, g1, (last.get("smoothing_numbers") or {}).get("repeated")))
    # Audio path: measured without audio (test mode or watchdog) belongs in the finding
    if all_rows:
        t = all_rows[-1]
        ta = t.get("audio_off") or {}
        if ta.get("test_mode"):
            audio = "off (test mode, source %s)" % ta.get("source")
        elif t.get("audioOff"):
            audio = "off: %s%s" % (t["audioOff"], " (%s)" % t["audioProblem"] if t.get("audioProblem") else "")
        else:
            audio = "with audio"
        checks.append({"check": "Audio", "ok": None, "detail": audio})
    if k.get("interlacing"):
        checks.append({"check": "Interlacing", "ok": None,
                       "detail": "%s, %s" % (k.get("interlacing"), k.get("interlacing_method"))})

    print()
    for x in checks:
        print("%-5s %-45s %s" % ({True: "good", False: "FAIL", None: "info"}[x["ok"]], x["check"], x["detail"]))
    if a.json:
        with open(a.json, "w") as f:
            json.dump({"checks": checks, "rows": all_rows, "stutter": entries, "smoothing_switch": switch, "hide": hide,
                       "profile": a.profile, "pause": pause}, f,
                      indent=1, ensure_ascii=False)
    if a.export:
        s, e = st.json("POST", "/diagnostics/export", {})
        if s == 200 and (e or {}).get("content") is not None:
            with open(a.export, "w") as f:
                json.dump(e["content"], f, indent=1, ensure_ascii=False)
            print("Diagnostics export: %s (%s bytes in the app, name there %s)" % (a.export, e.get("bytes"), e.get("file_name")))
        else:
            print("Diagnostics export: status %s %s" % (s, str(e)[:200]))
    st.json("PATCH", "/diagnostics/overlay", {"on": False})
    if fullscreen_set and not a.keep_playing:
        st.json("POST", "/key", {"key": "f"})
    if not a.keep_playing:
        st.json("POST", "/commands", {"command": "stop"})
    return 1 if any(x["ok"] is False for x in checks) else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Aborted as e:
        print("Aborted: %s" % e)
        sys.exit(2)
