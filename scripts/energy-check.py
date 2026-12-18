#!/usr/bin/env python3
"""Measure energy on the device (job Engine 26, item 4; run AP in docs/device-test.md, part energy).

Plays the same section twice, first with automatic smoothing, then with smoothing off, and reads `diagnose` (`power`)
every minute: battery level, power, thermal state, whether smoothing is computing. At the end the consumption in
percent per minute with and without smoothing (between the first and the last battery step of each section), the
extra consumption, the runtime that means for a full battery, and the thermal state over time.

    scripts/energy-check.py --address https://<ipad>:47812 --fingerprint <sha256> --title tit-30 --start 1500 \\
        [--minutes 20] [--json ~/Testdaten/ipad-energy.json]

Before, on the device: power adapter off, battery between 30 and 90 %, fixed brightness (auto brightness and True Tone
off, otherwise you measure the light in the room), low power mode off, no other app in the foreground. 20 minutes per
section give four to eight battery steps at 0.2 to 0.4 %/min; with less than 5 minutes between two steps there is no
number.

The script restores the smoothing request at the end and stops playback. It changes nothing on the server.
Pairing and token via `control_connection.py` (remembered in ~/.cinevia-device-test.json).

Exit 0 = measurement complete (both sections with a number), 1 = incomplete or a FAIL.
"""
import argparse, json, os, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from control_connection import Aborted, Control, obtain_token  # noqa: E402


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--address", required=True, help="The app's control API: https://<ip>:47812 or http://127.0.0.1:<port>")
    p.add_argument("--fingerprint")
    p.add_argument("--token")
    p.add_argument("--state-file", default=os.path.expanduser("~/.cinevia-device-test.json"))
    p.add_argument("--pin-command")
    p.add_argument("--device-name", default="Energy check")
    p.add_argument("--title", required=True, help="Title id on the connected server")
    p.add_argument("--version", help="file_id of a specific version")
    p.add_argument("--start", type=float, default=0, help="Start position in seconds (both sections start there)")
    p.add_argument("--minutes", type=float, default=20, help="Duration per section")
    p.add_argument("--on-power", action="store_true", help="Also run on power (then thermal state only, no consumption)")
    p.add_argument("--json", help="Result as a JSON file")
    a = p.parse_args()
    findings = []

    def check(text, ok, detail=""):
        print("%-5s %-46s %s" % ("good" if ok else "FAIL", text, detail), flush=True)
        if not ok:
            findings.append(text)

    st = Control(a.address, a.fingerprint)
    obtain_token(st, a)

    # Power section of the diagnostics as the app writes it (AppFacade: key "power", Energy.swift)
    def power():
        s, d = st.json("GET", "/diagnostics")
        return (d or {}).get("power") or {}, d or {}

    s0, _ = power()
    now = s0.get("now") or {}
    if not s0:
        raise Aborted("diagnose without strom: app before engine session 26?")
    print("Device: battery %s %%, on power %s, low power mode %s, thermal %s" % (
        now.get("battery_percent"), now.get("at_network"), now.get("power_saving"), now.get("thermal")))
    v0 = s0.get("consumption") or {}
    print("Learned so far: with %s, without %s, valid %s" % (json.dumps(v0.get("with")), json.dumps(v0.get("without")), v0.get("valid")))
    if now.get("at_network") is not False and not a.on_power:
        raise Aborted("The device is on power or reports no battery (at_network %s): unplug the power adapter, or --on-power "
                      "for the thermal state alone" % now.get("at_network"))
    if now.get("power_saving"):
        raise Aborted("Low power mode is on: smoothing idles there anyway; switch it off")
    s, g0 = st.json("GET", "/smoothing")
    requested = (g0 or {}).get("mode") or "automatic"
    print("Smoothing: request %s" % requested)

    rows = []
    samples_before = s0.get("samples") or 0

    def section(name, mode):
        s, g = st.json("POST", "/smoothing", {"mode": mode})
        if s != 200:
            raise Aborted("set_smoothing %s: status %s %s" % (mode, s, g))
        body = {"title_id": a.title, "position": a.start}
        if a.version:
            body["file_id"] = a.version
        s, z = st.json("POST", "/playback", body)
        # The playback state keeps the protocol's status values (spielt, laedt, pausiert, ...)
        if s != 200 or (z or {}).get("status") not in ("playing", "loading", "paused"):
            raise Aborted("Starting playback: status %s %s" % (s, z))
        print("\nSection %s: smoothing %s, %s from %s s, %s min" % (name, mode, a.title, a.start, a.minutes), flush=True)
        end = time.time() + a.minutes * 60
        start = time.time()
        active = set()
        while True:
            time.sleep(min(60, max(1, end - time.time())))
            pw, d = power()
            j = pw.get("now") or {}
            gl = d.get("activeSmoothing")
            z = (st.json("GET", "/state")[1] or {})
            active.add(str(gl))
            row = {"section": name, "t_min": round((time.time() - start) / 60, 1), "battery_percent": j.get("battery_percent"),
                   "at_network": j.get("at_network"), "thermal": j.get("thermal"), "smoothing": gl, "status": z.get("status"),
                   "reach_idle": (pw.get("reach") or {}).get("idle")}
            rows.append(row)
            print("  t=%5.1f min  battery %3s %%  thermal %-8s smoothing %-14s %s" % (
                row["t_min"], row["battery_percent"], row["thermal"], gl, z.get("status")), flush=True)
            if z.get("status") in ("error", "empty", "finished"):
                check("Section %s: playback runs through" % name, False, json.dumps(z)[:160])
                break
            if time.time() >= end:
                break
        return active

    try:
        with_smoothing = section("with", "automatic")
        without_smoothing = section("without", "off")
    finally:
        st.json("POST", "/smoothing", {"mode": requested})
        st.json("POST", "/commands", {"command": "stop"})

    s1, _ = power()
    run = s1.get("run") or {}
    m, o = run.get("with"), run.get("without")
    print("\nSections (the app's history, %s samples, %s of them new):" % (s1.get("samples"), (s1.get("samples") or 0) - samples_before))
    for x in s1.get("sections") or []:
        print("  from %5s s  %5.1f min  %-7s power %-5s battery %3s -> %3s %%  %s" % (
            x.get("start_s"), x.get("minutes") or 0, "smooth" if x.get("smooth") else "without", x.get("at_network"), x.get("battery_from"),
            x.get("battery_until"), "%.3f %%/min over %.1f min" % (x["percent_per_minute"], x["measure_minutes"])
            if x.get("percent_per_minute") is not None else "no number (on power, too short or not two steps)"))
    th = s1.get("thermal") or {}
    print("Thermal: with smoothing %s min, without %s min; changes %s" % (
        json.dumps(th.get("minutes_with")), json.dumps(th.get("minutes_without")),
        ", ".join("%s s %s" % (w.get("t_s"), w.get("thermal")) for w in th.get("switch") or [])))
    print()
    # The engine reports smoothing off as "off"
    check("Section with: smoothing computed", any(x not in ("off", "None") for x in with_smoothing), "modes %s" % sorted(with_smoothing))
    check("Section without: smoothing off", without_smoothing <= {"off", "None"}, "modes %s" % sorted(without_smoothing))
    hot = [w for w in th.get("switch") or [] if w.get("thermal") in ("serious", "critical")]
    check("Thermal state stays below serious", not hot, "serious/critical at %s" % [w.get("t_s") for w in hot] if hot else
          "fair at most")
    result = {"device": now, "rows": rows, "power": s1, "minutes": a.minutes, "title": a.title, "start": a.start}
    if now.get("at_network") is False:
        check("Consumption with smoothing measured", m is not None, json.dumps(m))
        check("Consumption without smoothing measured", o is not None, json.dumps(o))
        if m and o:
            extra = m["percent_per_minute"] - o["percent_per_minute"]
            h_with, h_without = 95 / m["percent_per_minute"] / 60, 95 / o["percent_per_minute"] / 60
            result["evaluation"] = {"with_percent_per_minute": m["percent_per_minute"], "without_percent_per_minute": o["percent_per_minute"],
                                    "more_percent_per_minute": round(extra, 3), "runtime_with_h": round(h_with, 1),
                                    "runtime_without_h": round(h_without, 1)}
            print("\nConsumption: with smoothing %.3f %%/min, without %.3f %%/min, extra %.3f %%/min (%+.0f %%)" % (
                m["percent_per_minute"], o["percent_per_minute"], extra, extra / o["percent_per_minute"] * 100))
            print("Runtime from 100 %% to 5 %%: with smoothing %.1f h, without %.1f h (a 2 h film costs %.0f %% or %.0f %%)" % (
                h_with, h_without, 120 * m["percent_per_minute"], 120 * o["percent_per_minute"]))
            v1 = s1.get("consumption") or {}
            print("Learned (valid for the reach rule from %s min per situation): with %s, without %s, valid %s" % (
                v1.get("min_minutes"), json.dumps(v1.get("with")), json.dumps(v1.get("without")), v1.get("valid")))
    if a.json:
        with open(os.path.expanduser(a.json), "w", encoding="utf-8") as f:
            json.dump(result, f, ensure_ascii=False, indent=1)
        print("Result: %s" % a.json)
    print("Findings: %d" % len(findings))
    sys.exit(1 if findings else 0)


if __name__ == "__main__":
    try:
        main()
    except Aborted as e:
        print("Aborted: %s" % e)
        sys.exit(2)
