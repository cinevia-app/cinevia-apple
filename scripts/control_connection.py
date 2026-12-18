#!/usr/bin/env python3
"""Connection to the app's control API (/api/v2), shared by device-test-control.py and cockpit.py.

- `Control`: REST with a bearer token; over https the app's self-signed certificate is pinned by its SHA-256
  fingerprint (hex, colons ignored). Without a fingerprint it names the one it saw and aborts.
- `obtain_token`: --token, a remembered token from the state file (0600, per address and fingerprint) or pairing
  by PIN. The token never appears on stdout.
- `connection()`: http.client connection for long sessions (cockpit); checks the fingerprint on EVERY connect,
  not only the first one.

Python standard library only.
"""
import hashlib, http.client, json, os, re, socket, ssl, subprocess, time, urllib.error, urllib.parse, urllib.request


class Aborted(Exception):
    pass


def fp_norm(s):
    return re.sub(r"[^0-9a-f]", "", (s or "").lower())


class Control:
    """The app's REST API (/api/v2) with a token; over https the certificate is pinned by fingerprint."""

    def __init__(self, address, fingerprint=None):
        self.address = address.rstrip("/")
        self.token = None
        self.ctx = None
        u = urllib.parse.urlparse(self.address)
        if u.scheme == "https":
            ctx = ssl.create_default_context()
            ctx.check_hostname = False
            ctx.verify_mode = ssl.CERT_NONE
            seen = self.certificate_fp(u.hostname, u.port or 443, ctx)
            if not fingerprint:
                raise Aborted("App certificate: %s\nCompare it with the app's settings (API & MCP) and start again with "
                              "--fingerprint %s." % (seen, seen))
            if fp_norm(fingerprint) != seen:
                raise Aborted("Fingerprint does not match: expected %s, seen %s" % (fp_norm(fingerprint), seen))
            self.ctx = ctx
        self.fingerprint = fp_norm(fingerprint) if fingerprint else None
        # 503 app_not_responding (main thread 5 s without answer) or app_stalled (deadline of the tool): "app stalled"
        # with time (docs/control.md "Errors", W20 in docs/engine-concurrency.md)
        self.stalls = []

    @staticmethod
    def certificate_fp(host, port, ctx):
        with socket.create_connection((host, port), timeout=10) as s:
            with ctx.wrap_socket(s, server_hostname=host) as t:
                return hashlib.sha256(t.getpeercert(binary_form=True)).hexdigest()

    def raw(self, method, path, body=None, query=None, token=True, timeout=40):
        url = self.address + "/api/v2" + path + ("?" + urllib.parse.urlencode(query) if query else "")
        data = json.dumps(body).encode() if body is not None else None
        r = urllib.request.Request(url, data=data, method=method)
        if token and self.token:
            r.add_header("Authorization", "Bearer " + self.token)
        if data is not None:
            r.add_header("Content-Type", "application/json")
        for attempt in range(4):
            try:
                with urllib.request.urlopen(r, context=self.ctx, timeout=timeout) as a:
                    return a.status, dict(a.headers), a.read()
            except urllib.error.HTTPError as f:
                if f.code == 429 and attempt < 3:
                    time.sleep(1.5)
                    continue
                content = f.read()
                if f.code == 503:
                    try:
                        p = json.loads(content)
                    except ValueError:
                        p = {}
                    code = p.get("code") if isinstance(p, dict) else None
                    if code in ("app_not_responding", "app_stalled"):
                        self.app_stalled(method, path, code, p.get("detail", ""))
                        if attempt < 3:
                            time.sleep(min(10, int(f.headers.get("Retry-After") or 5)))
                            continue
                return f.code, dict(f.headers), content
            except (urllib.error.URLError, socket.timeout, ConnectionError) as f:
                if attempt < 3:
                    time.sleep(2)
                    continue
                return 0, {}, str(f).encode()
            except http.client.IncompleteRead as f:
                # Finding iPad 6: response over TLS on Wi-Fi cut off (app before the graceful close of the connection).
                # Retry reading requests; not writing ones (they may already have taken effect)
                self.truncated = getattr(self, "truncated", 0) + 1
                print("  (response %s %s truncated: %s bytes read, %s missing%s)" % (
                    method, path, len(f.partial), f.expected, ", retrying" if method in ("GET", "HEAD") and attempt < 3 else ""),
                      flush=True)
                if method in ("GET", "HEAD") and attempt < 3:
                    time.sleep(1)
                    continue
                return 0, {}, ("IncompleteRead: %s bytes read, %s missing" % (len(f.partial), f.expected)).encode()

    def app_stalled(self, method, path, code, detail):
        at = time.strftime("%H:%M:%S")
        self.stalls.append({"time": at, "code": code, "method": method, "path": path, "detail": detail})
        print("  APP STALLED %s: %s %s -> 503 %s (%s)" % (at, method, path, code, detail), flush=True)

    def stalls_text(self):
        return "; ".join("%s %s %s %s" % (h["time"], h["code"], h["method"], h["path"]) for h in self.stalls[:8]) + \
            (" ..." if len(self.stalls) > 8 else "")

    def json(self, method, path, body=None, query=None, token=True):
        s, _, d = self.raw(method, path, body, query, token)
        try:
            return s, (json.loads(d) if d else None)
        except ValueError:
            return s, {"raw": d[:300].decode(errors="replace")}


