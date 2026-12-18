#!/usr/bin/env python3
"""Cockpit: see the app's image and control it, as a web page in the Mac's browser (docs/analyse-web-debug-apple-tv.md, variant c).

    # Mac app or simulator in test mode (app started with -control-port 47890 -control-token t):
    scripts/cockpit.py --address http://127.0.0.1:47890 --token t
    # Apple TV or iPad on the LAN (control on, "On the local network"); the first time pairing by PIN from the screen:
    scripts/cockpit.py --address https://192.168.178.127:47812 --fingerprint <sha256 from Settings > API & MCP>
    # Measurement series like section 2 of the analysis (duration and size per image, continuous polling, main thread stalls):
    scripts/cockpit.py --address http://127.0.0.1:47890 --token t --measure [--measure-title tit-2005]

The script listens only on 127.0.0.1 and prints an address with a random session key at start; open it in the
browser (or --open). It forwards /api/v2/... to the app and sets the token there: the browser never sees the token.
To the app HTTPS with a pinned fingerprint (scripts/control_connection.py, like device-test-control.py); the token
is kept in --state-file (0600), the same file as for the device test.

Protection of the local server: Host must be 127.0.0.1 or localhost (DNS rebinding), a sent Origin must be our own,
every request needs the session cookie (HttpOnly, SameSite=Strict). The app's token, pairing and access grant routes
are not forwarded (otherwise a token would reach the browser).

Page: on the left the image (rate selectable; default menus 2/s, playback 1/s, one right after every command), on
the right the elements from get_view (click = activate, Alt-click = focus), below state, HUD numbers and log. Keys:
arrows = move focus, Enter = activate, Esc/Backspace = back, Space = pause/resume, J/L = -10/+10 s.
From app build 12: JPEG, focus frame in the image, click into the image, move_focus, press_key also on tvOS.

System image (--device <name|udid>): button "System image" runs `xcrun devicectl device capture screenshot` with a
time limit (the system's image, with system parts; the device must be paired with Xcode). Without --device there is
no such button.

Real remote keys (--pyatv): via the third-party package pyatv (MIT licence, https://pyatv.dev) in its own venv under
build/cockpit-venv, never in the repo, never in the app or the server. Set up and pair once (PIN on the TV):
    scripts/cockpit.py --pyatv-setup                      # creates the venv and installs pyatv
    scripts/cockpit.py --pyatv-pair <ip of the Apple TV>  # protocol Companion; key in ~/.cinevia-cockpit-pyatv.json (0600)
scripts/cockpit_pyatv.py does the work with the venv's Python (holds the connection, one line per key).
Then `--pyatv <ip>`: the page shows remote keys (arrows, select, menu, home, play/pause). Without --pyatv everything
else stays usable. pyatv re-implements Apple protocols; a tvOS update can break it.

Python standard library only (pyatv runs as a separate process in its venv).
"""
import argparse, hmac, http.client, json, os, re, secrets, select, socket, statistics, subprocess, sys, tempfile, threading, time, urllib.parse, webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from control_connection import Aborted, Control, connection, obtain_token  # noqa: E402

PAGE = os.path.join(HERE, "cockpit")
FILES = {"": ("index.html", "text/html; charset=utf-8"), "index.html": ("index.html", "text/html; charset=utf-8"),
         "cockpit.js": ("cockpit.js", "text/javascript; charset=utf-8"), "cockpit.css": ("cockpit.css", "text/css; charset=utf-8")}
CSP = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
# Never forward: responses or effects that would bring a token into the browser or change access grants
BLOCKED = re.compile(r"^/api/v2/(tokens|pairing|access-grants)(/|$)")
FORWARDED_HEADERS = ("Content-Type", "X-View-Link", "X-Screen", "X-Image-Hint", "X-Image-Ms", "X-Image-Main-Thread-Ms", "Retry-After", "Server-Timing")
VENV = os.path.join(ROOT, "build", "cockpit-venv")
PYATV_STATE = os.path.expanduser("~/.cinevia-cockpit-pyatv.json")
PYATV_KEYS = ("up", "down", "left", "right", "select", "menu", "home", "play_pause", "top_menu", "home_hold")


