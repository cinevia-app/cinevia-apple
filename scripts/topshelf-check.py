#!/usr/bin/env python3
"""Check the tvOS Top Shelf: demo server, pair the app in the tvOS simulator, load the library, then `get_top_shelf`.

    scripts/topshelf-check.py [--device "Engine-Test Apple TV 4K"]      # build and install the app first

Checks: snapshot with the Continue Watching entries, posters as files, deep links (play, show) with the app's
scheme; then the play link of the first entry through open_link (the same path as a tap in the Top Shelf) and
`get_state` (plays the title from the server's position). What the extension makes of it only the device shows;
the extension reads the same file (TopShelfSnapshot.swift).
"""
import argparse, importlib.util, json, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("completeness", os.path.join(HERE, "control-completeness.py"))
completeness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(completeness)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--device", default="Engine-Test Apple TV 4K", help="simulator name or UDID")
    p.add_argument("--port", type=int, default=47893)
    p.add_argument("--demo-port", type=int, default=8799)
    a = p.parse_args()
    completeness.restart_demo(a.demo_port)
    completeness.restart_app(a.device, a.port, "topshelf")
    time.sleep(2)
    app = completeness.App("http://127.0.0.1:%d" % a.port, "topshelf")
    app.load_routes()
    run = completeness.Run(app, "rest", os.path.join(completeness.ROOT, "build", "demo", "server.log"))
    r = run.call
    e = r("get_settings") or {}
    scheme = next((x["value"] for x in e.get("settings", []) if x["name"] == "app.url_scheme"), "?")
    r("connect_server", {"address": "http://127.0.0.1:%d" % a.demo_port})
    lines = len(open(run.demo_log, errors="replace").read().splitlines())
    r("pair_server", {})
    code = run.pairing_code(lines)
    r("pair_server", {"code": code}, step="pair_server (code)")
    run.view(screen="library")
    t = None
    for _ in range(40):
        t = r("get_top_shelf", step="get_top_shelf")
        if t and t.get("items"):
            break
        time.sleep(0.5)
    # Entry keys of the snapshot as TopShelf.swift writes them (title_id, play, show, frame_bytes)
    entries = (t or {}).get("items", [])
    run.check("Top Shelf: entries from Continue Watching", len(entries) >= 2, json.dumps(t, ensure_ascii=False)[:400])
    run.check("Top Shelf: posters as files", entries and all(x.get("frame_bytes", 0) > 1000 for x in entries),
              str([(x.get("title_id"), x.get("frame"), x.get("frame_bytes")) for x in entries]))
    run.check("Top Shelf: links with the app's scheme", entries and all(x["play"].startswith(scheme + "://play/")
              and x["show"].startswith(scheme + "://") for x in entries), str([(x["play"], x["show"]) for x in entries]))
    if entries:
        x = entries[0]
        r("open_link", {"url": x["play"]}, step="open_link (Top Shelf play)")
        z = r("get_state")
        run.check("Tap plays the title", z and z.get("title_id") == x["title_id"] and z.get("status") in ("playing", "loading"), str(z)[:300])
        a2 = r("open_link", {"url": x["show"]}, step="open_link (Top Shelf show)")
        run.check("Show opens title or series", a2 and a2.get("screen") in ("title", "series"), str(a2)[:200])
    r("forget_server")
    failures = [x for x in run.results if not x[3]]
    for x in run.results:
        print("%s %-45s %s" % ("ok     " if x[3] else "FAILURE", x[1][:45], x[4][:300]))
    print("%d steps, %d failures" % (len(run.results), len(failures)))
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