def obtain_token(st, a, fresh=False):
    """--token, remembered token from --state-file or pairing by PIN (fresh: do not try the remembered one)."""
    if a.token and not fresh:
        st.token = a.token
        return "argument"
    key = "%s|%s" % (st.address, st.fingerprint or "-")
    state = {}
    if os.path.exists(a.state_file):
        state = json.load(open(a.state_file))
    if state.get(key) and not fresh:
        st.token = state[key]
        s, _ = st.json("GET", "/state")
        if s == 200:
            return "remembered"
        print("Remembered token is no longer valid (status %s), pairing again." % s)
        st.token = None
    s, d = st.json("POST", "/pairing", {"device_name": a.device_name, "device_kind": "computer", "platform": "macos"}, token=False)
    if s not in (200, 201) or not d or "id" not in d:
        raise Aborted("Requesting pairing: status %s %s" % (s, d))
    if st.fingerprint and d.get("fingerprint") and fp_norm(d["fingerprint"]) != st.fingerprint:
        raise Aborted("Pairing names a different fingerprint than the certificate")
    pin = None
    if a.pin_command:
        # The app writes the PIN every 250 ms; wait first, then two equal readings
        time.sleep(1)
        previous = None
        for _ in range(20):
            r = subprocess.run(a.pin_command, shell=True, capture_output=True, text=True)
            m = re.search(r"\b(\d{6})\b", r.stdout)
            if m and m.group(1) == previous:
                pin = previous
                break
            previous = m.group(1) if m else None
            time.sleep(0.5)
    if not pin:
        pin = input("PIN from the app's screen (6 digits): ").strip()
    s, e = st.json("POST", "/pairing/%s/confirm" % d["id"], {"code": pin}, token=False)
    if s not in (200, 201) or not e or not e.get("token"):
        raise Aborted("Confirming pairing: status %s %s" % (s, {k: v for k, v in (e or {}).items() if k != "token"}))
    st.token = e["token"]
    state[key] = st.token
    os.makedirs(os.path.dirname(os.path.abspath(a.state_file)), exist_ok=True)
    fd = os.open(a.state_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(state, f, indent=1)
    return "pairing (PIN)"


class _PinnedConnection(http.client.HTTPSConnection):
    """HTTPS that compares the certificate's SHA-256 with the expected one after the handshake."""

    def __init__(self, host, port, ctx, fingerprint, timeout):
        super().__init__(host, port, context=ctx, timeout=timeout)
        self._fingerprint = fingerprint

    def connect(self):
        super().connect()
        seen = hashlib.sha256(self.sock.getpeercert(binary_form=True)).hexdigest()
        if seen != self._fingerprint:
            self.close()
            raise Aborted("Fingerprint no longer matches: expected %s, seen %s" % (self._fingerprint, seen))


def connection(st, timeout=20):
    """New http.client connection to the app (keep-alive possible); over https pinned on every connect."""
    u = urllib.parse.urlparse(st.address)
    if u.scheme == "https":
        return _PinnedConnection(u.hostname, u.port or 443, st.ctx, st.fingerprint, timeout)
    return http.client.HTTPConnection(u.hostname, u.port or 80, timeout=timeout)