class Link:
    """Connections to the app: one per thread (keep-alive), over https pinned on every connect."""

    def __init__(self, st):
        self.st = st
        self.local = threading.local()

    def request(self, method, path, body=None, headers=None, timeout=20):
        k = {"Authorization": "Bearer " + self.st.token}
        k.update(headers or {})
        for attempt in (0, 1):
            v = getattr(self.local, "v", None)
            fresh = v is None
            if fresh:
                v = self.local.v = connection(self.st, timeout)
            try:
                v.timeout = timeout
                if v.sock:
                    v.sock.settimeout(timeout)
                v.request(method, path, body=body, headers=k)
                a = v.getresponse()
                data = a.read()
                return a.status, a.headers, data
            except (http.client.HTTPException, OSError) as f:
                v.close()
                self.local.v = None
                # The app may already have closed a reused connection (idle 30 s): retry once.
                # Writing requests only when nothing arrived (old connection, error while sending)
                if attempt == 0 and not fresh and (method == "GET" or isinstance(f, (BrokenPipeError, ConnectionResetError,
                                                                                     http.client.RemoteDisconnected))):
                    continue
                raise

    def json(self, method, path, body=None, timeout=20):
        s, _, d = self.request(method, "/api/v2" + path, json.dumps(body).encode() if body is not None else None,
                               {"Content-Type": "application/json"} if body is not None else None, timeout)
        try:
            return s, json.loads(d) if d else None
        except ValueError:
            return s, {"raw": d[:200].decode(errors="replace")}


PYATV_HELPER = os.path.join(HERE, "cockpit_pyatv.py")


def pyatv_python():
    py = os.path.join(VENV, "bin", "python")
    if not os.path.exists(py):
        raise Aborted("pyatv is not set up: scripts/cockpit.py --pyatv-setup")
    return py


