#!/usr/bin/env python3
"""Measure a catalog with 10,000 titles in the app (job Engine 25, point 3): start up to the first tile (cold and from
the cache), scrolling (missed frames, stutters, posters: requested, fetched, queue, tail after stopping), search,
memory. Check fields with limits, result as JSON.

Before:
    DEMO_SYNTHETIC=10000 DEMO_PORT=8780 scripts/demo-server.sh --background     # 9000 movies, 50 series of 20 episodes
    scripts/catalog-load-check.py [--mac <Cinevia.app>] [--sim <udid>] [--json build/catalog-load-mac.json]

The synthetic catalog has no posters. The tool therefore starts a proxy server (--poster-port, default 8781) that
gives every title and every series a poster (`poster` in `/titles` and `/series`, protocol v2) and delivers it as
PNG, each image after --image-delay ms (default 40, like a Pi under load); it passes everything else on. It counts
image requests and how many ran at the same time.

Scrolling: on the Mac and in the iOS simulator through the control API (`navigate` with `scroll`, evenly --scroll
points/s for --scroll-seconds); on tvOS the focus scrolls, there `FluidityTests` measures with the remote
(`--tvos-ui`, needs build-for-testing in build/dd-tv).
"""
import argparse
import http.client
import json
import os
import shutil
import struct
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
APP = "software.juergenkoller.cinevia"

a = argparse.ArgumentParser(description=__doc__.splitlines()[0])
a.add_argument("--mac", default=os.path.join(ROOT, "build", "dd-mac", "Build", "Products", "Debug", "Cinevia.app"))
a.add_argument("--sim", help="iOS or tvOS simulator (UDID) instead of the Mac app")
a.add_argument("--target", default="http://127.0.0.1:8780", help="synthetic server (DEMO_SYNTHETIC=10000)")
a.add_argument("--poster-port", type=int, default=8781)
a.add_argument("--image-delay", type=int, default=40, help="ms per poster request")
a.add_argument("--port", default="47896")
a.add_argument("--token", default="t")
a.add_argument("--scroll", type=float, default=3000, help="points per second")
a.add_argument("--scroll-seconds", type=float, default=20)
a.add_argument("--tvos-ui", action="store_true", help="tvOS: scroll with FluidityTests (xcodebuild test-without-building)")
a.add_argument("--json", help="write the result as JSON here")
a.add_argument("--start-only", action="store_true", help="only start cold and warm (without scrolling, search)")
a.add_argument("--keep-open", type=float, default=0, metavar="S",
               help="afterwards keep the app and the proxy server running for this many seconds (run W synthetic, docs/device-test.md)")
args = a.parse_args()
B = f"http://127.0.0.1:{args.port}/api/v2"
POSTER = f"http://127.0.0.1:{args.poster_port}"
# Media server lists (protocol v2)
TITLES, SERIES = "/api/v2/titles", "/api/v2/series"
failures, result = [], {"platform": "tvOS" if args.sim and "TV" in (args.sim or "").upper() else None}


# --- Proxy server with posters ----------------------------------------------------------------------------------------

def png(width, height, color):
    """PNG with a gradient (does not compress away completely, like a poster)"""
    rows = b"".join(b"\x00" + b"".join(bytes([(color[0] + y) % 256, (color[1] + x) % 256, color[2]]) for x in range(width))
                    for y in range(height))

    def chunk(kind, d):
        return struct.pack(">I", len(d)) + kind + d + struct.pack(">I", zlib.crc32(kind + d) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 6)) + chunk(b"IEND", b""))


IMAGES = [png(200, 300, ((i * 53) % 256, (i * 97) % 256, (i * 31) % 256)) for i in range(8)]
STATUS = {"images": 0, "concurrent": 0, "max_concurrent": 0, "title_pages": 0, "series_pages": 0, "search": 0,
          "pages_ms": 0.0}
LOCK = threading.Lock()
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "host"}


