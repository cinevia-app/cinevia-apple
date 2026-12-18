#!/usr/bin/env python3
"""Control completeness: every view and every action of the app once over REST and once over MCP.

    scripts/control-completeness.py                       # iOS simulator, both transports, demo server
    scripts/control-completeness.py --transports mcp      # MCP only
    scripts/control-completeness.py --device "iPhone 18 Pro Max" --report build/control-report.md
    scripts/control-completeness.py --no-start --app http://127.0.0.1:47881 --token t   # running app

This launches the app installed in the simulator, not the last build: first run
`xcrun simctl install <UDID> build/dd-ios/Build/Products/Debug-iphonesimulator/Cinevia.app`. If two simulators share
the same name, pass `--device <UDID>` (otherwise simctl picks one of them).

Flow per transport (REST, then MCP), each with a freshly started demo server (scripts/demo-server.sh) and a freshly
started app (`-without-server`, control on --port with token):
  first launch and pairing (connect_server, pair_server with the code from the demo server's log),
  library (search, load more, Continue Watching), series and episode, detail page with tech data and tracks,
  matching (pick a candidate, confirm, undo, change with a search term and as an episode, hint when in doubt,
  change from another device via the matching changed event, keep duplicate movies apart and merge them),
  playback (audio, subtitles, commands, speed, chapters, reveal, image, diagnostics, smoothing),
  settings (read, set and reset, services.* read only), access grants, log, remote pairing
  (request, status, wrong code, cancel), forgetting the server, renewing the token.

At the end a table per tool (from openapi.json and the app's tools/list): called over REST / over MCP with the
expected result. Tools without a call are listed as a gap. Exit 0 only without failures and without gaps.
The demo server keeps everything in memory; nothing changes on the Pi or a real server (it is not used).
"""
import argparse, base64, json, os, re, struct, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
BUNDLE = "software.juergenkoller.cinevia"
API = "/api/v2"
# Media server (demo server) protocol prefix
SERVER_API = "/api/v2"

# Calls that exist on one transport only (with the reason)
REST_ONLY = {
    "health": "without authentication, for reachability",
    "requestPairing": "pairing a new remote (before the token)",
    "getPairingStatus": "pairing a new remote (before the token)",
    "confirmPairing": "pairing a new remote (before the token)",
}


class Failure(Exception):
    pass


def png_size(data):
    """Width and height from the IHDR of a PNG"""
    return list(struct.unpack(">II", data[16:24])) if len(data) >= 24 and data[:4] == b"\x89PNG" else [0, 0]


class App:
    def __init__(self, url, token):
        self.url, self.token = url.rstrip("/"), token
        self.routes = {}      # operationId -> (method, path)
        self.session = None
        self.number = 0

    def http(self, method, path, body=None, headers=None, raw=False):
        data = json.dumps(body).encode() if body is not None else None
        h = {"Authorization": "Bearer " + self.token}
        if data is not None:
            h["Content-Type"] = "application/json"
        h.update(headers or {})
        r = urllib.request.Request(self.url + path, data=data, method=method, headers=h)
        try:
            with urllib.request.urlopen(r, timeout=30) as a:
                content, status, response_headers = a.read(), a.status, dict(a.headers)
        except urllib.error.HTTPError as e:
            content, status, response_headers = e.read(), e.code, dict(e.headers)
        if raw:
            return status, content, response_headers
        try:
            return status, json.loads(content) if content else None
        except ValueError:
            return status, content

    def load_routes(self):
        s, d = self.http("GET", API + "/openapi.json")
        if s != 200:
            raise Failure("openapi.json: %s" % s)
        for path, m in d["paths"].items():
            for method, op in m.items():
                if isinstance(op, dict) and op.get("operationId"):
                    self.routes[op["operationId"]] = (method.upper(), path)
        return self.routes

    def rest(self, tool, args):
        method, path = self.routes[tool]
        args = dict(args)
        for p in re.findall(r"{(\w+)}", path):
            path = path.replace("{%s}" % p, urllib.parse.quote(str(args.pop(p)), safe=""))
        if method in ("GET", "DELETE") and args:
            path += "?" + urllib.parse.urlencode({k: json.dumps(v) if isinstance(v, (list, dict)) else v for k, v in args.items()})
            args = None
        if tool in ("screenshot", "get_view_image"):
            s, content, headers = self.http(method, path, raw=True)
            k = {a.lower(): b for a, b in headers.items()}
            return s, {"bytes": len(content), "type": k.get("content-type"), "link": k.get("x-view-link"),
                       "screen": k.get("x-screen"), "png": png_size(content)}
        return self.http(method, path, args if method not in ("GET", "DELETE") else None)

    def mcp_raw(self, method, params=None, notification=False):
        headers = {"Accept": "application/json, text/event-stream", "MCP-Protocol-Version": "2025-11-25"}
        if self.session:
            headers["Mcp-Session-Id"] = self.session
        message = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            message["params"] = params
        if not notification:
            self.number += 1
            message["id"] = self.number
        s, content, k = self.http("POST", "/mcp", message, headers, raw=True)
        sid = {a.lower(): b for a, b in k.items()}.get("mcp-session-id")
        if sid:
            self.session = sid
        if notification or not content:
            return s, None
        text = content.decode("utf-8", "replace")
        if not text.lstrip().startswith("{"):   # SSE: last data line
            data = [z[5:].strip() for z in text.splitlines() if z.startswith("data:")]
            text = data[-1] if data else "{}"
        return s, json.loads(text)

    def mcp_start(self):
        self.session = None
        s, d = self.mcp_raw("initialize", {"protocolVersion": "2025-11-25", "capabilities": {},
                                          "clientInfo": {"name": "control-completeness", "version": "1"}})
        if s != 200 or "result" not in d:
            raise Failure("MCP initialize: %s %s" % (s, d))
        self.mcp_raw("notifications/initialized", notification=True)
        s, d = self.mcp_raw("tools/list")
        return [w["name"] for w in d["result"]["tools"]]

    def mcp(self, tool, args):
        s, d = self.mcp_raw("tools/call", {"name": tool, "arguments": args})
        if "error" in d:
            return 400, {"mcp_error": d["error"]}
        r = d["result"]
        if tool in ("screenshot", "get_view_image"):
            # PNG as image content (MCP core, mcp.md 6.3); the same image as png_base64 in structuredContent
            image = [c for c in r.get("content", []) if c.get("type") == "image"]
            sc = r.get("structuredContent") or {}
            if not image or image[0].get("data") != sc.get("png_base64"):
                return 500, {"missing": "image content equal to png_base64", "image": len(image), "structured": bool(sc.get("png_base64"))}
            b64 = image[0]["data"]
            raw = base64.b64decode(b64) if b64 else b""
            return (200 if b64 else 500), {"bytes": len(raw), "type": image[0].get("mimeType") if image else sc.get("mime"),
                                           "image_content": bool(image), "link": sc.get("link"), "screen": sc.get("screen"),
                                           "png": png_size(raw)}
        value = r.get("structuredContent")
        if value is None:
            texts = [c.get("text", "") for c in r.get("content", []) if c.get("type") == "text"]
            try:
                value = json.loads(texts[0]) if texts else None
            except ValueError:
                value = {"text": " ".join(texts)}
        if r.get("isError"):
            # Domain error: status from the data, otherwise 400
            st = (value or {}).get("status") if isinstance(value, dict) else None
            return st or 400, value
        return 200, value