class PyatvService:
    """Keeps cockpit_pyatv.py as a separate process (the venv's Python) with an open connection to the Apple TV: one
    line out and one back per key. Never without a time limit; if the helper does not answer, it is killed and
    started again next time."""

    def __init__(self, ip):
        self.ip = ip
        self.lock = threading.Lock()
        self.process = None
        self.name = None

    def _line(self, timeout):
        ready, _, _ = select.select([self.process.stdout], [], [], timeout)
        if not ready:
            self.stop()
            return None
        return self.process.stdout.readline().strip()

    def _start(self):
        self.process = subprocess.Popen([pyatv_python(), PYATV_HELPER, "service", self.ip], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
        z = self._line(20)
        if z is None:
            raise Aborted("pyatv: no connection to %s within 20 s" % self.ip)
        if not z.startswith("ready"):
            self.stop()
            raise Aborted("pyatv: %s" % (z[6:] if z.startswith("error ") else z or "helper ended"))
        self.name = z[6:]

    def key(self, key):
        with self.lock:
            if self.process is None or self.process.poll() is not None:
                self._start()
            try:
                self.process.stdin.write(key + "\n")
                self.process.stdin.flush()
            except OSError:
                self.stop()
                raise Aborted("pyatv: connection lost, please try again")
            z = self._line(10)
            if z is None:
                raise Aborted("pyatv: no answer within 10 s")
            if z != "ok":
                raise Aborted("pyatv: %s" % (z[6:] if z.startswith("error ") else z or "helper ended"))

    def stop(self):
        p, self.process = self.process, None
        if p is not None and p.poll() is None:
            p.kill()


def pyatv_setup():
    os.makedirs(os.path.dirname(VENV), exist_ok=True)
    if not os.path.exists(os.path.join(VENV, "bin", "python")):
        subprocess.run([sys.executable, "-m", "venv", VENV], check=True, timeout=120)
    r = subprocess.run([os.path.join(VENV, "bin", "python"), "-m", "pip", "install", "--quiet", "--upgrade", "pyatv"], timeout=600)
    if r.returncode != 0:
        raise Aborted("pip install pyatv failed (network? Python version?)")
    r = subprocess.run([pyatv_python(), PYATV_HELPER, "version"], capture_output=True, text=True, timeout=60)
    print("pyatv set up in %s: %s (MIT licence, https://pyatv.dev)" % (VENV, (r.stdout or r.stderr).strip()[-200:]))


def pyatv_pair(ip):
    """Companion pairing (keys) in the helper's dialog: it asks for the PIN from the TV and stores the key in the
    state file itself (0600); it never appears on stdout."""
    try:
        r = subprocess.run([pyatv_python(), PYATV_HELPER, "pair", ip], timeout=180)
    except subprocess.TimeoutExpired:
        raise Aborted("Pairing: no answer within 180 s")
    if r.returncode != 0:
        raise Aborted("Pairing failed.")
    print("Now: scripts/cockpit.py … --pyatv %s" % ip)


class Cockpit(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "CineviaCockpit"
    sys_version = ""

    def log_message(self, *a):
        pass

    # --- Responses
    def respond(self, status, content_type, data, headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", CSP)
        for n, w in (headers or {}).items():
            self.send_header(n, w)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def error(self, status, code, detail):
        self.respond(status, "application/problem+json", json.dumps({"status": status, "code": code, "detail": detail}).encode())

    # --- Protection: host, origin, session
    def allowed(self):
        c = self.server.cockpit
        if (self.headers.get("Host") or "").lower() not in c["hosts"]:
            self.error(403, "host_rejected", "Only 127.0.0.1 or localhost.")
            return False
        origin = self.headers.get("Origin")
        if origin is not None and origin.lower() not in c["origins"]:
            self.error(403, "origin_rejected", "Foreign origin.")
            return False
        u = urllib.parse.urlsplit(self.path)
        if self.command == "GET" and u.path in ("/", "/cockpit", "/cockpit/"):
            s = urllib.parse.parse_qs(u.query).get("s", [""])[0]
            if s:
                if not hmac.compare_digest(s, c["session"]):
                    self.error(403, "session_wrong", "Session key does not match; use the address from the output of cockpit.py.")
                    return False
                # Take the key out of the address: set the cookie and redirect without it
                self.respond(303, "text/plain", b"", {"Location": "/cockpit/",
                                                     "Set-Cookie": "cockpit=%s; Path=/; HttpOnly; SameSite=Strict" % c["session"]})
                return False
        cookies = dict(x.strip().split("=", 1) for x in (self.headers.get("Cookie") or "").split(";") if "=" in x)
        if not hmac.compare_digest(cookies.get("cockpit", ""), c["session"]):
            self.error(401, "session_missing", "Open the address with ?s=… from the output of cockpit.py.")
            return False
        return True

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if n > 1 << 20:
            return None
        return self.rfile.read(n) if n else None

    # --- Routes
    def handle_request(self):
        try:
            if not self.allowed():
                return
            u = urllib.parse.urlsplit(self.path)
            if u.path.startswith("/api/v2/"):
                return self.forward(u)
            if u.path == "/favicon.ico":
                return self.respond(204, "image/x-icon", b"")
            if u.path in ("/", "/cockpit"):
                return self.respond(303, "text/plain", b"", {"Location": "/cockpit/"})
            if u.path.startswith("/cockpit/local/"):
                return self.local(u.path[len("/cockpit/local/"):])
            if self.command == "GET" and u.path.startswith("/cockpit/") and u.path[len("/cockpit/"):] in FILES:
                name, content_type = FILES[u.path[len("/cockpit/"):]]
                return self.respond(200, content_type, open(os.path.join(PAGE, name), "rb").read())
            self.error(404, "not_found", "Does not exist here.")
        except (BrokenPipeError, ConnectionResetError):
            pass

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_request

    def forward(self, u):
        c = self.server.cockpit
        data = self.body() if self.command != "GET" else None
        if BLOCKED.match(u.path):
            return self.error(403, "cockpit_blocked", "The cockpit does not forward tokens, pairing and access grants.")
        headers = {}
        if data is not None:
            headers["Content-Type"] = self.headers.get("Content-Type") or "application/json"
        if self.headers.get("Accept"):
            headers["Accept"] = self.headers["Accept"]
        start = time.monotonic()
        try:
            s, k, d = c["link"].request(self.command, u.path + ("?" + u.query if u.query else ""), data, headers, timeout=25)
        except Aborted as f:
            return self.error(502, "fingerprint_mismatch", str(f))
        except (http.client.HTTPException, OSError) as f:
            return self.error(502, "app_unreachable", "%s: %s. Is the app in the foreground (screen saver, sleep)?"
                              % (type(f).__name__, f))
        passed = {n: k[n] for n in FORWARDED_HEADERS if k.get(n)}
        passed["X-Cockpit-Ms"] = "%.0f" % ((time.monotonic() - start) * 1000)
        passed["X-Cockpit-Bytes"] = str(len(d))
        self.respond(s, passed.pop("Content-Type", "application/octet-stream"), d, passed)

    def local(self, what):
        c = self.server.cockpit
        if what == "info" and self.command == "GET":
            return self.respond(200, "application/json", json.dumps({
                "mode": "mac", "address": c["address"], "system_image": bool(c["device"]), "pyatv": bool(c["pyatv"]),
                "pyatv_keys": PYATV_KEYS if c["pyatv"] else []}).encode())
        if what == "system-image" and self.command == "POST":
            self.body()
            if not c["device"]:
                return self.error(409, "no_device", "cockpit.py was started without --device.")
            with tempfile.TemporaryDirectory() as folder:
                target = os.path.join(folder, "system.png")
                start = time.monotonic()
                try:
                    r = subprocess.run(["xcrun", "devicectl", "device", "capture", "screenshot", "--device", c["device"],
                                        "--destination", target, "--timeout", "20", "--quiet"], capture_output=True, text=True, timeout=30)
                except subprocess.TimeoutExpired:
                    return self.error(504, "system_image_timeout", "devicectl: no answer within 30 s.")
                ms = (time.monotonic() - start) * 1000
                if r.returncode != 0 or not os.path.exists(target):
                    return self.error(502, "system_image_failed", (r.stderr or r.stdout).strip()[-400:] or "devicectl without image")
                return self.respond(200, "image/png", open(target, "rb").read(), {"X-Cockpit-Ms": "%.0f" % ms})
        if what == "pyatv" and self.command == "POST":
            try:
                key = (json.loads(self.body() or b"{}") or {}).get("key")
            except ValueError:
                key = None
            if not c["pyatv"]:
                return self.error(409, "no_pyatv", "cockpit.py was started without --pyatv.")
            if key not in PYATV_KEYS:
                return self.error(400, "unknown_key", "Keys: " + ", ".join(PYATV_KEYS))
            start = time.monotonic()
            try:
                c["pyatv_service"].key(key)
            except Aborted as f:
                return self.error(502, "pyatv_failed", str(f))
            return self.respond(200, "application/json", json.dumps({"key": key, "ms": round((time.monotonic() - start) * 1000)}).encode())
        self.error(404, "not_found", "Does not exist here.")


# --- Measurement series (section 2 of the analysis)

def fetch_image(link, query):
    start = time.monotonic()
    s, k, d = link.request("GET", "/api/v2/view/image?" + urllib.parse.urlencode(query), timeout=25)
    return s, (time.monotonic() - start) * 1000, len(d), k


def measure(link, a):
    def series(name, query, n=7):
        ms, kib, status, content_type = [], [], set(), "-"
        for _ in range(n):
            s, t, b, k = fetch_image(link, query)
            status.add(s)
            if s == 200:
                ms.append(t)
                kib.append(b / 1024)
                content_type = k.get("Content-Type", "-")
            time.sleep(0.15)
        if ms:
            print("| %-46s | %4.0f ms | %5.0f KiB | %s |" % (name, statistics.median(ms), statistics.median(kib), content_type))
        else:
            print("| %-46s | Status %s |" % (name, sorted(status)))
        return statistics.median(ms) if ms else None

    def continuous(name, query, seconds=5.0, rate=None):
        """rate None: next image as soon as the previous one is there; otherwise this many images per second."""
        n = bytes_ = throttled = 0
        start = time.monotonic()
        while time.monotonic() - start < seconds:
            t0 = time.monotonic()
            s, _, b, _ = fetch_image(link, query)
            if s == 200:
                n += 1
                bytes_ += b
            elif s == 429:
                throttled += 1
                time.sleep(0.3)
            if rate:
                time.sleep(max(0, 1.0 / rate - (time.monotonic() - t0)))
        t = time.monotonic() - start
        return n, n / t, bytes_ * 8 / t / 1e6, throttled

    def read_ms(path, n=5):
        ms = []
        for _ in range(n):
            t0 = time.monotonic()
            link.json("GET", path)
            ms.append((time.monotonic() - t0) * 1000)
            time.sleep(1.1 if path == "/state" else 0.1)
        return statistics.median(ms)

    s, g = link.json("GET", "/device")
    gd = (g or {}).get("device") or {}
    print("Device: %s (%s), app %s, role %s" % (gd.get("name"), gd.get("platform"), ((g or {}).get("control") or {}).get("version"), (g or {}).get("role")))
    jpeg = fetch_image(link, {"max_width": 320, "format": "jpeg"})
    can_jpeg = jpeg[0] == 200 and "jpeg" in (jpeg[3].get("Content-Type") or "")
    print("JPEG: %s\n" % ("yes" if can_jpeg else "no (app before build 12: status %s, %s)" % (jpeg[0], jpeg[3].get("Content-Type"))))
    formats = [("PNG", {})] + ([("JPEG 0.6", {"format": "jpeg", "quality": "0.6"})] if can_jpeg else [])

    def situation(title):
        print("| %s | Duration (median) | Size | Type |\n|---|---|---|---|" % title)
        for fname, f in formats:
            series("%s, points (full width)" % fname, dict(f))
            series("%s, max_width=960" % fname, dict(f, max_width=960))
            series("%s, max_width=480" % fname, dict(f, max_width=480))
            series("%s, pixel=true" % fname, dict(f, pixel="true"), n=3)
        print()

    link.json("POST", "/view", {"screen": "library"})
    time.sleep(1.5)
    situation("Library")
    print("get_view %.0f ms, get_state %.0f ms\n" % (read_ms("/view"), read_ms("/state")))
    print("| Continuous polling library (5 s) | Images/s | Data rate | 429 |\n|---|---|---|---|")
    for fname, f in formats:
        for width in (960, 480):
            n, rate, mbit, g429 = continuous("", dict(f, max_width=width))
            print("| %s, %d | %.1f | %.1f Mbit/s | %d |" % (fname, width, rate, mbit, g429))
    print()
    if not a.measure_title:
        print("Without --measure-title no playback (main thread stalls not measured).")
        return
    s, d = link.json("POST", "/playback", {"title_id": a.measure_title}, timeout=40)
    if s != 200:
        print("start_playback %s: status %s %s" % (a.measure_title, s, str(d)[:200]))
        return
    link.json("PATCH", "/diagnostics/overlay", {"on": True})
    time.sleep(2)
    # control_playback keeps the protocol's command field names
    link.json("POST", "/commands", {"command": "pause"})
    time.sleep(0.5)
    situation("Playback (paused)")

    def run(name, query, rate, seconds):
        """Playback from the start, HUD on; counts main thread stalls (diagnose: stutter) during that time."""
        link.json("POST", "/commands", {"command": "jump", "position": 0})
        link.json("POST", "/commands", {"command": "next"})
        time.sleep(2.0)   # the seek itself causes stalls; count only afterwards
        _, dg0 = link.json("GET", "/diagnostics")
        t0 = ((dg0 or {}).get("stutter") or {}).get("now") or 0
        v0 = ((dg0 or {}).get("hud") or {}).get("renderer_discarded") or 0
        if query is None:
            time.sleep(seconds)
            n = 0
        else:
            n, _, _, _ = continuous("", query, seconds, rate)
        _, dg1 = link.json("GET", "/diagnostics")
        r = (dg1 or {}).get("stutter") or {}
        h = [e for e in r.get("items") or [] if e.get("kind") == "main_thread" and (e.get("t") or 0) >= t0]
        v1 = ((dg1 or {}).get("hud") or {}).get("renderer_discarded") or 0
        print("| %-22s | %3d | %3d | %4.0f ms | %d |" % (name, n, len(h), max([e.get("ms") or 0 for e in h] or [0]), v1 - v0))

    _, z = link.json("GET", "/state")
    seconds = max(3.0, min(7.0, ((z or {}).get("duration") or 9) - 4.0))
    print("| Polling (%.0f s playback, HUD on) | Images | Main thread stalls | longest | Renderer discarded |\n|---|---|---|---|---|" % seconds)
    run("none", None, None, seconds)
    for fname, f in formats:
        run("%s 1 image/s, 960" % fname, dict(f, max_width=960), 1, seconds)
        run("%s 2 images/s, 960" % fname, dict(f, max_width=960), 2, seconds)
        run("%s 2 images/s, 480" % fname, dict(f, max_width=480), 2, seconds)
        run("%s continuous, 960" % fname, dict(f, max_width=960), None, seconds)
        run("%s continuous, 480" % fname, dict(f, max_width=480), None, seconds)
    link.json("PATCH", "/diagnostics/overlay", {"on": False})
    link.json("POST", "/view", {"screen": "back"})


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter,
                                epilog="\n".join(__doc__.splitlines()[1:]))
    p.add_argument("--address", help="The app's control API: https://<ip>:47812 (LAN) or http://127.0.0.1:<port>")
    p.add_argument("--fingerprint", help="SHA-256 of the app certificate (Settings > API & MCP, Bonjour)")
    p.add_argument("--token", help="Control token (otherwise remembered or pairing by PIN)")
    p.add_argument("--state-file", default=os.path.expanduser("~/.cinevia-device-test.json"), help="remembered tokens (0600)")
    p.add_argument("--pin-command", help="Command that prints the PIN (simulator); otherwise typed in")
    p.add_argument("--device-name", default="Cockpit (%s)" % socket.gethostname().split(".")[0])
    p.add_argument("--port", type=int, default=47700, help="Port of the cockpit on 127.0.0.1 (default 47700; 0 = free port)")
    p.add_argument("--open", action="store_true", help="Open the page in the browser right away")
    p.add_argument("--device", help="Name or UDID for devicectl: button \"System image\"")
    p.add_argument("--pyatv", metavar="IP", help="Real remote keys via pyatv (first --pyatv-setup and --pyatv-pair)")
    p.add_argument("--pyatv-setup", action="store_true", help="Create the venv build/cockpit-venv and install pyatv")
    p.add_argument("--pyatv-pair", metavar="IP", help="Pair pyatv with the Apple TV once (PIN on the TV)")
    p.add_argument("--measure", action="store_true", help="Measurement series instead of the page (duration/size per image, polling, stalls)")
    p.add_argument("--measure-title", help="--measure: play this title (title_id), e.g. tit-2005 on the demo server")
    a = p.parse_args()
    try:
        if a.pyatv_setup:
            return pyatv_setup()
        if a.pyatv_pair:
            return pyatv_pair(a.pyatv_pair)
        if not a.address:
            p.error("--address is missing")
        st = Control(a.address, a.fingerprint)
        source = obtain_token(st, a)
        link = Link(st)
        if a.measure:
            return measure(link, a)
        pyatv_service = None
        if a.pyatv:
            pyatv_python()
            if not (os.path.exists(PYATV_STATE) and json.load(open(PYATV_STATE)).get(a.pyatv)):
                raise Aborted("pyatv is not paired with %s: scripts/cockpit.py --pyatv-pair %s" % (a.pyatv, a.pyatv))
            pyatv_service = PyatvService(a.pyatv)
    except Aborted as f:
        print(f)
        sys.exit(2)
    s, g = link.json("GET", "/device")
    if s != 200:
        print("get_device_info: status %s %s" % (s, g))
        sys.exit(2)
    gd = g.get("device") or {}
    server = ThreadingHTTPServer(("127.0.0.1", a.port), Cockpit)
    server.daemon_threads = True
    port = server.server_address[1]
    server.cockpit = {"link": link, "address": st.address, "session": secrets.token_urlsafe(24), "device": a.device,
                      "pyatv": a.pyatv, "pyatv_service": pyatv_service,
                      "hosts": {"127.0.0.1:%d" % port, "localhost:%d" % port},
                      "origins": {"http://127.0.0.1:%d" % port, "http://localhost:%d" % port}}
    url = "http://127.0.0.1:%d/cockpit/?s=%s" % (port, server.cockpit["session"])
    print("Device: %s (%s), role %s, token: %s" % (gd.get("name"), gd.get("platform"), g.get("role"), source))
    print("Cockpit: %s" % url)
    print("(this Mac only, valid until the script ends; Ctrl-C quits)", flush=True)
    if a.open:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print()
    finally:
        if pyatv_service is not None:
            pyatv_service.stop()


if __name__ == "__main__":
    main()
