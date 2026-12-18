#!/usr/bin/env python3
"""Check state restoration on the Mac (job Engine 29, item 3): search, filter, sort order, scroll position.

The macOS UI test target does not run in the VM (docs/offen.md), so this script launches the built app itself, twice:
first with `-restore aus` (only writes), then with `-restore an`. Scrolling goes via the control API
(`navigate scroll`, scrolls the AppKit scroll view like a hand), checks via `diagnose` (`restore`) and `get_view`.

    DEMO_SYNTHETIC=1600 DEMO_PORT=8781 scripts/demo-server.sh --background
    xcodebuild … -scheme Cinevia-macOS -derivedDataPath build/dd-mac build
    scripts/restore-mac.py [--server http://127.0.0.1:8781]

The existing state (container Caches/Catalog/state.json) is backed up first and put back at the end.

Cases:
1. Filter movies, sort order year, scrolled: remembered with `top`; after the relaunch the same values,
   `roll_result` "gerollt <top>". Independently: a short scroll by a few points remembers the position anew from the
   real visibility; it lies at most one row next to the remembered tile (so the grid really stands there).
2. Search "Winter" with filter movies: after the relaunch the search is in the field, the same hits, no scroll target.

The filter and sort values and the scroll result text are the app's own (German) values.
Exit 0 = everything as expected.
"""
import argparse, json, os, shutil, signal, subprocess, sys, time, urllib.error, urllib.request

a = argparse.ArgumentParser()
a.add_argument("--server", default="http://127.0.0.1:8781")
a.add_argument("--server-token", default="demo")
a.add_argument("--port", default="47889")
a.add_argument("--app", default="build/dd-mac/Build/Products/Debug/Cinevia.app/Contents/MacOS/Cinevia")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
STATE = os.path.expanduser("~/Library/Containers/software.juergenkoller.cinevia/Data/Library/Caches/Catalog/state.json")
errors = []
app = None


def check(ok, text):
    print(("OK    " if ok else "ERROR ") + " " + text)
    if not ok:
        errors.append(text)


def st(m, path, k=None, deadline=60):
    r = urllib.request.Request(B + path, method=m, data=json.dumps(k).encode() if k is not None else None,
                               headers={"Content-Type": "application/json", "Authorization": "Bearer t"})
    try:
        with urllib.request.urlopen(r, timeout=deadline) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read() or b"{}")


def wh():
    return st("GET", "/diagnostics")[1].get("restore") or {}


def elements():
    return {e.get("id"): e for e in st("GET", "/view")[1].get("elements") or []}


def tiles():
    return sorted(i for i in elements() if i and (i.startswith("title:") or i.startswith("series:")))


