#!/usr/bin/env python3
"""Subtitle files as tracks from 10001 in the running app (job Engine 25, point 2), against the mock.

Before:
    scripts/demo-server.sh --background
    scripts/subtitle-files-mock.py &          # 8786 in front of the demo server
    scripts/subtitle-files-check.py [--mac <Cinevia.app>] [--sim <udid>] [--title tit-2001]

Checks through the control API (REST, port 47896, token t):
- Track selection: the four files with number, language, source file, forced, sdh, recognized, file name; opening
  fetches nothing except the automatically selected forced file (default as with embedded tracks).
- Playback: text at the time from WebVTT (SRT 10001, ASS 10003 converted by the server) and from the original (10004
  WebVTT raw only), offset, no second fetch when selecting again, a language selects the full track before the
  forced one.
- Without a list (server without `GET /files/{id}/subtitles`): the files from the negotiation (path file, original SRT).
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
a.add_argument("--mock", default="http://127.0.0.1:8786", help="subtitle files mock")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--title", default="tit-2007", help="demo title; tit-2007 has no subtitles of its own")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
APP = "software.juergenkoller.cinevia"
failures = []
counted = [0]


def request(url, m="GET", k=None, token=None):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=70) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, ConnectionError, TimeoutError):
        return 0, {}


def control(m, p, k=None):
    return request(B + p, m, k, args.token)


def mock(path, k=None):
    return request(args.mock + path, "POST" if k is not None else "GET", k)[1]


def check(text, ok, extra=""):
    counted[0] += 1
    print(("ok     " if ok else "FAILURE") + " " + text + (f" ({extra})" if extra and not ok else ""), flush=True)
    if not ok:
        failures.append(text)


def subtitle_tracks():
    return [s for s in control("GET", "/tracks")[1].get("tracks", []) if s.get("kind") == "subtitle"]


def file_tracks():
    return {s["number"]: s for s in subtitle_tracks() if s.get("source") == "file"}


def subtitle_text():
    # Engine diagnostics (PlaybackDiagnostics, English property names)
    d = control("GET", "/diagnostics")[1]
    return d.get("subtitleText"), d


def wait_text(expected, seconds=8):
    t = None
    for _ in range(int(seconds * 10)):
        t, d = subtitle_text()
        if t == expected:
            return t
        time.sleep(0.1)
    return t


def seek(p):
    control("POST", "/commands", {"command": "jump", "position": p})
    for _ in range(50):
        if abs((control("GET", "/diagnostics")[1].get("time") or -9) - p) < 0.3:
            return
        time.sleep(0.1)


def select(track):
    return control("POST", "/subtitles", {"track": track} if track is not None else {"off": True})


def start():
    s, z = control("POST", "/playback", {"title_id": args.title, "autoplay": False})
    check(f"start_playback {args.title}", s == 200, f"{s} {z}")
    for _ in range(100):
        if control("GET", "/diagnostics")[1].get("state") in ("paused", "ready"):
            break
        time.sleep(0.1)
    time.sleep(1)


# Start the app against the mock
launch = ["-server", args.mock, "-server-token", "demo", "-control-port", args.port, "-control-token", args.token,
          "-setup-hints", "off", "-profile-picker", "off"]
mock("/mock/reset", {"without_list": False})
if args.sim:
    subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", args.sim, APP] + launch, capture_output=True)
else:
    subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
    time.sleep(1)
    subprocess.run(["open", "-n", "-a", os.path.abspath(args.mac), "--args"] + launch, check=True)
for _ in range(60):
    if control("GET", "/server/status")[0] == 200:
        break
    time.sleep(0.5)
time.sleep(2)

print("\n--- List and negotiation (server from session 40) ---", flush=True)
start()
sp = file_tracks()
check("four subtitle files in the track selection (10001 to 10004)", sorted(sp) == [10001, 10002, 10003, 10004], str(sorted(sp)))
if sp:
    check("10001: ger, file Film.de.srt, not forced, no SDH",
          sp.get(10001, {}).get("language") == "ger" and sp[10001].get("file") == "Film.de.srt"
          and sp[10001].get("forced") is False and sp[10001].get("sdh") is False, json.dumps(sp.get(10001)))
    check("10002: eng, forced", sp.get(10002, {}).get("language") == "eng" and sp[10002].get("forced") is True,
          json.dumps(sp.get(10002)))
    check("10003: ASS, SDH", sp.get(10003, {}).get("codec") == "ASS" and sp[10003].get("sdh") is True, json.dumps(sp.get(10003)))
    check("all playable", all(s.get("playable") for s in sp.values()))
    # The list's field `detected` (server session 64) counts even without ".ocr." in the name; the others stay without
    check("10004: recognized (field of the list), 10001 to 10003 not",
          sp.get(10004, {}).get("recognized") is True and all(sp.get(n, {}).get("recognized") is not True for n in (10001, 10002, 10003)),
          json.dumps({n: sp.get(n, {}).get("recognized") for n in sorted(sp)}))
status = mock("/mock/status")
all_tracks = subtitle_tracks()
own = [s for s in all_tracks if s.get("source") == "container"]
own_forced = [s["number"] for s in own if s.get("forced") and s.get("playable")]
selected = [s["number"] for s in all_tracks if s.get("selected")]
print(f"        the medium's own subtitles: {[(s['number'], s['language'], s.get('forced')) for s in own]}", flush=True)
if own_forced:
    # as with embedded tracks: a forced track of the medium goes first (engine when opening)
    check("Default: forced track of the medium before the forced file", selected == own_forced[:1], str(selected))
    check("no file fetched when opening", status.get("fetches") == {}, json.dumps(status.get("fetches")))
    select(10002)
else:
    check("Default: the forced file 10002 selected automatically", selected == [10002], str(selected))
    check("when opening only the selected forced file fetched", status.get("fetches") == {"10002 webvtt": 1},
          json.dumps(status.get("fetches")))
check("one list, one negotiation", status.get("lists") == 1 and status.get("negotiations") == 1, json.dumps(status))
seek(0.5)
check("forced file: text at 0.5 s", wait_text("File 10002 second 0") == "File 10002 second 0")
seek(1.5)
check("forced file (only every tenth second): no text at 1.5 s", wait_text(None, 2) is None)

s, w = select(10001)
check("select_subtitles 10001", s == 200 and (w.get("track") or {}).get("source") == "file", f"{s} {w}")
seek(5.5)
check("SRT as WebVTT: text at 5.5 s", wait_text("File 10001 second 5") == "File 10001 second 5")
_, d = subtitle_text()
check("Diagnostics: source file from the server, 600 cues", d.get("subtitleSource") == "File from server"
      and (d.get("serverSubtitleFile") or {}).get("cues") == 600, json.dumps({k: d.get(k) for k in ("subtitleSource", "serverSubtitleFile")}))
s, v = control("PATCH", "/playback/offset", {"subtitle_ms": 1000})
check("Offset +1 s: text of the second before", wait_text("File 10001 second 4") == "File 10001 second 4")
control("PATCH", "/playback/offset", {"subtitle_ms": 0})

select(10003)
seek(7.5)
check("ASS from the server as WebVTT: text at 7.5 s", wait_text("File 10003 second 7") == "File 10003 second 7")
select(10004)
seek(8.5)
check("WebVTT in the original (raw only): text at 8.5 s", wait_text("File 10004 second 8") == "File 10004 second 8")
select(10001)
s, w = control("POST", "/subtitles", {"language": "de"})
expected = next((e["number"] for e in own if e["language"] in ("ger", "deu", "de") and not e.get("forced")), 10001)
check(f"Language de: {expected} (track of the medium before file, full before forced, order before SDH)",
      s == 200 and (w.get("track") or {}).get("number") == expected, f"{s} {w}")
status = mock("/mock/status")
check("every file fetched once (10001, 10003 WebVTT; 10004 raw)",
      status.get("fetches") == {"10001 webvtt": 1, "10002 webvtt": 1, "10003 webvtt": 1, "10004 raw": 1},
      json.dumps(status.get("fetches")))
select(None)
check("off: no text", wait_text(None, 2) is None)

print("\n--- Without a list (negotiation only, path file) ---", flush=True)
mock("/mock/reset", {"without_list": True})
start()
sp = file_tracks()
check("from the offer: 10001 and 10002 (SRT, path file; ASS and WebVTT the app cannot read in the original)",
      sorted(sp) == [10001, 10002], str(sorted(sp)))
select(10001)
seek(3.5)
check("SRT in the original: text at 3.5 s", wait_text("File 10001 second 3") == "File 10001 second 3")
status = mock("/mock/status")
check("Original fetched (format=raw)", status.get("fetches", {}).get("10001 raw") == 1, json.dumps(status.get("fetches")))
mock("/mock/reset", {"without_list": False})
control("POST", "/commands", {"command": "stop"})

print(f"\n{counted[0]} checks, {len(failures)} failures", flush=True)
sys.exit(1 if failures else 0)