class Run:
    def __init__(self, app, transport, demo_log):
        self.app, self.transport, self.demo_log = app, transport, demo_log
        self.results = []    # (transport, step, tool, ok, detail)

    def call(self, tool, args=None, expected=(200, 201, 202, 204), step=""):
        args = args or {}
        for attempt in range(3):
            if self.transport == "rest" or tool in REST_ONLY:
                s, d = self.app.rest(tool, args)
                transport = "rest"
            else:
                s, d = self.app.mcp(tool, args)
                transport = "mcp"
            # Throttling (get_state at most 1/s): REST 429, MCP -32015 with retry_after_ms
            text = json.dumps(d) if d is not None else ""
            if s == 429 or "-32015" in text or "too_many_calls" in text:
                time.sleep(1.2)
                continue
            break
        if transport == "mcp" and s != 200 and any(e >= 300 for e in expected):
            # MCP reports domain errors without an HTTP status: then "is an error" is enough
            s = next(e for e in expected if e >= 300)
        ok = s in expected
        self.results.append([transport, step or tool, tool, ok, "" if ok else "Status %s: %s" % (s, str(d)[:300])])
        return d if ok else None

    def check(self, step, condition, detail=""):
        self.results.append([self.transport, step, "-", bool(condition), "" if condition else detail])
        return bool(condition)

    def view(self, **args):
        """navigate; returns the view afterwards (both transports return it)"""
        a = self.call("navigate", args, step="navigate " + json.dumps(args, ensure_ascii=False))
        time.sleep(1.2)
        return self.call("get_view") or a or {}

    @staticmethod
    def ids(a):
        return [e["id"] for e in (a or {}).get("elements", [])]

    @staticmethod
    def element(a, eid):
        return next((e for e in (a or {}).get("elements", []) if e["id"] == eid), None)

    @staticmethod
    def present(d):
        """Snapshot of a server-backed answer loaded (`snapshot` present)"""
        return isinstance(d, dict) and d.get("snapshot") == "present"

    @staticmethod
    def audio_pcm(d):
        """Own Dolby Digital path in diagnose (AppFacade.audioPCMState): the block that names launch_argument"""
        if not isinstance(d, dict):
            return None
        return next((v for v in d.values() if isinstance(v, dict) and "launch_argument" in v and "source" in v), None)

    @staticmethod
    def left_edge(b):
        """Left edge of the frame edges check: the edges key besides right, top and bottom (FrameEdges.swift)"""
        edges = (b or {}).get("edges") or {}
        return next((v for k, v in edges.items() if k not in ("right", "top", "bottom")), 0)

    def pairing_code(self, after):
        """Pairing code from the demo server's log (lines after line `after`)"""
        for _ in range(20):
            try:
                lines = open(self.demo_log, encoding="utf-8", errors="replace").read().splitlines()[after:]
            except OSError:
                lines = []
            for z in reversed(lines):
                # Log line of the sample server (REST.swift): "<prefix> pair-<id>: device ... Code <code>, valid until ...";
                # matched on the pairing id and the code only, the line prefix is the real server's
                m = re.search(r"\bpair-\w+: .*\bCode (\d+)", z)
                if m:
                    return m.group(1)
            time.sleep(0.5)
        return None

    def demo(self, method, path, body=None):
        """Directly at the demo server (token demo), like another device: for the offset on the server"""
        q = urllib.request.Request(self.demo_address + SERVER_API + path, method=method,
                                   data=json.dumps(body).encode() if body is not None else None,
                                   headers={"Authorization": "Bearer demo", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(q, timeout=10) as a:
                return a.status, json.loads(a.read() or b"null")
        except urllib.error.HTTPError as e:
            return e.code, None

    @staticmethod
    def candidate_image(details):
        """Image field of a candidate row: "frame <cache status> <path>", without image only "frame" and one word;
        returns the part after the status ("" without image)"""
        field = next((f for f in details.split(" · ") if f.startswith("frame ")), "")
        parts = field.split(" ", 2)
        return parts[2] if len(parts) == 3 else ""

    @staticmethod
    def image_loaded(status):
        """Cache status of a loaded image names its size in pixels ("... (640×960 px)", Poster.swift)"""
        return bool(re.search(r"\(\d+×\d+ px\)", status or ""))

    def matching_flow(self):
        """The path for a wrong match (job Engine 32, point 2): origin, undo, change with an error, search term,
        episode instead of movie, hint at the top when in doubt, change from another device (matching changed event)."""
        r = self.call
        a = self.call("get_view", step="Matching tit-2006: origin and undo")
        self.check("Matching: origin named", self.element(a, "matching_origin"), str(self.ids(a))[:300])
        self.check("Matching: undo after confirming", "matching_undo" in self.ids(a), str(self.ids(a))[:300])
        a = self.view(activate="matching_undo")
        z = self.element(a, "match")
        # The status text is localized: not confirmed any more = the confirm button is back (AppFacade.swift)
        self.check("Undo: suggestion again", z and "matching_confirm" in self.ids(a), "%s / %s" % (z, a.get("hint")))
        self.check("Undo: button gone", "matching_undo" not in self.ids(a), str(self.ids(a))[:300])
        # Form through the view: open, fields visible, cancel
        a = self.view(activate="matching_change")
        self.check("Change: form with fields", {"matching_field_title", "matching_field_year", "matching_send"} <= set(self.ids(a)),
                   str(self.ids(a))[:300])
        a = self.view(activate="matching_cancel")
        self.check("Change: cancelled", "matching_field_title" not in self.ids(a), str(self.ids(a))[:300])
        # change_matching: wrong year (400), then search term with year, then undo
        r("change_matching", {"title_id": "tit-2008", "title": "Kupfergarten", "year": "20x"}, expected=(400,),
          step="change_matching: invalid year (400)")
        z = r("change_matching", {"title_id": "tit-2008", "title": "Kupfergarten Langfassung", "year": "2022"},
              step="change_matching: search term and year")
        # status and the identity object keep the server's field names and values
        self.check("Change: suggestion with the new title", z and z.get("status") == "suggestion"
                   and (z.get("identity") or {}).get("title") == "Kupfergarten Langfassung"
                   and z.get("undo_available") is True, str(z)[:300])
        time.sleep(1.5)
        a = self.call("get_view", step="after change_matching: get_view")
        self.check("Change: hint about the reconciliation", "matching_reconcile" in self.ids(a), str(self.ids(a))[:300])
        a = self.view(activate="matching_undo")
        self.check("Change undone: old title", (a.get("title") or "").startswith("Kupfergarten") and "Langfassung" not in (a.get("title") or ""),
                   "%s / %s" % (a.get("title"), a.get("hint")))
        # Episode instead of movie
        # Season 3: an episode in season 1 would be the next episode of S01E03 (the run later checks "last of the season")
        z = r("change_matching", {"title_id": "tit-2008", "title": "Leuchtfeuer", "year": "", "kind": "episode",
                                  "series": "Hafenamt Lindholm", "season": 3, "episode": 1}, step="change_matching: episode instead of movie")
        ident = (z or {}).get("identity") or {}
        series = ident.get("series") or {}
        self.check("Episode: series, season 3, episode 1", series.get("title") == "Hafenamt Lindholm"
                   and series.get("season") == 3 and series.get("episode") == 1, str(z)[:300])
        # Own change: collecting pause 0.8 s, then title and library anew; look for up to 8 s instead of a fixed wait
        for _ in range(16):
            time.sleep(0.5)
            a = self.view(screen="library")
            if "title:tit-2008" not in self.ids(a):
                break
        self.check("Episode: no longer a movie in the library", "title:tit-2008" not in self.ids(a), str(self.ids(a))[:300])
        # Doubt at the top of the page: another device sets tit-2003 to open (matching changed event)
        st, _ = self.demo("PUT", "/titles/tit-2003/identity", {"status": "open"})
        self.check("Other device: tit-2003 set to open (demo server)", st == 200, "Status %s" % st)
        a = self.view(title_id="tit-2003")
        h = self.element(a, "matching_hint")
        self.check("Hint at the top: check matching (open)", h and h.get("enabled"), str(self.ids(a))[:300])
        a = self.view(activate="matching_hint")
        self.check("Hint leads to change (without candidates)", a.get("selection") == "matching_change", "selection %s" % a.get("selection"))
        # Candidates with image, year, original title, source and reasons (Engine 34, server 1172964): tit-2006 open
        st, _ = self.demo("PUT", "/titles/tit-2006/identity", {"status": "open", "tmdb_id": None, "locked": False})
        self.check("Other device: tit-2006 set to open (demo server)", st == 200, "Status %s" % st)
        a = self.view(title_id="tit-2006")
        for _ in range(20):
            h = self.element(a, "matching_hint")
            if h and "Kupfergarten (2022)" in (h.get("text") or ""):
                break
            time.sleep(0.5)
            a = self.call("get_view") or {}
        h = self.element(a, "matching_hint") or {}
        self.check("Hint at the top: best candidate with year and reason", "Kupfergarten (2022)" in (h.get("text") or ""), str(h)[:300])
        k0 = (self.element(a, "candidate:0") or {}).get("details") or ""
        # Details of the candidate row (AppFacade.swift): fields joined with " · "; checked are the values and the server's
        # reason codes, not the app's field labels
        for part in ("2022", "The Copper Garden", "source tmdb", "candidate_title_equal"):
            self.check("get_view candidate:0 names %s" % part, part in k0, k0[:300])
        self.check("get_view candidate:0 with reason text and read-out text", len(k0.split(" · ")) >= 7, k0[:300])
        k1 = (self.element(a, "candidate:1") or {}).get("details") or ""
        self.check("get_view candidate:1 without image, counter reason", self.candidate_image(k1) == ""
                   and "candidate_year_different" in k1, k1[:300])
        a = self.view(activate="matching_hint")
        self.check("Hint leads to the first candidate", a.get("selection") == "candidate:0", "selection %s" % a.get("selection"))
        for _ in range(20):
            k0 = (self.element(a, "candidate:0") or {}).get("details") or ""
            if self.image_loaded(self.candidate_image(k0)):
                break
            time.sleep(0.5)
            a = self.call("get_view") or {}
        self.check("Candidate image loaded through the server", self.image_loaded(self.candidate_image(k0)), k0[:300])
        st, _ = self.demo("PUT", "/titles/tit-2006/identity", {"status": "suggestion", "tmdb_id": None, "locked": False})
        self.check("tit-2006 suggestion again (demo server)", st == 200, "Status %s" % st)
        # Another device renames a title: library and search without a restart
        st, _ = self.demo("PUT", "/titles/tit-2001/identity", {"title": "Die Uhrmacherin von Kessendorf Neu"})
        self.check("Other device: tit-2001 renamed (demo server)", st == 200, "Status %s" % st)
        time.sleep(2.5)
        s = r("search", {"text": "Kessendorf Neu"}, step="search after matching changed")
        self.check("Matching changed: search finds the new name", s is not None and "tit-2001" in json.dumps(s), str(s)[:300])
        d = r("diagnose", step="diagnose: match")
        zn = (d or {}).get("match") or {}
        self.check("Matching changed event arrived (diagnose match.events)", zn.get("events", 0) >= 1, str(zn))
        self.view(screen="library")

    def flow(self, demo_address):
        self.demo_address = demo_address
        r = self.call
        # --- First launch and pairing with the server
        r("health")
        g = r("get_device_info")
        self.check("get_device_info names the platform", g and (g.get("device") or g).get("platform"), str(g)[:200])
        # Scheme of the deep links from the app (build setting CINEVIA_URL_SCHEME), not hard-coded in the script
        e = self.call("get_settings", step="get_settings: app.url_scheme")
        settings = (e or {}).get("settings", e if isinstance(e, list) else [])
        self.scheme = next((x.get("value") for x in settings if x.get("name") == "app.url_scheme"), None) or "?"
        r("get_top_shelf", expected=(422,), step="get_top_shelf (tvOS only, here 422; tvOS: scripts/topshelf-check.py)")
        self.check("app.url_scheme set", self.scheme != "?" and "$(" not in self.scheme, str(self.scheme))
        a = self.call("get_view", step="First launch: get_view")
        self.check("First launch shows server or selection", a and a.get("screen") in ("server", "selection"), str(a)[:200])
        r("list_servers")
        r("connect_server", {"address": demo_address})
        log_lines = len(open(self.demo_log, errors="replace").read().splitlines()) if os.path.exists(self.demo_log) else 0
        k = r("pair_server", {}, step="pair_server (request)")
        code = self.pairing_code(log_lines)
        self.check("Pairing code in the demo server's log", code, "no code in %s" % self.demo_log)
        if code:
            k = r("pair_server", {"code": code}, step="pair_server (code)")
        sl = r("list_servers", step="list_servers after pairing")
        self.check("paired", '"paired": true' in json.dumps(sl or {}), str(sl)[:300])
        time.sleep(2)

        # --- Library
        a = self.view(screen="library")
        time.sleep(2)
        a = self.call("get_view", step="Library: get_view")
        ids = self.ids(a)
        self.check("Library: Continue Watching", any(i.startswith("continue_watching:") for i in ids), str(ids)[:300])
        self.check("Library: series", "series:ser-n-hafenamt-lindholm" in ids, str(ids)[:300])
        self.check("Library: movies", "title:tit-2001" in ids, str(ids)[:300])
        a = self.view(search="Kupfer")
        self.check("Search Kupfer: two titles", {"title:tit-2006", "title:tit-2008"} <= set(self.ids(a)), str(self.ids(a))[:300])
        self.view(select="title:tit-2006")
        a = self.view(search="")
        self.check("Search cleared: all titles back", "title:tit-2001" in self.ids(a) and any(i.startswith("series:") for i in self.ids(a)),
                   str(self.ids(a))[:300])
        self.view(load_more=True)
        s = r("search", {"text": "Hafenamt", "limit": 5})
        self.check("search Hafenamt: results", s and "Hafenamt" in json.dumps(s, ensure_ascii=False), str(s)[:200])

        # --- Filter bar, search over metadata, detail page with metadata (engine session 6)
        a = r("set_library_filter", {"genre": "Q959790"}, step="set_library_filter genre crime")
        ids = self.ids(a)
        self.check("Filter crime: ferry and Hafenamt, not the clockmaker",
                   a and "title:tit-2005" in ids and "series:ser-n-hafenamt-lindholm" in ids and "title:tit-2001" not in ids, str(ids)[:300])
        # Filter with the Q-ID; the bar shows families, Q959790 belongs to "krimi" (family id of the protocol, genre-families.md;
        # the name comes from the server's GET /genres)
        # The family's name as the server names it in the app's language (element text without the check mark)
        name = ((self.element(a, "genre:krimi") or {}).get("text") or "").replace("✓", "").strip()
        self.check("Family crime shown in the bar", bool(name), str(self.ids(a))[:300])
        a = r("set_library_filter", {"genre": name or "krimi"}, step="set_library_filter genre family by name")
        g = self.element(a, "genre:krimi") or {}
        self.check("Family crime with count and check mark", "6 " in (g.get("details") or "") and "✓" in (g.get("text") or ""), str(g))
        self.check("Family crime: same titles as Q959790", ids == self.ids(a), str(self.ids(a))[:200])
        k = self.element(a, "genre:other") or {}
        self.check("Other collapsed, without single genres", k.get("kind") == "disclosure" and "collapsed" in (k.get("details") or "")
                   and "genre:Q5398426" not in self.ids(a), str(k))
        a = self.view(activate="genre:other")
        self.check("Other expanded: television series (Q5398426)", "genre:Q5398426" in self.ids(a), str(self.ids(a))[:300])
        a = self.view(activate="genre:Q5398426")
        self.check("Single genre from Other picked", "✓" in ((self.element(a, "genre:Q5398426") or {}).get("text") or ""), "")
        self.view(activate="genre:other")
        a = self.view(activate="genre:all")
        self.check("activate genre:all clears the filter", "title:tit-2001" in self.ids(a), str(self.ids(a))[:200])
        a = r("set_library_filter", {"sort": "-year", "year_from": 2020, "year_to": 2029}, step="set_library_filter -year 2020s")
        t = [i for i in self.ids(a) if i.startswith(("title:", "series:"))]
        self.check("2020s, newest first: Halbmond-7 (2024) first, nothing before 2020", t[:1] == ["title:tit-2004"] and "title:tit-2005" not in t, str(t))
        r("set_library_filter", {"sort": "wrong"}, expected=(400,), step="set_library_filter wrong sort order (400)")
        a = r("set_library_filter", {"sort": "", "year_from": 0, "year_to": 0, "genre": "", "search": "Sundermann"},
              step="set_library_filter reset, search cast")
        self.check("Search over the cast (Sundermann): ferry", "title:tit-2005" in self.ids(a), str(self.ids(a))[:200])
        self.view(search="")
        a = self.view(title_id="tit-2002")
        # Metadata rows meta:<field> (field ids of Metadata.swift); values from the demo catalog
        for field, want in (("fsk", "FSK 12"), ("original_title", "Norrsken"), ("cast", "Maja"), ("director", "Ebberfeld"),
                            ("genres", ""), ("appeared", "2019"), ("runtime", ""), ("description", "Ebberfeld")):
            e = self.element(a, "meta:%s" % field) or {}
            self.check("Detail: meta:%s" % field, e and want in (e.get("details") or ""), str(e))
        # Watchlist at the sample server (since server c6e8e76)
        # Server without a watchlist: WatchlistTests (tvOS) against scripts/watchlist-mock.py
        time.sleep(1)
        a = self.call("get_view", step="Detail: heart and background image")
        h = self.element(a, "background") or {}
        # demo-server.sh creates the backgrounds of tit-2001 and tit-2002 with the sample server's background script (Engine 30)
        for _ in range(10):
            if self.image_loaded(h.get("details")):
                break
            time.sleep(0.5)
            h = self.element(self.call("get_view", step="Detail: background image looked up again"), "background") or {}
        self.check("Detail: background image loaded", self.image_loaded(h.get("details")), str(h))
        # details of the element "remember": "watchlisted" while on the watchlist, another value while not (AppFacade.swift)
        self.check("Detail: heart (remember)", bool((self.element(a, "remember") or {}).get("details")), str(self.ids(a))[:200])
        r("set_watchlist", {"title_id": "tit-2002", "watchlisted": False}, step="set_watchlist tit-2002 off (start state)")
        off = (self.element(self.call("get_view", step="Detail off the watchlist"), "remember") or {}).get("details")
        self.check("Detail: heart off the watchlist", off and off != "watchlisted", str(off))
        m = r("set_watchlist", {"title_id": "tit-2002", "watchlisted": True}, step="set_watchlist tit-2002 on")
        m = r("get_watchlist")
        first = (m or {}).get("items") or [{}]
        self.check("get_watchlist: tit-2002 first, with name", m and m.get("available") is True
                   and first[0].get("title_id") == "tit-2002" and bool(first[0].get("title")), str(m)[:300])
        a = self.call("get_view", step="Detail after adding to the watchlist")
        self.check("Detail: heart on the watchlist", (self.element(a, "remember") or {}).get("details") == "watchlisted", str(self.element(a, "remember")))
        a = self.view(activate="remember")
        self.check("activate remember takes it off again", (self.element(a, "remember") or {}).get("details") == off,
                   str(self.element(a, "remember")))
        r("set_watchlist", {"title_id": "tit-9999", "watchlisted": True}, expected=(404,), step="set_watchlist unknown title (404)")
        r("set_watchlist", {"title_id": "tit-2003", "watchlisted": True}, step="set_watchlist tit-2003 on")
        a = self.view(screen="library")
        self.check("Library: watchlist row with the cartographer", "watchlist:tit-2003" in self.ids(a), str(self.ids(a))[:300])
        r("set_watchlist", {"title_id": "tit-2003", "watchlisted": False}, step="set_watchlist tit-2003 off")

        self.view(screen="library")

        # --- Profiles at the sample server (family, children up to FSK 12)
        p = r("list_profiles")
        self.check("list_profiles: two profiles, family active", self.present(p) and len(p.get("profile") or []) == 2
                   and p.get("active") == "pro-1", str(p)[:300])
        a = self.view(screen="library")
        family = len([i for i in self.ids(a) if i.startswith(("title:", "series:"))])
        p = r("select_profile", {"profile_id": "pro-2"}, step="select_profile children")
        self.check("select_profile: children active", p and p.get("active") == "pro-2", str(p)[:200])
        time.sleep(3)
        a = self.view(screen="library")
        children = len([i for i in self.ids(a) if i.startswith(("title:", "series:"))])
        self.check("Children see fewer titles (%d instead of %d)" % (children, family), 0 < children < family, str(self.ids(a))[:200])
        f = r("get_age_rating", step="get_age_rating with profile")
        self.check("get_age_rating: profile_fsk 12", f and f.get("profile_fsk") == 12, str(f))
        r("select_profile", {"profile_id": "pro-9"}, expected=(404,), step="select_profile unknown (404)")
        r("select_profile", {}, expected=(400,), step="select_profile without arguments (400)")
        p = r("select_profile", {"show_card": True}, step="select_profile card")
        a = self.call("get_view", step="Card \"Who is watching?\"")
        self.check("view: profile_picker with profile:pro-1", a and a.get("screen") == "profile_picker" and "profile:pro-1" in self.ids(a), str(a)[:200])
        a = self.view(activate="profile:pro-1")
        self.check("activate profile:pro-1: family, card closed", a and a.get("screen") != "profile_picker", str(a)[:200])
        p = r("list_profiles", step="list_profiles afterwards")
        self.check("Family active again", p and p.get("active") == "pro-1", str(p)[:200])
        time.sleep(2)
        self.view(screen="library")

        # --- Age rating (PIN, hiding, lock, unlocking, switching off)
        f = r("get_age_rating")
        self.check("Age rating off at the start", f and f.get("level") is None, str(f))
        r("set_age_rating", {"level": 12}, expected=(400,), step="set_age_rating without a new PIN (400)")
        f = r("set_age_rating", {"level": 12, "new_pin": "4711"}, step="set_age_rating up to FSK 12")
        self.check("Up to FSK 12: three hidden (16, 18, without FSK)", f and f.get("level") == 12 and f.get("hidden") == 3, str(f))
        a = self.view(screen="library")
        self.check("Library without tit-2004/2005/2009", not ({"title:tit-2004", "title:tit-2005", "title:tit-2009"} & set(self.ids(a)))
                   and "title:tit-2002" in self.ids(a), str(self.ids(a))[:300])
        # Next episode automatically off until its own section: otherwise after every episode end (sleep timer,
        # seeking to the end) the next episode starts by itself and the following checks run against another title
        r("set_setting", {"name": "app.next_episode", "value": False}, step="set_setting app.next_episode off")
        r("set_setting", {"name": "app.age_rating", "value": 18}, expected=(409,), step="set_setting app.age_rating (409)")
        # Decode Dolby Digital ourselves (listening comparison): setting it always works, diagnose names the path, off again
        tp = r("set_setting", {"name": "app.audio_pcm", "value": True}, step="set_setting app.audio_pcm on")
        self.check("app.audio_pcm on", isinstance(tp, dict) and tp.get("value") is True, str(tp)[:200])
        dg = r("diagnose", step="diagnose audio PCM path")
        tpd = self.audio_pcm(dg)
        self.check("diagnose: audio PCM path active from the setting", isinstance(tpd, dict) and tpd.get("active") is True
                   and tpd.get("source") == "setting", str(tpd)[:200])
        el = r("get_settings", step="get_settings with app.audio_pcm (on, so visible)")
        self.check("get_settings names app.audio_pcm while on", "app.audio_pcm" in str(el), str(el)[:120])
        r("set_setting", {"name": "app.audio_pcm", "value": "yes"}, expected=(400,), step="set_setting app.audio_pcm not a boolean (400)")
        r("set_setting", {"name": "app.audio_pcm", "value": False}, step="set_setting app.audio_pcm off")
        dg = r("diagnose", step="diagnose audio PCM path off")
        # source "off": value of AppFacade.audioPCMState
        self.check("diagnose: audio PCM path off", (self.audio_pcm(dg) or {}).get("source") == "off", str(self.audio_pcm(dg) or dg)[:200])
        r("set_age_rating", {"level": 18, "pin": "0000"}, expected=(403,), step="set_age_rating wrong PIN (403)")
        a = self.view(title_id="tit-2005")
        self.check("tit-2005 opened directly: locked, without play", "locked" in self.ids(a)
                   and not any(i.startswith("play:") for i in self.ids(a)), str(self.ids(a)))
        r("start_playback", {"title_id": "tit-2005"}, expected=(403,), step="start_playback locked (403)")
        f = r("set_age_rating", {"title_id": "tit-2005", "pin": "4711"}, step="set_age_rating title_id (unlock)")
        a = self.call("get_view", step="tit-2005 after unlocking")
        self.check("tit-2005 unlocked: play available", "play:dat-2005" in self.ids(a), str(self.ids(a))[:200])
        f = r("set_age_rating", {"off": True, "pin": "4711"}, step="set_age_rating off")
        self.check("Age rating off, PIN deleted", f and f.get("level") is None and f.get("pin_set") is False, str(f))
        self.view(screen="library")

        # --- Setup notices (iOS: nothing detectable, so show nothing; tvOS see SetupTests)
        e = r("get_display_matching")
        hs = (e or {}).get("hints") or []
        self.check("Setup: content_adjust and hdr_output, unknown on iOS, no card",
                   [h.get("id") for h in hs] == ["content_adjust", "hdr_output"] and all(h.get("state") == "unknown" for h in hs)
                   and e.get("card") is None and e.get("adjust_allowed") is None, str(e)[:300])
        r("handle_setup_notice", {"id": "content_adjust", "action": "show"}, expected=(409,),
          step="handle_setup_notice show, not open (409)")
        r("handle_setup_notice", {"id": "doesnotexist", "action": "later"}, expected=(404,),
          step="handle_setup_notice unknown (404)")
        e = r("handle_setup_notice", {"id": "content_adjust", "action": "never_ask"},
              step="handle_setup_notice never_ask")
        self.check("Setup: never_ask set", e and e["hints"][0].get("never_ask") is True, str(e)[:200])
        e = r("handle_setup_notice", {"id": "content_adjust", "action": "ask_again"},
              step="handle_setup_notice ask_again")
        self.check("Setup: ask_again", e and e["hints"][0].get("never_ask") is False, str(e)[:200])

        # --- Series and episode (from the library)
        a = self.view(activate="series:ser-n-hafenamt-lindholm")
        self.check("Series: screen series", a.get("screen") == "series", str(a)[:200])
        self.check("Series: five episodes and Continue with", {"episode:tit-2101", "episode:tit-2105", "next:tit-2102"} <= set(self.ids(a)),
                   str(self.ids(a)))
        a = self.view(activate="episode:tit-2104")
        hdr = self.element(a, "technical:dat-2104:hdr")
        self.check("Episode: detail page with tech data (HDR10)", hdr and hdr.get("details") == "HDR10", str(hdr))
        self.view(screen="back")
        self.view(screen="back")

        # --- Detail page: tech data (row ids technical:<file>:<field>, field ids of MediaLibrary.swift TechLines)
        a = self.view(title_id="tit-2007")
        br = self.element(a, "technical:dat-2007:frame_rate")
        self.check("Detail: pulldown in the frame rate", br and "23,976" in br.get("details", "") + br.get("details", "").replace(".", ","),
                   str(br))
        self.check("Detail: track rows", any(i.startswith("track:dat-2007:audio-") for i in self.ids(a)), str(self.ids(a))[:300])
        for field in ("container", "video", "resolution", "frame_rate", "hdr", "bitrate", "audio"):
            self.check("Detail: technical:%s" % field, "technical:dat-2007:%s" % field in self.ids(a), "missing")

        # --- Matching: merge duplicate movies (tit-2007 + tit-2009)
        time.sleep(1.5)
        a = self.call("get_view", step="Matching tit-2007: get_view")
        zl = [i for i in self.ids(a) if i.startswith("same_merge:")]
        self.check("Matching: duplicate movies tit-2007/tit-2009", zl, str(self.ids(a))[:400])
        if zl:
            self.view(activate=zl[0])
            time.sleep(2)
            s = r("search", {"text": "Funkstille"}, step="search after merging")
            self.check("Merge: tit-2009 gone", s is not None and "tit-2009" not in json.dumps(s), str(s)[:300])

        # --- Matching: candidate, confirm, keep apart (tit-2006 + tit-2008)
        self.view(screen="library")
        a = self.view(title_id="tit-2006")
        time.sleep(2)
        a = self.call("get_view", step="Matching tit-2006: get_view")
        ids = self.ids(a)
        rights = self.element(a, "permissions")
        self.check("Matching: permission maintain", rights and rights.get("text") == "maintain", str(rights))
        self.check("Matching: status, evidence, candidates", {"match", "evidence:0", "candidate:0", "candidate:1"} <= set(ids), str(ids)[:400])
        apart = [i for i in ids if i.startswith("same_separate:")]
        self.check("Matching: duplicate movies tit-2006/tit-2008", apart, str(ids)[:400])
        if apart:
            a = self.view(activate=apart[0])
            time.sleep(1.5)
            a = self.call("get_view", step="after keeping apart: get_view")
            self.check("Kept apart: group gone", not any(i.startswith("same:") for i in self.ids(a)), str(self.ids(a))[:300])
        a = self.view(activate="candidate:0")
        time.sleep(1.5)
        a = self.call("get_view", step="after candidate: get_view")
        k0 = self.element(a, "candidate:0")
        self.check("Candidate 0 picked (✓)", k0 and "✓" in k0.get("text", ""), "%s / hint %s" % (k0, a.get("hint")))
        if "matching_confirm" in self.ids(a):
            self.view(activate="matching_confirm")
            time.sleep(1.5)
            a = self.call("get_view", step="after confirming: get_view")
        z = self.element(a, "match")
        # The status text is localized: confirmed = no confirm button any more (AppFacade.swift)
        self.check("Matching confirmed", z and "matching_confirm" not in self.ids(a), "%s / hint %s" % (z, a.get("hint")))
        self.matching_flow()

        # --- Playback from the detail page (episode with Continue Watching)
        self.view(screen="library")
        a = self.view(title_id="tit-2102")
        w = [i for i in self.ids(a) if i.startswith("continue:")]
        self.check("Detail tit-2102: continue from", w, str(self.ids(a))[:300])
        a = self.view(activate="play:dat-2102")
        time.sleep(2)
        z = r("get_state")
        # get_state keeps the protocol's playback state (status values playing, loading, paused, ...)
        self.check("Playback: playing", z and z.get("status") in ("playing", "loading"), str(z)[:300])
        sp = r("list_tracks")
        r("select_audio_track", {"language": "en"})
        z = r("get_state", step="state after audio track")
        audio = [x for x in (sp or {}).get("tracks", []) if x.get("kind") == "audio" and x.get("number") == (z or {}).get("audio_track")]
        self.check("Audio English", audio and str(audio[0].get("language", "")).startswith("en"),
                   "audio_track %s: %s" % ((z or {}).get("audio_track"), audio))
        ut = [x for x in (sp or {}).get("tracks", []) if x.get("kind") == "subtitle"]
        self.check("Medium has subtitles", ut, "no subtitle track")
        if ut:
            r("select_subtitles", {"track": ut[0]["number"]}, step="select_subtitles track")
            z = r("get_state", step="state after subtitles")
            self.check("Subtitles selected", z and z.get("subtitle_track") == ut[0]["number"], str(z)[:200])
        r("select_subtitles", {"off": True}, step="select_subtitles off")
        r("list_chapters")
        # control_playback keeps the protocol's command names (command: chapters, pause, relative, jump, ...)
        r("control_playback", {"command": "chapters", "chapters": 2}, step="control_playback chapter 2")
        r("control_playback", {"command": "pause"}, step="control_playback pause")
        r("control_playback", {"command": "relative", "seconds": -2}, step="control_playback relative")
        r("control_playback", {"command": "jump", "position": 3}, step="control_playback seek")
        r("control_playback", {"command": "volume", "value": 0.5}, step="control_playback volume")
        r("control_playback", {"command": "next"}, step="control_playback resume")
        r("set_speed", {"rate": 1.5})
        r("set_speed", {"rate": 1.0}, step="set_speed 1.0")
        r("get_queue")
        r("diagnose")
        h = r("set_diagnostics_overlay", {"on": True})
        self.check("HUD: on with numbers", h and h.get("on") is True and "output_hz_measured" in (h.get("values") or {}), str(h)[:300])
        h = r("set_diagnostics_overlay", {"on": False}, step="set_diagnostics_overlay off")
        self.check("HUD: off", h and h.get("on") is False, str(h)[:200])
        # Check frame edges (finding Apple TV 15): on, edges like the geometry, nothing cropped; smaller keeps everything
        # in the window, larger crops; reset and off put the layer back into the window.
        # Output keys of FrameEdges.swift (size, edges: the left edge via left_edge)
        b = r("get_frame_edges")
        self.check("Frame edges: off, offset 0, size 100", b and b.get("active") is False and b.get("size") == 100, str(b)[:200])
        b = r("set_frame_edges", {"active": True})
        self.check("Frame edges: on, nothing cropped", b and b.get("active") is True and b.get("nothing_cropped") is True
                   and "edges" in b and "video" in b, str(b)[:300])
        b = r("set_frame_edges", {"size": 90, "offset_x": 20}, step="set_frame_edges smaller")
        self.check("Frame edges: 90 %, shifted, nothing cropped, edges unequal",
                   b and b.get("size") == 90 and b.get("nothing_cropped") is True
                   and self.left_edge(b) > (b.get("edges") or {}).get("right", 0), str(b)[:300])
        b = r("set_frame_edges", {"size": 110}, step="set_frame_edges larger")
        self.check("Frame edges: 110 % crops", b and b.get("nothing_cropped") is False, str(b)[:300])
        # Overscan compensation per device (job Engine 36): saved it applies after switching off too, switching off
        # discards unsaved changes, reset deletes it (always reset at the end, the simulator keeps it otherwise)
        b = r("set_frame_edges", {"size": 95, "offset_x": 0, "save": True}, step="set_frame_edges save")
        self.check("Frame edges: 95 % saved", b and b.get("compensation_saved") is True and b.get("unsaved") is False
                   and (b.get("saved") or {}).get("size") == 95, str(b)[:300])
        b = r("set_frame_edges", {"size": 120, "active": False}, step="set_frame_edges off with compensation")
        w = (b or {}).get("effective") or {}
        self.check("Frame edges: off, unsaved discarded, saved compensation applies",
                   b and b.get("active") is False and b.get("size") == 95 and w.get("size") == 95
                   and b.get("nothing_cropped") is True and self.left_edge(b) > 0, str(b)[:300])
        g = (r("diagnose", step="diagnose with compensation") or {}).get("geometry") or {}
        self.check("Frame edges: diagnose.geometry names the compensation", (g.get("frame_compensation") or {}).get("size") == 95, str(g)[:300])
        b = r("set_frame_edges", {"reset": True, "active": False}, step="set_frame_edges off")
        self.check("Frame edges: off and reset", b and b.get("active") is False and b.get("size") == 100
                   and b.get("compensation_saved") is False
                   and b.get("nothing_cropped") is True, str(b)[:300])
        # Channel (nothing built in since Cinevia 1.0): read, set a test value per device and reset;
        # the demo server has no channel, confirm_on_server ends with 409 or 403
        k = r("get_update_channel")
        # fingerprint_source values of ChannelDefault.swift: fixed (built in), set per device, missing
        self.check("Channel: no built-in default",
                   k and k.get("default") is None and k.get("fingerprint_fixed") is None
                   and k.get("fingerprint_source") not in (None, "fixed"), str(k)[:300])
        test_fp = base64.b64encode(bytes([7]) * 32).decode()
        k = r("set_update_channel", {"fingerprint": test_fp}, step="set_update_channel test value")
        self.check("Channel: fingerprint set per device", k and k.get("fingerprint") == test_fp
                   and k.get("fingerprint_source") not in (None, "fixed", "missing"), str(k)[:300])
        # 409 (server without a channel) or 403 (the app's access grant without permission manage, depending on the run): rejected, nothing stored
        r("set_update_channel", {"confirm_on_server": True}, expected=(403, 409),
          step="set_update_channel confirm_on_server rejected (409/403)")
        k = r("set_update_channel", {"reset": True}, step="set_update_channel reset")
        self.check("Channel: fingerprint removed", k and k.get("fingerprint_source") == "missing"
                   and k.get("fingerprint") is None, str(k)[:300])
        # Diagnostics export: in the simulator without path (content in the answer), with the parts for device runs
        e = r("export_diagnostics", {})
        content = (e or {}).get("content") or {}
        # The feedback attachment is the one text field beside the fixed parts (AppFacade.diagnosticsPackage)
        fixed = ("kind", "version", "created", "app", "device", "playback", "stutter", "cadence", "listening_test", "diagnose")
        self.check("Diagnostics export: one file with stutter log, cadence, listening test, feedback attachment",
                   all(k in content for k in ("stutter", "cadence", "listening_test", "app", "diagnose"))
                   and any(isinstance(v, str) and v for k, v in content.items() if k not in fixed)
                   and str((e or {}).get("file_name", "")).startswith("cinevia-diagnose-"), str(e)[:200])
        g = r("get_smoothing")
        # Automatic (job Engine 18): default automatic, wishes with automatic, probe in the simulator without processor
        self.check("Smoothing: wish automatic, choice with reason and probe",
                   (g or {}).get("mode") == "automatic" and (g or {}).get("automatic") is True and bool((g or {}).get("reason"))
                   and isinstance((g or {}).get("probe"), list), str(g)[:200])
        g = r("set_smoothing", {"mode": "off"})
        self.check("Smoothing: set to off", (g or {}).get("mode") == "off", str(g)[:200])
        g = r("set_smoothing", {"mode": "automatic"}, step="set_smoothing automatic (back)")
        self.check("Smoothing: automatic again", (g or {}).get("mode") == "automatic", str(g)[:200])
        # A/B comparison (job Engine 27, point 3): in the simulator without processor no converter runs, then 409
        # not_possible with the overlay text; with a converter toggle twice so the state is on again
        v = r("toggle_smoothing", {}, expected=(200, 409), step="toggle_smoothing (A/B)")
        vf = (v or {}).get("error") or {}
        code = vf.get("code") if isinstance(vf, dict) else vf
        if isinstance(v, dict) and "off" in v:
            self.check("A/B: off, with overlay", v.get("off") is True and bool(v.get("overlay")), str(v)[:200])
            v = r("toggle_smoothing", {}, step="toggle_smoothing (back)")
            self.check("A/B: on again", (v or {}).get("off") is False, str(v)[:200])
        else:
            self.check("A/B: without converter not_possible", "not_possible" in str(code or v), str(v)[:200])
        # Angles: the demo medium has one (read 200, select 409 no_angles; angle media are checked by the UI tests
        # AngleTests and scripts/mac-everyday-check.py)
        w = r("select_angle", {}, step="select_angle read")
        self.check("Angles: one, angle 1", w and w.get("angle") == 1 and w.get("angle_count") == 1, str(w))
        r("select_angle", {"angle": 2}, expected=(409,), step="select_angle 2 (409 no_angles)")
        # Keys as on the Mac and with a keyboard on the iPad: i twice (HUD on and off), up (volume)
        t1 = r("press_key", {"key": "i"}, step="press_key i")
        t2 = r("press_key", {"key": "i"}, step="press_key i (back)")
        self.check("Key i toggles the HUD", t1 and t2 and t1.get("hud") != t2.get("hud"), "%s / %s" % (t1, t2))
        t = r("press_key", {"key": "up"}, step="press_key up")
        self.check("Key up: volume", t and "volume" in t, str(t))
        r("press_key", {"key": "x"}, expected=(400,), step="press_key unknown (400)")
        a = self.view(reveal=["tracks"])
        self.check("Reveal tracks", "tracks" in (a.get("revealed") or []), str(a.get("revealed")))
        # --- Offset (remembered per version)
        r("get_offset")
        v = r("set_offset", {"audio_ms": 120, "subtitle_ms": -300})
        self.check("Offset set and remembered", v and v.get("audio_ms") == 120 and v.get("subtitle_ms") == -300 and v.get("saved"),
                   str(v))
        r("set_offset", {"audio_ms": 9000}, expected=(400,), step="set_offset out of range (400)")
        # Element ids offset:audio+10 / offset:subtitles-100 (AppFacade.swift)
        a = self.view(activate="offset:audio+10")
        v = r("get_offset", step="offset after offset:audio+10")
        self.check("Offset through the view +10 ms", v and v.get("audio_ms") == 130, str(v))
        self.check("Offset in the controls", self.element(a, "offset") is not None, str(self.ids(a))[:300])
        self.view(hide=["tracks"])
        # On the server (PUT /files/{id}/offset half a second after the last change)
        time.sleep(1.2)
        v = r("get_offset", step="offset on the server?")
        self.check("Offset on the server (on_server)", v and v.get("on_server") is True, str(v))
        st, sv = self.demo("GET", "/files/dat-2102/offset")
        self.check("Demo server has the offset", st == 200 and sv and sv.get("audio_ms") == 130 and sv.get("subtitle_ms") == -300, "%s %s" % (st, sv))
        b = r("screenshot", {"max_width": 400})
        self.check("Screenshot PNG", b and b.get("bytes", 0) > 1000, str(b))
        b = r("get_view_image", {"max_width": 300, "max_height": 300})
        width, height = (b or {}).get("png") or (0, 0)
        self.check("get_view_image: PNG at most 300x300", b and b.get("type") == "image/png" and 0 < width <= 300 and 0 < height <= 300,
                   "%sx%s %s" % (width, height, {k: v for k, v in (b or {}).items() if k != "png"}))
        self.check("get_view_image: link to playback", b and (b.get("link") or "").startswith(self.scheme + "://play/tit-2102"),
                   str((b or {}).get("link")))
        self.check("get_view_image: screen playback", b and b.get("screen") == "playback", str((b or {}).get("screen")))
        # --- Subtitle style (playback > setting > system)
        d = r("get_subtitle_style")
        self.check("Style: system values", d and (d.get("system") or {}).get("color", "").startswith("#"), str(d)[:200])
        d = r("set_subtitle_style", {"color": "yellow", "position": "top"}, step="set_subtitle_style (playback)")
        self.check("Style for this playback only", d and d["effective"].get("color") == "#FFE600" and d["source"].get("color") == "playback",
                   str(d)[:300])
        d = r("set_subtitle_style", {"size": 1.5, "persistent": True}, step="set_subtitle_style (persistent)")
        self.check("Style as a setting", d and d["setting"].get("size") == 1.5, str(d)[:300])
        r("set_subtitle_style", {"background": "colorful"}, expected=(400,), step="set_subtitle_style invalid (400)")
        a = self.view(reveal=["tracks"], activate="subtitle:size+")
        d = r("get_subtitle_style", step="style after subtitle:size+")
        self.check("View: subtitles larger (1.6)", d and abs(d["effective"].get("size", 0) - 1.6) < 0.01, str(d)[:300])
        self.view(activate="subtitle:standard")
        self.view(hide=["tracks"])
        r("set_setting", {"name": "app.subtitle_color", "value": "cyan"}, step="set_setting app.subtitle_color")
        d = r("get_subtitle_style", step="style after set_setting")
        self.check("Setting and view: playback layer empty, color cyan", d and d["effective"].get("color") == "#00FFFF"
                   and not any(v == "playback" for v in d["source"].values()), str(d)[:300])
        r("set_subtitle_style", {"size": "system", "color": "system", "persistent": True}, step="style reset")
        # --- Speed, chapters and sleep timer
        r("set_speed", {"rate": 0.5}, expected=(400,), step="set_speed 0.5 (below 0.75: 400)")
        a = self.view(reveal=["tracks"], activate="speed:1.25")
        z = r("get_state", step="state after speed:1.25")
        self.check("Speed through the view", self.element(a, "speed") and "1,25" in self.element(a, "speed")["text"]
                   or "1.25" in str(self.element(a, "speed")), str(self.element(a, "speed")))
        r("set_speed", {"rate": 1.0}, step="set_speed back to 1")
        self.view(hide=["tracks"])
        # Revealed part "chapters", chapter element ids chapter:<n> (AppFacade.swift)
        a = self.view(reveal=["chapters"])
        self.check("Chapter bar revealed", "chapters" in (a.get("revealed") or []) and "chapter:1" in self.ids(a), str(a)[:300])
        self.view(activate="chapter:1")
        self.view(hide=["chapters"])
        s1 = r("set_sleep_timer", {"minutes": 30})
        self.check("Sleep timer 30 min", s1 and s1.get("active") and 1790 < (s1.get("remaining_s") or 0) <= 1800, str(s1))
        r("get_sleep_timer")
        r("set_sleep_timer", {"minutes": 5, "off": True}, expected=(400,), step="set_sleep_timer two arguments (400)")
        chapters = (r("list_chapters", step="list_chapters for the sleep timer") or {}).get("chapters", [])
        k1 = chapters[0] if chapters else None
        end = (k1 or {}).get("end") or (chapters[1]["start"] if len(chapters) > 1 else None)
        if end:
            r("control_playback", {"command": "jump", "position": max(0, end - 2)}, step="seek shortly before the chapter end")
            r("control_playback", {"command": "next"}, step="resume for the sleep timer")
            s2 = r("set_sleep_timer", {"until": "chapter_end"}, step="set_sleep_timer until chapter_end")
            self.check("Sleep timer until chapter end: less than 3 s left", s2 and (s2.get("remaining_s") or 99) < 3, str(s2))
            time.sleep(4)
            z = r("get_state", step="state after sleep timer")
            s3 = r("get_sleep_timer", step="get_sleep_timer after firing")
            self.check("Sleep timer paused (chapter end)", z and z.get("status") == "paused" and abs((z.get("position") or 0) - end) < 0.6
                       and s3 and not s3.get("active"), "%s / %s / end %s" % (str(z)[:200], s3, end))
            r("control_playback", {"command": "next"}, step="resume after sleep timer")
        else:
            self.check("Medium has chapters with an end", False, str(chapters)[:200])
        r("set_sleep_timer", {"off": True}, step="set_sleep_timer off")
        # --- Picture in picture. The iOS simulator cannot do it (isPictureInPictureSupported false): then check the
        # "not supported" path; the real flow runs against the Mac app (scripts/pip-check.py)
        b = r("get_picture_in_picture")
        r("set_picture_in_picture", {}, expected=(400,), step="set_picture_in_picture empty (400)")
        a = self.view()
        if b and b.get("supported"):
            self.check("Element frame_in_frame", self.element(a, "frame_in_frame") is not None, str(self.ids(a))[:300])
            b = r("set_picture_in_picture", {"on": True}, step="set_picture_in_picture on")
            self.check("Picture in picture on", b and b.get("active"), str(b))
            b = r("set_picture_in_picture", {"on": False}, step="set_picture_in_picture off")
            self.check("Picture in picture off", b and not b.get("active"), str(b))
        else:
            self.check("Without picture in picture no element frame_in_frame", self.element(a, "frame_in_frame") is None, str(self.ids(a))[:300])
            r("set_picture_in_picture", {"on": True}, expected=(501,), step="set_picture_in_picture on (simulator: 501 not_supported)")
        # Restart the same version: the offset comes back (server before local), then reset
        r("start_playback", {"title_id": "tit-2102", "file_id": "dat-2102"}, step="start_playback (same version)")
        v = r("get_offset", step="offset after restart")
        self.check("Offset per version back", v and v.get("audio_ms") == 130 and v.get("subtitle_ms") == -300, str(v))
        # Another device changes the offset on the server: the next start uses the server's value
        st, sv = self.demo("PUT", "/files/dat-2102/offset", {"audio_ms": 250, "subtitle_ms": 0})
        self.check("Other device sets the offset on the server", st == 200, "%s %s" % (st, sv))
        r("start_playback", {"title_id": "tit-2102", "file_id": "dat-2102"}, step="start_playback (offset from the server)")
        v = r("get_offset", step="offset from the server")
        self.check("Server value before the local one", v and v.get("audio_ms") == 250 and v.get("subtitle_ms") == 0 and v.get("on_server") is True, str(v))
        self.view(reveal=["tracks"])
        self.view(activate="offset:zero")
        v = r("get_offset", step="offset after offset:zero")
        self.check("Offset reset", v and v.get("audio_ms") == 0 and not v.get("saved"), str(v))
        time.sleep(1.2)
        st, sv = self.demo("GET", "/files/dat-2102/offset")
        self.check("Reset on the server too", st == 200 and sv and sv.get("audio_ms") == 0 and sv.get("subtitle_ms") == 0, "%s %s" % (st, sv))
        # --- Next episode (engine session 8): Hafenamt S01E01 -> card for S01E02, cancel, without card 409
        r("set_setting", {"name": "app.next_episode", "value": True}, step="set_setting app.next_episode on")
        r("start_playback", {"title_id": "tit-2101"}, step="start_playback Hafenamt S01E01")
        time.sleep(2)
        n = r("get_next_episode")
        self.check("get_next_episode: candidate S01E02", n and (n.get("candidate") or {}).get("title_id") == "tit-2102", str(n))
        r("control_next_episode", {"action": "now"}, expected=(409,), step="control_next_episode without card (409)")
        r("control_next_episode", {"action": "later"}, expected=(400,), step="control_next_episode wrong action (400)")
        z = r("get_state")
        r("control_playback", {"command": "jump", "position": max(0, (z or {}).get("duration", 10) - 1)}, step="control_playback to the end")
        time.sleep(4)
        n = r("get_next_episode", step="get_next_episode at the end")
        self.check("At the end: card S01E02 with remaining time", n and (n.get("card") or {}).get("title_id") == "tit-2102"
                   and 0 < (n.get("card") or {}).get("remaining_s", 0) <= 10, str(n))
        a = self.call("get_view", step="Playback: element next_episode")
        self.check("Element next_episode with Now and Cancel", {"next_episode", "next_episode_now", "next_episode_cancel"} <= set(self.ids(a)),
                   str(self.ids(a))[:300])
        n = r("control_next_episode", {"action": "cancel"}, step="control_next_episode cancel")
        self.check("Cancelled, card closed", n and n.get("canceled") is True and n.get("card") is None, str(n))
        r("start_playback", {"title_id": "tit-2103"}, step="start_playback Hafenamt S01E03")
        time.sleep(2)
        n = r("get_next_episode", step="get_next_episode last of the season")
        self.check("S01E03: last of the season, no candidate", n and n.get("candidate") is None and n.get("reason") == "last_of_season", str(n))
        r("control_playback", {"command": "stop"}, step="control_playback stop")
        r("set_setting", {"name": "app.next_episode", "value": False}, step="set_setting app.next_episode off again")

        r("start_playback", {"title_id": "tit-2201", "position": 30})
        z = r("get_state", step="state after start_playback")
        self.check("start_playback title_id", z and z.get("title_id") == "tit-2201", str(z)[:200])
        r("control_playback", {"command": "stop"}, step="control_playback stop")
        self.view(screen="back")

        # --- Deep links (like Top Shelf and openurl)
        a = r("open_link", {"url": self.scheme + "://title/tit-2007"}, step="open_link title")
        self.check("Link title: detail page", a and a.get("screen") == "title" and "play:dat-2007" in self.ids(a), str(a)[:200])
        # Build 12: frames in get_view and move_focus (one step, honest answer; unknown direction 400)
        v = r("get_view", step="get_view with frames (detail page)")
        self.check("get_view: window_width and at least one element with frame",
                   v and (v.get("window_width") or 0) > 0 and any(e.get("frame") for e in v.get("elements", [])),
                   "window_width %s" % ((v or {}).get("window_width"),))
        f = r("move_focus", {"direction": "down"}, step="move_focus down")
        self.check("move_focus: answer with direction, moved and method", f and f.get("direction") == "down" and "moved" in f and f.get("method"),
                   json.dumps(f, ensure_ascii=False)[:200])
        r("move_focus", {"direction": "across"}, expected=(400,), step="move_focus unknown (400)")
        b = r("get_view_image", {"max_width": 200}, step="get_view_image on the detail page")
        # Stage B of the server choice: the link names the server (server=<server_id>)
        self.check("get_view_image: link to the detail page", b and re.fullmatch(re.escape(self.scheme) + r"://title/tit-2007\?server=srv-[\w-]+",
                                                                                b.get("link") or ""), str((b or {}).get("link")))
        a = r("open_link", {"url": self.scheme + "://series/ser-n-hafenamt-lindholm"}, step="open_link series")
        self.check("Link series: episodes", a and a.get("screen") == "series" and "episode:tit-2101" in self.ids(a), str(a)[:200])
        a = r("open_link", {"url": self.scheme + "://play/tit-2201?position=4"}, step="open_link play")
        z = r("get_state", step="state after link play")
        self.check("Link play: tit-2201 from 4 s", z and z.get("title_id") == "tit-2201" and (z.get("position") or 0) >= 3.5,
                   str(z)[:200])
        r("open_link", {"url": "https://example.org/x"}, expected=(400,), step="open_link foreign scheme (400)")
        a = r("open_link", {"url": self.scheme + "://library"}, step="open_link library")
        self.check("Link library: list, playback closed", a and a.get("screen") == "library", str(a)[:200])

        # --- Settings
        a = self.view(screen="settings")
        self.check("Settings: screen", a.get("screen") == "settings", str(a)[:200])
        e = r("get_settings")
        old = None
        for x in (e or {}).get("settings", e if isinstance(e, list) else []):
            if x.get("name") == "app.seek_step":
                old = x.get("value")
        r("set_setting", {"name": "app.seek_step", "value": 15})
        if old is not None:
            r("set_setting", {"name": "app.seek_step", "value": old}, step="set_setting reset")
        r("set_setting", {"name": "services.feedback", "value": False}, expected=(409,), step="set_setting services.* (409)")
        self.view(screen="back")

        # --- Administration
        zg = r("list_access_grants")
        r("get_log", {"count": 5})
        r("get_pairing")
        r("clear_recent")
        own = None
        for x in (zg or {}).get("access_grants", zg if isinstance(zg, list) else []):
            own = own or x.get("id")
        if own:
            r("set_access_role", {"id": own, "role": "manage"}, step="set_access_role (start grant, same role)")
        r("revoke_access", {"id": "does-not-exist"}, expected=(404,), step="revoke_access (unknown, 404)")
        # Jobs (convert_video): the sample server knows the job routes over REST (server d6ea225), but has no
        # DVD images; creating passes on its 400 (video transcoding only for DVDs) as 502 "Server: ...", the batch
        # rejects every episode. The path with DVD and queue is checked by the UI tests against scripts/convert-mock.py
        # (TranscodeTests). Nothing is created on the Pi.
        au = r("list_jobs", {"title_id": "tit-2005"})
        self.check("list_jobs: state loaded (sample server with jobs)", self.present(au), str(au)[:200])
        r("create_job", {"title_id": "tit-2005"}, expected=(400, 502), step="create_job (sample server without DVD image)")
        # recognize_subtitles at the sample server (submodule 539b00f, demo-server.sh with the converter demo): tit-2001
        # has the image tracks 3 (VobSub ger) and 6 (PGS eng); the simulated converter recognizes in about 4 s and stores
        # track 10001. Without track the app checks itself; the server rejects a text track with its "no image track" code.
        r("create_job", {"kind": "recognize_subtitles", "file_id": "dat-2001"}, expected=(400,),
          step="create_job recognize_subtitles without track (400)")
        f = r("create_job", {"kind": "recognize_subtitles", "file_id": "dat-2001", "track": 4}, expected=(400, 502),
              step="create_job recognize_subtitles text track 4 (server rejects)")
        # REST passes on the server's message as detail_code/detail_values (the server: invalid field with the partial
        # message code track_no_image); the MCP core (submodule) shows only the text on errors, there the server's text
        # is enough
        no_image = "track_no_image"
        if self.transport == "rest":
            values = (f.get("detail_values") or {}) if isinstance(f, dict) else {}
            self.check("Recognize text track: detail_code no image track from the server", isinstance(f, dict)
                       and (f.get("detail_code") == no_image or values.get("message_code") == no_image), str(f)[:300])
        else:
            # Server text (protocol/messages.md track_no_image)
            text = json.dumps(f or {}, ensure_ascii=False)
            self.check("Recognize text track: text of the server (no image subtitle)", "image subtitle" in text, str(f)[:300])
        e1 = r("create_job", {"kind": "recognize_subtitles", "file_id": "dat-2001", "track": 3},
               step="create_job recognize_subtitles track 3 (sample server with converter demo)") or {}
        e2 = r("create_job", {"kind": "recognize_subtitles", "file_id": "dat-2001", "track": 3},
               step="create_job recognize_subtitles track 3 again (pending: the same)") or {}
        self.check("Recognize: second create returns the same job", e1.get("job_id") and e1.get("job_id") == e2.get("job_id"),
                   "%s / %s" % (e1.get("job_id"), e2.get("job_id")))
        done = {}
        # Job status and message code pass through from the server (done, subtitles_recognized)
        for _ in range(30):
            au = r("list_jobs", {"title_id": "tit-2001"}, step="list_jobs tit-2001 (recognizing)") or {}
            done = next((x for x in au.get("items") or [] if x.get("job_id") == e1.get("job_id")), {})
            if done.get("status") in ("done", "error"):
                break
            time.sleep(0.5)
        self.check("Recognize done with its message code and text",
                   done.get("status") == "done" and done.get("message_code") == "subtitles_recognized"
                   and "ocr.vtt" in (done.get("message") or ""), str(done)[:300])
        a = self.view(title_id="tit-2001")
        st = self.element(a, "recognize_state:dat-2001:3") or {}
        self.check("Detail: recognized track 10001 in the state, button for track 6 stays",
                   "detected 10001" in (st.get("details") or "") and self.element(a, "recognize:dat-2001:6") is not None
                   and self.element(a, "recognize:dat-2001:3") is None, str(st)[:300])
        r("create_job", {"kind": "smoothing", "title_id": "tit-2001"}, expected=(400,), step="create_job unknown kind (400)")
        st = r("create_jobs", {"series_id": "ser-n-hafenamt-lindholm", "season": 1})
        self.check("create_jobs: batch without DVDs creates nothing, rejects",
                   isinstance(st, dict) and st.get("new") == 0 and len(st.get("rejected") or []) > 0, str(st)[:200])
        r("create_jobs", {"season": 1}, expected=(400,), step="create_jobs season without series_id (400)")
        uz = r("list_pending_transcodes")
        self.check("list_pending_transcodes: sample server without DVDs, count 0",
                   isinstance(uz, dict) and uz.get("count") == 0 and uz.get("titles") == [], str(uz)[:200])
        r("cancel_job", {"job_id": "does-not-exist"}, expected=(404,), step="cancel_job (unknown, 404)")
        # Retry (Engine 11, point 2): unknown job 404; the path with failed jobs is checked by the UI tests
        # against the mock
        r("retry_job", {"job_id": "does-not-exist"}, expected=(403, 404), step="retry_job (unknown, 404)")
        # Unavailable titles (Engine 11, point 1): at the demo server everything is there; file gone/back is checked by
        # scripts/availability-check.py against the mock
        nv = r("list_unavailable")
        self.check("list_unavailable: demo server without missing files, count 0",
                   isinstance(nv, dict) and nv.get("count") == 0 and nv.get("items") == [], str(nv)[:200])
        na = self.view(screen="not_playable")
        self.check("Screen not_playable: empty", na.get("screen") == "not_playable" and "not_playable_empty" in self.ids(na),
                   str(self.ids(na))[:200])
        self.view(screen="library")
        # Enqueue all DVDs, overview and transcoder settings (Engine 10, steps 2 and 3): preview and create create
        # nothing without DVDs; the setting is set to its own value (demo server in memory)
        ev = r("enqueue_dvds")
        self.check("enqueue_dvds: preview (dry run), sample server without DVDs, new 0",
                   isinstance(ev, dict) and ev.get("probe") is True and ev.get("new") == 0, str(ev)[:200])
        ea = r("enqueue_dvds", {"dry_run": False})
        self.check("enqueue_dvds dry_run false: nothing created", isinstance(ea, dict) and ea.get("new") == 0, str(ea)[:200])
        ue = r("jobs_overview")
        self.check("jobs_overview: counters there", isinstance(ue, dict) and len(ue) > 0, str(ue)[:200])
        # Reading and setting need the permission manage; the access grant paired here does not have it (403 no_access,
        # the app then shows only the values from the overview). With manage: set to its own value.
        # The server settings keep their protocol names (conversion_*).
        ue_e = r("get_transcoder_settings", expected=(200, 403), step="get_transcoder_settings (without manage 403)")
        order = ue_e.get("conversion_order") if isinstance(ue_e, dict) else None
        ue_s = r("set_transcoder_settings", {"conversion_order": order or "continue_watching"}, expected=(200, 403),
                 step="set_transcoder_settings (own value; without manage 403)")
        if order:
            self.check("set_transcoder_settings: same value back",
                       isinstance(ue_s, dict) and ue_s.get("conversion_order") == order, str(ue_s)[:200])
        # Server gone and back, server page, server choice (Engine 12): here only connected; outage and return are
        # checked by scripts/connection-check.py against the connection mock
        vb = r("get_connection", {"check": True})
        self.check("get_connection check: connected", isinstance(vb, dict) and vb.get("state") == "connected", str(vb)[:200])
        # Probe path of the app's server client (Connection.swift ProbePath)
        self.check("get_connection: health probe (demo server since protocol 1.0.0-rc.1)", isinstance(vb, dict)
                   and vb.get("probe") == "/health" and vb.get("probe_path") == "health", str(vb)[:300])
        sv = r("get_server_status")
        self.check("get_server_status: state loaded, traffic light, app_version",
                   self.present(sv) and sv.get("traffic_light") in ("calm", "loaded", "overloaded", "unknown")
                   and sv.get("app_version"), str(sv)[:200])
        ql = r("list_sources", {"preview": True})
        self.check("list_sources preview: state loaded, entries", self.present(ql)
                   and isinstance(ql.get("items"), list), str(ql)[:200])
        # Findings per source (Engine 23): read only; unknown source 404, otherwise 200 (manage) or 403 (without)
        r("get_source_findings", {"source": "src-does-not-exist"}, expected=(404,), step="get_source_findings (unknown, 404)")
        qid = next((e.get("id") for e in (ql.get("items") or []) if isinstance(e, dict) and e.get("id")), None) \
            if isinstance(ql, dict) else None
        if qid:
            r("get_source_findings", {"source": qid}, expected=(200, 403), step="get_source_findings (200 or 403)")
        # Self-update (Engine 19): the sample server has no channel; the demo access grant has no manage
        sa = r("get_server_update", {"check_now": True})
        # snapshot: loading state of the app (ServerPage.swift Status); state: the server's update state (none without
        # a channel)
        self.check("get_server_update: loaded (channel off) or no_access, may_install",
                   isinstance(sa, dict) and sa.get("snapshot") in ("present", "no_access") and "may_install" in sa
                   and (not self.present(sa) or (sa.get("channel") is None and sa.get("state") == "none")), str(sa)[:300])
        self.check("get_server_status: update as a block", isinstance(sv, dict) and isinstance(sv.get("update"), dict),
                   str(sv.get("update") if isinstance(sv, dict) else sv)[:200])
        r("install_server_update", {}, expected=(400, 422), step="install_server_update without version (422)")
        r("install_server_update", {"version": "9.9.9"}, expected=(403, 409),
          step="install_server_update (without manage 403, sample server without channel 409)")
        r("set_backup", {}, expected=(400, 422), step="set_backup without time (422)")
        r("set_backup", {"off": True}, expected=(200, 403), step="set_backup off (without manage 403)")
        r("switch_server", {"address": "http://127.0.0.1:1"}, expected=(404,), step="switch_server (no other server, 404)")
        # Server choice: removal only as a preview (configured server), unknown key 404, executing it through the
        # view 409; screen server_choice with the configured server
        ev = r("preview_server_removal", {}, step="preview_server_removal (preview, configured server)")
        self.check("preview_server_removal: preview with text, changes nothing", isinstance(ev, dict) and ev.get("text")
                   and ev.get("active") is True, str(ev)[:200])
        r("preview_server_removal", {"server": "srv-does-not-exist"}, expected=(404,), step="preview_server_removal (unknown, 404)")
        sw = self.view(screen="server_choice")
        line = next((i for i in self.ids(sw) if i.startswith("server_remove:")), None)
        self.check("Screen server_choice: server with remove", sw.get("screen") == "server_choice" and line, str(self.ids(sw))[:200])
        if line:
            self.call("navigate", {"activate": line}, expected=(409,), step="activate server_remove (409, on the screen only)")
        self.view(screen="library")
        ss = self.view(screen="server_state")
        self.check("Screen server_state: version and backup", ss.get("screen") == "server_state"
                   and "server_version" in self.ids(ss) and "app_version" in self.ids(ss), str(self.ids(ss))[:200])
        ei = self.view(screen="settings")
        self.check("Settings: About with app and server version", "over_app_version" in self.ids(ei)
                   and "over_server_version" in self.ids(ei), str(self.ids(ei))[:300])
        self.view(screen="library")
        # Pair a remote: request, status, wrong code, cancel (REST only, before the token).
        # Request body: PairingRequest (device_name, device_kind, platform; OpenAPI.swift)
        p = r("requestPairing", {"device_kind": "script", "device_name": "Completeness", "platform": "python"})
        pid = (p or {}).get("id") if isinstance(p, dict) else None
        if pid:
            r("getPairingStatus", {"pairing_id": pid})
            r("confirmPairing", {"pairing_id": pid, "code": "000000"}, expected=(400, 410))
        r("cancel_pairing", expected=(200, 204, 404))

        # --- Forget the server and renew the token (last)
        r("forget_server")
        a = self.call("get_view", step="after forget_server: get_view")
        t = r("renew_token")
        new = (t or {}).get("token") if isinstance(t, dict) else None
        self.check("renew_token returns a token", new, str(t)[:100] if t else "-")


def restart_demo(port):
    subprocess.run([os.path.join(HERE, "demo-server.sh"), "--background"], check=True,
                   env=dict(os.environ, DEMO_PORT=str(port)), stdout=subprocess.DEVNULL)


def restart_app(device, port, token):
    subprocess.run(["xcrun", "simctl", "terminate", device, BUNDLE], stderr=subprocess.DEVNULL)
    subprocess.run(["xcrun", "simctl", "launch", device, BUNDLE, "-without-server", "-control-port", str(port),
                    "-control-token", token, "-AppleLanguages", "(de)"], check=True, stdout=subprocess.DEVNULL)
    for _ in range(60):
        try:
            urllib.request.urlopen("http://127.0.0.1:%d%s/health" % (port, API), timeout=2)
            return
        except Exception:
            time.sleep(0.5)
    raise Failure("App does not answer on port %d" % port)


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--transports", default="rest,mcp", help="rest, mcp or both (comma separated)")
    p.add_argument("--device", default="iPhone 18 Pro Max", help="simulator name or UDID")
    p.add_argument("--port", type=int, default=47891)
    p.add_argument("--token", default="completeness")
    p.add_argument("--demo-port", type=int, default=int(os.environ.get("DEMO_PORT", 8799)))
    p.add_argument("--no-start", action="store_true", help="app and demo server are already running")
    p.add_argument("--app", help="address of the app (default http://127.0.0.1:<port>)")
    p.add_argument("--report", help="write a Markdown report here")
    a = p.parse_args()
    address = a.app or "http://127.0.0.1:%d" % a.port
    demo = "http://127.0.0.1:%d" % a.demo_port
    log = os.path.join(ROOT, "build", "demo", "server.log")

    everything, mcp_tools, routes = [], set(), {}
    for transport in a.transports.split(","):
        if not a.no_start:
            restart_demo(a.demo_port)
            restart_app(a.device, a.port, a.token)
            time.sleep(2)
        app = App(address, a.token)
        routes = app.load_routes()
        mcp_tools |= set(app.mcp_start())
        run = Run(app, transport, log)
        try:
            run.flow(demo)
        except Exception as e:
            run.results.append([transport, "Aborted", "-", False, "%s: %s" % (type(e).__name__, e)])
        everything += run.results
        n_failed = sum(1 for x in run.results if not x[3])
        print("== %s: %d steps, %d failures" % (transport, len(run.results), n_failed))
        for x in run.results:
            if not x[3]:
                print("   FAILURE %-40s %s" % (x[1][:40], x[4]))

    # Coverage per tool
    names = sorted(set(routes) | mcp_tools)
    lines, gaps = [], []
    for n in names:
        rest = [x for x in everything if x[2] == n and x[0] == "rest"]
        mcp = [x for x in everything if x[2] == n and x[0] == "mcp"]

        def cell(calls, exists):
            if not exists:
                return "–"
            if not calls:
                return "GAP"
            return "ok (%d)" % len(calls) if all(x[3] for x in calls) else "FAILURE"
        cr = cell(rest, n in routes)
        cm = cell(mcp, n in mcp_tools) if n not in REST_ONLY else "– (%s)" % REST_ONLY[n]
        if "rest" not in a.transports:
            cr = cr if cr != "GAP" else "–"
        if "mcp" not in a.transports:
            cm = cm if cm != "GAP" else "–"
        if "GAP" in (cr, cm):
            gaps.append(n)
        lines.append("| `%s` | %s | %s |" % (n, cr, cm))
    checks = [x for x in everything if x[2] == "-"]
    text = ["| Tool | REST | MCP |", "|---|---|---|"] + lines
    text += ["", "Checks: %d, %d of them ok." % (len(checks), sum(1 for x in checks if x[3]))]
    failures = [x for x in everything if not x[3]]
    if failures:
        text += ["", "| Transport | Step | Finding |", "|---|---|---|"]
        text += ["| %s | %s | %s |" % (x[0], x[1].replace("|", "/"), x[4].replace("|", "/")[:200]) for x in failures]
    print("\n".join(text))
    if a.report:
        os.makedirs(os.path.dirname(os.path.abspath(a.report)), exist_ok=True)
        open(a.report, "w").write("\n".join(text) + "\n")
    print("\n%d tools, %d gaps, %d failures" % (len(names), len(gaps), len(failures)))
    sys.exit(0 if not gaps and not failures else 1)


if __name__ == "__main__":
    main()