class Proxy(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *x):
        pass

    def send(self, status, data, content_type, headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def forward(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        u = urllib.parse.urlsplit(args.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        c.request(self.command, self.path, body=body, headers={k: v for k, v in self.headers.items() if k.lower() not in HOP})
        r = c.getresponse()
        data = r.read()
        c.close()
        return r.status, data, {k: v for k, v in r.getheaders() if k.lower() not in HOP | {"content-length"}}

    def handle_request(self):
        path = urllib.parse.urlsplit(self.path).path
        if path.endswith("/images/poster"):
            with LOCK:
                STATUS["images"] += 1
                STATUS["concurrent"] += 1
                STATUS["max_concurrent"] = max(STATUS["max_concurrent"], STATUS["concurrent"])
            time.sleep(args.image_delay / 1000)
            with LOCK:
                STATUS["concurrent"] -= 1
            return self.send(200, IMAGES[hash(path) % len(IMAGES)], "image/png",
                             {"Cache-Control": "max-age=86400", "ETag": '"%x"' % (hash(path) & 0xFFFFFF)})
        t0 = time.time()
        status, data, headers = self.forward()
        if status == 200 and path in (TITLES, SERIES) and self.command == "GET":
            try:
                o = json.loads(data)
                for e in o.get("items", []):
                    if "id" in e and not e.get("poster"):
                        e["poster"] = "%s/%s/images/poster" % (path, e["id"])
                data = json.dumps(o).encode()
                with LOCK:
                    STATUS["series_pages" if path == SERIES else "title_pages"] += 1
                    STATUS["pages_ms"] += (time.time() - t0) * 1000
                    if "search=" in self.path:
                        STATUS["search"] += 1
            except ValueError:
                pass
        self.send(status, data, headers.pop("Content-Type", "application/json"), headers)

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_HEAD = lambda self: self.handle_request()


# --- Control of the app -----------------------------------------------------------------------------------------------

def request(url, m="GET", k=None, token=None, timeout=70):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = f"Bearer {token}"
    r = urllib.request.Request(url, method=m, data=json.dumps(k).encode() if k is not None else None, headers=h)
    try:
        with urllib.request.urlopen(r, timeout=timeout) as x:
            return x.status, json.loads(x.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, ConnectionError, TimeoutError, OSError):
        return 0, {}


def control(m, p, k=None):
    return request(B + p, m, k, args.token)


def diagnose():
    return control("GET", "/diagnostics")[1]


def check(text, ok, value=""):
    print(("ok     " if ok else "FAILURE ") + text + (f": {value}" if value != "" else ""), flush=True)
    if not ok:
        failures.append(text)


def clear_caches():
    if args.sim:
        c = subprocess.run(["xcrun", "simctl", "get_app_container", args.sim, APP, "data"], capture_output=True, text=True).stdout.strip()
        base = os.path.join(c, "Library", "Caches") if c else None
    else:
        base = os.path.expanduser(f"~/Library/Containers/{APP}/Data/Library/Caches")
    # Cache folders of the app (Catalog.swift, Poster.swift)
    for n in ("Catalog", "Poster", "Backdrop"):
        if base:
            shutil.rmtree(os.path.join(base, n), ignore_errors=True)
    if base:
        shutil.rmtree(os.path.join(base, APP), ignore_errors=True)   # URLCache


def launch_app():
    start = ["-server", POSTER, "-server-token", "demo", "-control-port", args.port, "-control-token", args.token,
             "-setup-hints", "off", "-profile-picker", "off"]
    if args.sim:
        subprocess.run(["xcrun", "simctl", "terminate", args.sim, APP], capture_output=True)
        time.sleep(1)
        subprocess.run(["xcrun", "simctl", "launch", args.sim, APP] + start, capture_output=True)
    else:
        subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
        time.sleep(1.5)
        # The app's output into a file (an abort without a crash report is invisible otherwise)
        log = os.path.join(ROOT, "build", "catalog-load-mac-app.log")
        with open(log, "a") as f:
            f.write("\n=== Start %s ===\n" % time.strftime("%H:%M:%S"))
        subprocess.run(["open", "-n", "--stdout", log, "--stderr", log, "-a", os.path.abspath(args.mac), "--args"] + start, check=True)


def wait_library(timeout=180):
    """until the first tile is there and the catalog is loaded from the server; returns library_last"""
    end = time.time() + timeout
    m = {}
    while time.time() < end:
        d = diagnose()
        m = d.get("library_last") or {}
        if m.get("first_tile_ms") is not None and m.get("catalog_server"):
            return m, d
        time.sleep(0.5)
    return m, diagnose()


def memory_mb(d):
    return ((d.get("memory") or {}).get("ranges") or {}).get("footprint_mb")


def footprint_history(seconds=10):
    """Footprint per second after the start (peak while loading the catalog or memory that stays?)"""
    v = []
    for _ in range(seconds):
        time.sleep(1)
        v.append(memory_mb(diagnose()))
    return v


def start(name):
    STATUS.update(images=0, max_concurrent=0, title_pages=0, series_pages=0, search=0, pages_ms=0.0)
    launch_app()
    m, d = wait_library()
    ks = m.get("catalog_server") or {}
    time.sleep(3)
    d2 = diagnose()
    r = {"first_tile_ms": m.get("first_tile_ms"), "first_tile_from": m.get("first_tile_from"),
         "catalog_load_ms": ks.get("laden_ms"), "catalog_pages": ks.get("pages"), "catalog_titles": ks.get("title"),
         "group_ms": ks.get("group_ms"), "disk_write_ms": ks.get("disk_ms"),
         "disk_read": m.get("catalog_disk"), "entries": m.get("items"),
         "memory_mb": memory_mb(d2), "poster": (d2.get("library_last") or {}).get("poster"),
         # Engine 33: memory ranges at the start (malloc, iosurface, …) and history of the footprint up to 10 s later
         "ranges": ((d2.get("memory") or {}).get("ranges") or {}),
         "footprint_history": footprint_history(),
         "image_requests": STATUS["images"], "title_pages": STATUS["title_pages"], "series_pages": STATUS["series_pages"],
         "server_pages_ms": round(STATUS["pages_ms"])}
    print(f"\n--- Start {name} ---\n" + json.dumps(r, ensure_ascii=False), flush=True)
    return r


# --- Flow -------------------------------------------------------------------------------------------------------------

server = ThreadingHTTPServer(("127.0.0.1", args.poster_port), Proxy)
threading.Thread(target=server.serve_forever, daemon=True).start()
s, z = request(args.target + TITLES + "?limit=1", token="demo")
check("synthetic server with 10,000 titles", s == 200 and (z.get("total") or 0) >= 9000, z.get("total"))
if s != 200:
    sys.exit(2)
devices = json.loads(subprocess.run(["xcrun", "simctl", "list", "devices", "-j"], capture_output=True, text=True).stdout or "{}")
devices = [(rt, g) for rt, gs in (devices.get("devices") or {}).items() for g in gs]
if args.sim:
    rt = next((rt for rt, g in devices if g.get("udid") == args.sim), "")
    result["platform"] = "tvOS" if "tvOS" in rt else "iOS"
else:
    result["platform"] = "macOS"
# The control API of all platforms listens on the same port of the Mac: an app in another simulator or on the Mac
# would answer instead of the measured one (it happened: a tvOS run measured the still running iOS app). So quit all.
for _, g in devices:
    if g.get("state") == "Booted":
        subprocess.run(["xcrun", "simctl", "terminate", g["udid"], APP], capture_output=True)
subprocess.run(["pkill", "-f", "Cinevia.app/Contents/MacOS"], capture_output=True)
time.sleep(1.5)
check("Control port free before the start (no other instance of the app answers)", control("GET", "/diagnostics")[0] == 0)
if failures:
    sys.exit(2)
print(f"Platform {result['platform']}, posters {args.image_delay} ms each", flush=True)

clear_caches()
cold = start("cold (without cache)")
warm = start("warm (catalog and posters on disk)")
result.update(cold=cold, warm=warm)

if not args.start_only:
    # Scrolling
    if result["platform"] != "tvOS":
        d0 = diagnose()
        p0 = (d0.get("library_last") or {}).get("poster") or {}
        STATUS.update(images=0, max_concurrent=0)
        control("POST", "/view", {"screen": "library", "scroll": args.scroll, "scroll_seconds": args.scroll_seconds})
        begin = time.time()
        rs = {}
        while time.time() - begin < args.scroll_seconds + 15:
            rs = ((diagnose().get("library_last") or {}).get("scroll") or {})
            if not rs.get("running"):
                break
            time.sleep(0.25)
        stop = time.time()
        # Tail: until no poster request waits or runs any more (visible tiles have their image)
        tail = None
        while time.time() - stop < 60:
            p = ((diagnose().get("library_last") or {}).get("poster") or {})
            if p.get("waiting", 1) == 0 and STATUS["concurrent"] == 0:
                tail = round((time.time() - stop) * 1000)
                break
            time.sleep(0.1)
        d1 = diagnose()
        m1 = d1.get("library_last") or {}
        p1 = m1.get("poster") or {}
        last = (d1.get("ui") or {}).get("last") or {}
        scroll = {"points_per_s": args.scroll, "seconds": rs.get("seconds"), "points": rs.get("punkte"), "at_end": rs.get("at_end"),
                  "missed_per_s": last.get("missed_per_second"), "longest_stutter_ms": last.get("longest_stutter_ms"),
                  "stutter_time_ms_per_s": last.get("stutter_time_ms_per_s"), "tick_hz": (d1.get("ui") or {}).get("clock_hz"),
                  "tiles_appeared": m1.get("tiles_appeared"),
                  "posters_requested": (p1.get("requested") or 0) - (p0.get("requested") or 0),
                  "posters_fetched": (p1.get("fetched") or 0) - (p0.get("fetched") or 0),
                  "posters_skipped": (p1.get("uebersprungen") or 0) - (p0.get("uebersprungen") or 0),
                  "posters_evicted": p1.get("evicted"), "posters_in_memory_mb": p1.get("in_memory_mb"),
                  "waiting_max": p1.get("waiting_max"), "wait_time_ms_max": p1.get("wait_time_ms_max"),
                  "image_requests_server": STATUS["images"], "concurrent_max": STATUS["max_concurrent"],
                  "tail_ms": tail, "memory_mb": memory_mb(d1)}
        print("\n--- Scrolling ---\n" + json.dumps(scroll, ensure_ascii=False), flush=True)
        result["scroll"] = scroll
    elif args.tvos_ui:
        file = os.path.join(ROOT, "build", "catalog-load-fluidity-tv.json")
        env = dict(os.environ, TEST_RUNNER_CINEVIA_SYNTHETIC=POSTER, TEST_RUNNER_FLUIDITY_FILE=file)
        if os.path.exists(file):
            os.remove(file)
        r = subprocess.run(["xcodebuild", "test-without-building", "-project", "Cinevia.xcodeproj", "-scheme", "Cinevia-tvOS",
                            "-derivedDataPath", "build/dd-tv", "-destination", f"platform=tvOS Simulator,id={args.sim}",
                            "-only-testing:Cinevia-tvOS-UITests/FluidityTests"], cwd=ROOT, env=env,
                           capture_output=True, text=True, timeout=900)
        with open(os.path.join(ROOT, "build", "catalog-load-fluidity-tv.log"), "w") as log:
            log.write(r.stdout + r.stderr)
        try:
            result["scroll"] = json.load(open(file))
        except (OSError, ValueError):
            result["scroll"] = {"error": r.stdout[-2000:]}
        print("\n--- Scrolling (FluidityTests) ---\n" + json.dumps(result["scroll"], ensure_ascii=False)[:1500], flush=True)
        launch_app()
        wait_library()

    # Search: three terms, time until the hits are there (the app's measurement last_ms and from outside)
    searches = []
    for text in ["Stern 4711", "Schatten", "Folge 7"]:
        t0 = time.time()
        s, v = control("POST", "/view", {"screen": "library", "search": text})
        # The app searches at the server while typing (250 ms delay): wait until the request for this text is done
        z = {}
        while time.time() - t0 < 15:
            z = diagnose().get("search") or {}
            if z.get("last_text") == text and z.get("in_flight") == 0 and z.get("last_ms") is not None:
                break
            time.sleep(0.05)
        outside = round((time.time() - t0) * 1000)
        searches.append({"text": text, "status": s, "app_ms": z.get("last_ms"), "hits": z.get("last_hits"), "outside_ms": outside})
    control("POST", "/view", {"screen": "library", "search": ""})
    print("\n--- Search ---\n" + json.dumps(searches, ensure_ascii=False), flush=True)
    result["search"] = searches

    # Search and filter (Engine 33, point 3) through PATCH /library/filter (waits until the list is there): duration,
    # entries afterwards and catalog pages the app fetched from the server for it (back to the whole catalog: 20 pages
    # would be the whole catalog again, about 10 s at the request limit)
    time.sleep(12)   # the catalog from clearing above is through
    filter_steps = []
    for name, k in [("Search Schatten", {"search": "Schatten"}), ("Clear search", {"search": ""}),
                    ("Movies only", {"kind": "movies"}), ("Series only", {"kind": "series"}), ("All", {"kind": "all"}),
                    ("Sort by year", {"sort": "year"}), ("Sort back", {"sort": ""}),
                    ("Search Stern, then clear", None)]:
        if k is None:
            control("PATCH", "/library/filter", {"search": "Stern"})
            k = {"search": ""}
        pages0 = STATUS["title_pages"] + STATUS["series_pages"]
        t0 = time.time()
        s, v = control("PATCH", "/library/filter", k)
        ms = round((time.time() - t0) * 1000)
        m = (diagnose().get("library_last") or {})
        filter_steps.append({"step": name, "status": s, "ms": ms, "entries": m.get("items"),
                             "catalog_pages": STATUS["title_pages"] + STATUS["series_pages"] - pages0 - (1 if "search" in k and k["search"] else 0)})
    print("\n--- Search and filter ---\n" + json.dumps(filter_steps, ensure_ascii=False), flush=True)
    result["filter"] = filter_steps
    result["memory_end_mb"] = memory_mb(diagnose())

# --- Check fields (limits: docs/offen.md 1c) ---
print("\n--- Check fields ---", flush=True)
k, w = result["cold"], result["warm"]
check("cold: catalog complete (9000 movies and 1000 episodes)", (k.get("catalog_titles") or 0) >= 10000, k.get("catalog_titles"))
# Cold: the whole catalog (20 pages of 500) costs 200 tokens at the server (weight limit/50 per page), the bucket holds 60
# and refills 20 per second (default, also on the Pi): at least 7 s, measured with the grid of the 429 wait times 9.7-10.2 s.
# Limits therefore separate: loading the catalog under 11 s (server), the app's share up to the first tile under 3 s.
# Warm (catalog from disk): Mac under 1.5 s from process start, simulator 3 s (there the process start dominates;
# reading the disk and grouping are the same 0.2 s). docs/offen.md 1c.
sim = bool(args.sim)
kl = k.get("catalog_load_ms")
check("cold: catalog from the server under 11000 ms (request limit: 10,000 titles at least 7 s)", (kl or 1e9) < 11000, kl)
check("cold: the app's share up to the first tile under 3000 ms", kl is not None and (k.get("first_tile_ms") or 1e9) - kl < 3000,
      None if kl is None else round((k.get("first_tile_ms") or 0) - kl))
# first_tile_from: "disk" or "server" (CatalogLoad.swift)
check("warm: first tile from the cache", w.get("first_tile_from") == "disk", w.get("first_tile_from"))
limit_warm = 3000 if sim else 1500
check("warm: first tile under %d ms from process start" % limit_warm, (w.get("first_tile_ms") or 1e9) < limit_warm, w.get("first_tile_ms"))
pl = w.get("disk_read") or {}
check("warm: reading the disk and grouping under 500 ms", (pl.get("disk_ms") or 1e9) + (pl.get("group_ms") or 0) < 500,
      round((pl.get("disk_ms") or 0) + (pl.get("group_ms") or 0), 1))
check("Start: at most 60 posters requested (visible tiles only)", (k.get("image_requests") or 0) <= 60, k.get("image_requests"))
check("Memory after the start under 300 MB", (k.get("memory_mb") or 1e9) < 300, k.get("memory_mb"))
r = result.get("scroll") or {}
if "tail_ms" in r:
    check("Scrolling: at most 6 missed frames per second", (r.get("missed_per_s") or 0) <= 6, r.get("missed_per_s"))
    check("Scrolling: longest stutter under 100 ms", (r.get("longest_stutter_ms") or 0) < 100, r.get("longest_stutter_ms"))
    check("Scrolling: posters after stopping in under 2000 ms", r.get("tail_ms") is not None and r["tail_ms"] < 2000, r.get("tail_ms"))
    check("Scrolling: at most 4 image requests at the same time at the server", (r.get("concurrent_max") or 0) <= 4, r.get("concurrent_max"))
    check("Scrolling: poster memory within the limit", (r.get("posters_in_memory_mb") or 0) <= 165, r.get("posters_in_memory_mb"))
    check("Scrolling: memory under 500 MB", (r.get("memory_mb") or 1e9) < 500, r.get("memory_mb"))
if "gesamt" in r:
    # tvOS (FluidityTests, keys of the app's "ui" diagnostics plus press and duration_s): the focus scrolls row by row
    # with the remote (400 presses, 4 per second intended). Limits not as on iOS: even the small catalog (660 tiles,
    # offen.md 0i) has 9.3 missed frames/s in the simulator and 104 ms (debug, rendering in software); 10,000 titles may
    # deviate by at most a third. The value that counts comes from the Apple TV. Hard is the time per press: over 1 s
    # the focus engine stalls (before: 5.5 s per press).
    g = r["gesamt"] or {}
    longest = g.get("longest_stutter_ms")
    check("Scrolling (tvOS, focus): on average under 1 s per press", r.get("press") and r.get("duration_s")
          and r["duration_s"] / r["press"] < 1, f"{r.get('duration_s')} s / {r.get('press')}")
    check("Scrolling (tvOS, focus): at least 300 presses moved (about 1800 tiles)", (r.get("press") or 0) >= 300, r.get("press"))
    check("Scrolling (tvOS, focus): at most 12 missed frames per second (0i: 9.3)", (g.get("missed_per_second") or 99) <= 12,
          g.get("missed_per_second"))
    check("Scrolling (tvOS, focus): longest stutter under 200 ms", (longest or 1e9) < 200, longest)
elif result["platform"] == "tvOS" and not args.start_only:
    check("Scrolling (tvOS): FluidityTests ran (--tvos-ui)", False, (r or {}).get("error", "without --tvos-ui")[:300] if r else "without --tvos-ui")
for f in result.get("filter") or []:
    # Back to the whole catalog (clear search, sort back): at once from memory, not 20 pages again
    check(f"Filter '{f['step']}': under 1000 ms, at most 1 catalog page", f["status"] == 200 and f["ms"] < 1000
          and (f.get("catalog_pages") or 0) <= 1, f"{f['ms']} ms, {f.get('catalog_pages')} pages, {f.get('entries')} entries")
for s in result.get("search") or []:
    check(f"Search '{s['text']}': under 1000 ms (app)", s.get("app_ms") is not None and s["app_ms"] < 1000, s.get("app_ms"))
result["failures"] = failures
if args.json:
    with open(args.json, "w") as f:
        json.dump(result, f, ensure_ascii=False, indent=1)
print(f"\n{len(failures)} failures", flush=True)
if args.keep_open > 0:
    # Run W synthetic: the app is in the library with 10,000 titles and posters; device-test-control.py
    # --address http://127.0.0.1:<port> --token <token> now runs run W against it
    print(f"App and proxy server stay open for {args.keep_open:.0f} s (control {B}, token {args.token})", flush=True)
    time.sleep(args.keep_open)
server.shutdown()
sys.exit(1 if failures else 0)