def launch(on):
    global app
    app = subprocess.Popen([args.app, "-server", args.server, "-server-token", args.server_token,
                            "-setup-hints", "off", "-control-port", args.port, "-control-token", "t",
                            "-restore", "on" if on else "off"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    end = time.time() + 60
    while time.time() < end:
        try:
            s, v = st("GET", "/view", deadline=5)
            if s == 200 and v.get("screen") == "library" and tiles():
                return
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(0.5)
    raise SystemExit("App not ready (library without tiles)")


def terminate():
    global app
    if app:
        time.sleep(1)  # writing in the background
        app.send_signal(signal.SIGTERM)
        try:
            app.wait(10)
        except subprocess.TimeoutExpired:
            app.kill()
        app = None


def wait(condition, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        v = condition()
        if v:
            return v
        time.sleep(0.5)
    return None


backup = STATE + ".backup-check"
had = os.path.exists(STATE)
if had:
    shutil.copy2(STATE, backup)
try:
    # 1. Filter, sort order, scroll position
    launch(False)
    st("POST", "/view", {"activate": "filter"})  # all -> movies
    with_sort = "sort" in elements()
    if with_sort:
        st("POST", "/view", {"activate": "sort"})
    time.sleep(5)  # newly sorted list loaded
    # One request is enough: the abort "after one row" (Engine 29) was a main thread stall in diagnose
    # (AVPlayer.eligibleForHDRPlayback, Engine 30); the request now names reason and end (longest gap)
    st("POST", "/view", {"scroll": 3000, "scroll_seconds": 2})
    # library_last.scroll as CatalogLoad.swift writes it (running, points)
    rs = wait(lambda: (lambda r: r if r.get("running") is False else None)(
        (st("GET", "/diagnostics")[1].get("library_last") or {}).get("scroll") or {}), 15) or {}
    total = rs.get("points") or 0
    rs["total"] = total
    time.sleep(1)
    check(total > 3000, f"scrolled: {rs}")
    g = wait(lambda: (wh().get("saved_library") or {}).get("top") and wh()["saved_library"], 15) \
        or wh().get("saved_library") or {}
    top = g.get("top")
    d = st("GET", "/diagnostics")[1]
    row = [x.get("id") for x in st("GET", "/view")[1].get("elements") or []
           if (x.get("id") or "").startswith(("title:", "series:"))]
    print(f"      scrolled {((d.get('library_last') or {}).get('scroll') or {})}, visible "
          f"{(d.get('restore') or {}).get('visible_tiles')} tiles, top index "
          f"{row.index(top) if top in row else '-'} of {len(row)}")
    check(bool(top), f"scroll position remembered: {g}")
    check(g.get("filter") == "movies", f"filter remembered: {g.get('filter')}")
    sort_order = g.get("sort")
    if with_sort:
        check(sort_order == "year", f"sort order remembered: {sort_order}")
    terminate()
    try:
        saved = json.load(open(STATE)).get("library") or {}
    except (OSError, ValueError):
        saved = {}
    check(saved.get("top") == top and saved.get("filter") == "movies", f"on disk: {saved}")

    launch(True)
    w = wait(lambda: wh().get("roll_result") and wh(), 20) or {}
    restored = w.get("library_restored") or {}
    check(restored.get("filter") == "movies" and restored.get("top") == top, f"restored: {restored}")
    if with_sort:
        check(restored.get("sort") == sort_order, f"sort order restored: {restored.get('sort')}")
    res = w.get("roll_result") or ""
    check(res.startswith(f"gerollt {top}"), f"roll_result: {res}")
    e = elements()
    check((e.get("filter") or {}).get("text") == "movies", f"filter in the view: {(e.get('filter') or {}).get('text')}")
    # Independently: scroll a few points, remember the position anew from the real visibility
    time.sleep(1)
    st("POST", "/view", {"scroll": 20, "scroll_seconds": 0.5})
    time.sleep(2)
    new = (wh().get("saved_library") or {}).get("top")
    check(new is not None, f"remembered after a short scroll: {new}")
    # Distance in the order of the tiles (get_view): at most two rows (columns <= 8 on the Mac)
    row = [x.get("id") for x in st("GET", "/view")[1].get("elements") or []
           if (x.get("id") or "").startswith(("title:", "series:"))]
    if new in row and top in row:
        check(abs(row.index(new) - row.index(top)) <= 16, f"grid stands at the tile: {top} -> {new}")
    else:
        check(False, f"tiles not in the view: {top} {new} ({len(row)} tiles)")
    terminate()

    # 2. Search
    launch(False)
    st("POST", "/view", {"search": "Winter"})
    g = wait(lambda: (wh().get("saved_library") or {}).get("search") == "Winter" and wh()["saved_library"], 15) or {}
    check(g.get("search") == "Winter", f"search remembered: {g}")
    st("POST", "/view", {"activate": "filter"})  # launched with off: all -> movies
    g = wait(lambda: (wh().get("saved_library") or {}).get("filter") == "movies" and wh()["saved_library"], 15) or {}
    check(g.get("filter") == "movies" and g.get("search") == "Winter", f"search and filter remembered: {g}")
    check(g.get("top") is None, f"another list starts at the top: {g.get('top')}")
    time.sleep(2)
    before = tiles()
    check(len(before) > 0, f"hits: {len(before)}")
    terminate()
    launch(True)
    e = wait(lambda: (elements().get("search") or {}).get("text") == "Winter" and elements(), 20) or {}
    check((e.get("search") or {}).get("text") == "Winter", "search in the field")
    after = wait(lambda: tiles() == before and before, 15)
    check(after == before, f"the same hits ({len(before)})")
    check(wh().get("roll_target") is None, "no scroll target")
    terminate()
finally:
    terminate()
    if had:
        shutil.move(backup, STATE)
    elif os.path.exists(STATE):
        os.remove(STATE)

print("RESULT", "everything as expected" if not errors else f"{len(errors)} errors")
sys.exit(1 if errors else 0)
