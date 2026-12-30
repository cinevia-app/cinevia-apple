#!/usr/bin/env python3
"""Mock for DVDs without MPEG-2 in front of the demo server: converted variant, suggestion convert_video, queue.

The example server does not know `GET /jobs` over REST and suggests only a general conversion for DVDs. The mock
emulates what the real server does (server session 15, docs/server.md jobs and negotiation) and passes everything else
on to the demo server (videos with range too):

- Title --dvd (default tit-2005 "The Last Ferry to Isenwerd") is a DVD: variant dat-2005 as `iso` with MPEG-2 PAL
  720x576 (interlaced flag), 4.3 GB. Underneath, the demo server's H.264 file keeps playing.
- `POST /playback/negotiate` for the title: if the client reports no `mpeg2`, the DVD is rejected (`video_codec`) and the
  suggestion is `request_conversion` with `job.kind convert_video` (message `suggestion_convert_video`), like the
  server. With MPEG-2 (Mac) the original stays in front. Once the conversion is done, the variant dat-9005
  (`role conversion`, `origin converter`, `derived_from dat-2005`, label "transcoded", H.264 MKV) is added and offered.
- `POST /jobs` (kind convert_video, permission maintain) creates a job; an identical open one comes back with 200. It
  goes through these stages per --step seconds: waiting at space 2 (another convert_video is running), waiting at space
  1 (with --night-window two steps with `message_code waiting_on_night_window`), running for three steps with
  `progress` and `remaining_time`, then done with `result_file_id dat-9005`. With --hold it stays at space 2.
- `GET /jobs` (newest first, with space/remaining_time), `GET /jobs/{id}`, `DELETE /jobs/{id}` (canceled). Plus a
  foreign finished `convert_audio` (job-1) and a foreign running `convert_video` for tit-2008 (job-2).
- Episode DVDs (server sessions 16/17): the episodes of --dvd-series season --dvd-season (default Harbor Office
  Lindholm, season 1) count as DVDs without conversion. `GET /titles` and `GET /series/{id}/episodes` carry
  `conversion` (possible, waiting, running, done) for them and for the DVD title; `GET /titles?conversion=...` filters by
  it (with `total`). `POST /jobs/batch` with `series_id` (and `season`) or `title_ids` creates one job per episode DVD
  (`BatchResult`; already open ones are included, titles without a DVD go under `rejected` with
  `convert_video_only_dvd`); these jobs wait (space 3, 4, …) until `POST /mock/finish`.
- Enqueue all DVDs (server sessions 18/19): `POST /jobs/enqueue` (with `probe` or `?probe=1` only counting) takes the
  DVD title and the episode DVDs with `conversion possible` (movies first), creates waiting jobs (like the batch) and
  names `skipped` (open jobs, plus a fixed missing disc image "Harbor Office Lindholm S02" with 4 episodes and an
  identical file), `night_window` from the settings and `message_code enqueue_result` (or `enqueue_dry_run`).
- `GET /jobs/overview`: numbers from the mock's jobs, speed 2.8 (2 measured), next start and end; night window and
  limits from `GET /settings` of the demo server (it keeps them in memory).
- --without-maintain: `GET /me` without `maintain`, `POST /jobs`, `enqueue` and `DELETE` 403.
- --without-manage: `GET /me` without `manage`, `GET/PATCH /settings` 403.
- --without-tmdb: `/settings` without `tmdb_key_set`, PATCH with `tmdb_key` 400, like a server before session 65 (task
  Engine 43; the demo server knows the setting since submodule 26959f1).
- --converted: the converted variant exists from the start.
- Unavailable titles (server sessions 20/21, `available_reason`): `POST /mock/gone` with
  `{"title_id": "tit-2001", "reason": "disc_image_missing"}` (also `being_copied`, `source_unreachable`) makes the file
  disappear: title list and episodes with `available: false` and the reason, `GET /titles?available=false|true`
  filters (with `total`), the detail page has no reachable location, negotiation rejects every variant with
  `source_offline` (suggestion `check_source`) and the stream answers `404` with `detail_code file_missing` (counts
  `stream_404`). With `"stream_only": true` only the file is missing (list and negotiation do not know yet, like between
  two ingests). `POST /mock/back` (`{"title_id": ...}`, without: all) brings it back; id, progress and watchlist stay
  because the demo server keeps them. `GET /mock/status` shows the vanished titles and the 404s per file.
- Damaged files (server 2.1.0): `POST /mock/damaged` with `{"title_id": "tit-2001", "damage": [{"from": 60, "to": 95, "bytes": 1000}]}`
  (or `?title=tit-2001`) marks the title in the list (`damaged`), its first variant (`integrity`) and `GET /titles?damaged=true`; the overview then
  names `integrity` (812 of 1540 checked). `/mock/reset` clears it.
- Failed jobs (task Engine 11, item 2): `POST /mock/failed` adds four foreign ones: job-90 `error` with
  `result_inconsistent` and details of the self-check, job-91 `space_low`, job-92 `dvd_unreadable`, job-93 `canceled`.
  `POST /jobs/{id}/retry` (permission maintain; --without-maintain 403) creates a new waiting job after `error` or
  `canceled` (201, `Location`); if one is already open, that one comes back (200); otherwise 409
  `job_not_retryable`. The old one stays as it is.
- Thumbnails (server session 22): `POST /mock/without-poster` with `{"title_id": "tit-2003"}` takes the poster away from
  the title (list and detail without a path, `GET /titles/{id}/images/poster` 404) and shows a waiting job
  `thumbnail`; `POST /mock/thumbnail` then delivers the image (the demo server's poster stands in for it), names the
  path and reports the job done. `GET /mock/status` counts the image requests (`preview.requests`).
- Converter without ffmpeg (server session 33): --without-ffmpeg or `POST /mock/without-ffmpeg` (`{"on": false}`
  switches it off). Then `GET /jobs/overview` names the converter "converter-pi" with `kinds: []` and
  `missing: ["ffmpeg"]`, and `GET /health` reports `status: limited` with the reason `converter_without_tool`.
  Otherwise the overview names no converter (like a server before session 33).
- `POST /mock/reset[?hold=1]` (without sign-in): forget jobs and conversion (for UI tests one after another); with
  hold=1 new jobs stay at space 2; `POST /mock/finish`: open jobs of the mock done at once.
  Set MOCK_IMAGES=1 to log every poster request.

Usage:
    scripts/demo-server.sh --background
    scripts/convert-mock.py [--port 8795] [--target http://127.0.0.1:8799] [--step 3] [--night-window]
    App: -server http://127.0.0.1:8795 -server-token demo

Keeps nothing on disk.
"""
import argparse
import copy
import datetime
import http.client
import json
import os
import re
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
DVD_FILE = "dat-2005"
CONVERTED_FILE = "dat-9005"
JOBS = []           # own: {"id", "title_id", "file_id", "created", "canceled", "finish_now"}
STATE = {"transcoded": False, "next": 3}
# Fixed ids of the foreign and failed jobs: new jobs of the mock never get them (a long-running mock otherwise reached
# job-92 and hid the fixed failed one, app session check Engine 23)
FIXED = {"job-1", "job-2", "job-90", "job-91", "job-92", "job-93"}
GONE = {}           # unavailable titles: title_id -> {"reason", "files"} (POST /mock/gone, /mock/back)
DAMAGED = {}        # damaged files: title_id -> places [{from, to, bytes}] (POST /mock/damaged; empty body: none)
RETRIED = []        # ids that POST /jobs/{id}/retry created anew
PREVIEW = {}        # poster fallback: title_id -> {"state": "without"|"present", "since", "requests"} (/mock/without-poster, /mock/thumbnail)
STREAM_404 = {}     # file_id -> number of stream requests that got 404 file_missing
DURATION = 5738.0
TARGET_VIDEO = {"container": "mkv", "video": "h264"}


def new_id():
    """Next free id for a job of the mock (call under LOCK)"""
    while "job-%d" % STATE["next"] in FIXED:
        STATE["next"] += 1
    k = "job-%d" % STATE["next"]
    STATE["next"] += 1
    return k


def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def job_state(a, now):
    """Job in the server's form at the time now"""
    if a.get("episode"):
        o = {"id": a["id"], "kind": "convert_video", "title_id": a["title_id"], "file_id": a["file_id"],
             "target": dict(TARGET_VIDEO), "created_at": iso(a["created"]), "progress": 0}
        if a.get("canceled"):
            o.update(status="canceled", message="Canceled", ended_at=iso(a["canceled"]))
        elif a.get("finish_now"):
            o.update(status="done", progress=1, message="Done", result_file_id="dat-u-" + a["title_id"])
        else:
            o.update(status="waiting", space=a["space"], message="Waiting for a converter")
        return o
    s = ARGS.step
    t = now - a["created"]
    o = {"id": a["id"], "kind": "convert_video", "title_id": a["title_id"], "file_id": a["file_id"],
         "target": dict(TARGET_VIDEO),
         "parameter": {"crf": 18, "dvd_title": 1, "duration": DURATION, "aspect_ratio": "16:9", "image": "interlaced"},
         "created_at": iso(a["created"]), "progress": 0}
    night = 2 if ARGS.night_window else 0
    running_from = 2 * s + night * s
    done_from = running_from + 3 * s
    if a.get("canceled"):
        o.update(status="canceled", message="Canceled", ended_at=iso(a["canceled"]))
    elif a.get("finish_now") or (not ARGS.hold and t >= done_from):
        o.update(status="done", progress=1, message="Done", result_file_id=CONVERTED_FILE, editor="converter-mock",
                 started_at=iso(a["created"] + running_from), ended_at=iso(a["created"] + done_from))
        STATE["transcoded"] = True
    elif ARGS.hold or t < s:
        o.update(status="waiting", space=2, message="Waiting for a converter")
    elif t < running_from:
        o.update(status="waiting", space=1, message="Waiting for a converter")
        if night:
            o.update(message="Waiting for the night window (23:00 to 06:30)", message_code="waiting_on_night_window",
                     message_values={"from": "23:00", "to": "06:30"})
    else:
        f = (t - running_from) / (3 * s)
        o.update(status="running", progress=round(f, 4), remaining_time=int(round((1 - f) * 2400)), editor="converter-mock",
                 started_at=iso(a["created"] + running_from),
                 message="Section %d of 20, progressive despite the flag (idet: 0 fields, 1499 frames)" % (1 + int(f * 20)))
    return o


def foreign(now):
    """Foreign jobs: one done, one running (the one ahead of the mock's own in the queue)"""
    start = STATE.setdefault("start", now)
    f = min(0.99, 0.4 + (now - start) / 600)
    return [
        {"id": "job-2", "kind": "convert_video", "title_id": "tit-2008", "file_id": "dat-2008", "status": "running",
         "target": dict(TARGET_VIDEO), "progress": round(f, 4), "remaining_time": int((1 - f) * 3000),
         "message": "Section 9 of 18", "created_at": iso(start - 3600), "started_at": iso(start - 1800),
         "editor": "Converter-Pi"},
        {"id": "job-1", "kind": "convert_audio", "title_id": "tit-2002", "file_id": "dat-2002", "status": "done",
         "target": {"container": "mkv", "audio": "eac3"}, "progress": 1, "message": "Done", "created_at": iso(start - 86400),
         "ended_at": iso(start - 85000), "result_file_id": "dat-2902", "editor": "Converter4"},
    ]


def failed(now):
    """Foreign failed or canceled jobs (POST /mock/failed), as the server reports them"""
    if not STATE.get("error"):
        return []
    start = STATE.setdefault("start", now)
    v = dict(TARGET_VIDEO)
    findings = ["Audio 1: gap of 0.12 s at seam 3", "Duration 5730.2 s instead of 5738.0 s", "Video: duplicate timestamp at 2440.04 s"]
    return [
        {"id": "job-90", "kind": "convert_video", "title_id": "tit-2006", "file_id": "dat-2006", "status": "error", "target": v,
         "progress": 1, "message": "Self-check of the result: 3 findings: " + "; ".join(findings),
         "message_code": "result_inconsistent",
         "message_values": {"count": 3, "findings": findings, "details": [
             {"kind": "gap", "seam": 3, "track": "audio 1", "time": 1234.5, "value": 0.12, "expected": 0, "text": findings[0]},
             {"kind": "duration", "value": 5730.2, "expected": 5738.0, "text": findings[1]},
             {"kind": "duplicate", "track": "Video", "time": 2440.04, "text": findings[2]}]},
         "created_at": iso(start - 7200), "started_at": iso(start - 7000), "ended_at": iso(start - 4000), "editor": "Converter-Pi"},
        {"id": "job-91", "kind": "convert_video", "title_id": "tit-2007", "file_id": "dat-2007", "status": "error", "target": v,
         "message": "Space low in /mnt/movies: 3 GB free, at least 12 GB", "message_code": "space_low",
         "message_values": {"folder": "/mnt/movies", "free_gb": 3, "at_least_gb": 12},
         "created_at": iso(start - 9000), "ended_at": iso(start - 8900)},
        {"id": "job-92", "kind": "convert_video", "title_id": "tit-2003", "file_id": "dat-2003", "status": "error", "target": v,
         "message": "DVD not readable: VIDEO_TS.IFO damaged", "message_code": "dvd_unreadable",
         "message_values": {"reason": "VIDEO_TS.IFO damaged"}, "created_at": iso(start - 10000), "ended_at": iso(start - 9990)},
        {"id": "job-93", "kind": "convert_audio", "title_id": "tit-2004", "file_id": "dat-2004", "status": "canceled",
         "target": {"container": "mkv", "audio": "eac3"}, "message": "Canceled", "created_at": iso(start - 12000),
         "ended_at": iso(start - 11000)},
    ]


def job_list(now):
    with LOCK:
        own = [job_state(a, now) for a in JOBS]
    return sorted(own, key=lambda a: a["created_at"], reverse=True) + preview_jobs() + foreign(now) + failed(now)


def preview_jobs():
    """One thumbnail job per title in PREVIEW: waiting as long as there is no image, done afterwards"""
    jobs = []
    for i, (tid, v) in enumerate(sorted(PREVIEW.items())):
        o = {"id": "job-%d" % (95 + i), "kind": "thumbnail", "title_id": tid, "created_at": iso(v["created"]),
             "parameter": {"second": "574", "width": "600"}}
        if v["state"] == "present":
            o.update(status="done", progress=1, message="Thumbnail 600x338", editor="converter-mock",
                     started_at=iso(v["since"] - 4), ended_at=iso(v["since"]))
        else:
            o.update(status="waiting", progress=0, space=1, message="Waiting for a converter")
        jobs.append(o)
    return jobs


def dvd_variant(f):
    """Variant of the demo server as a DVD image with MPEG-2"""
    d = copy.deepcopy(f)
    d.update(kind="iso", label="DVD", size=4613734400)
    t = d["tech"]
    t.update(container="iso", duration=DURATION, bitrate=6400000, chapter_count=10)
    t["video"] = {"codec": "mpeg2", "width": 720, "height": 576, "frame_rate": 25, "interlaced": True, "hdr": ["sdr"]}
    t["playlist"] = {"number": 1, "name": "title-1"}
    t["subtitles"] = [{"track": 3, "format": "vobsub", "language": "ger"}, {"track": 4, "format": "vobsub", "language": "eng"}]
    for o in d.get("locations", []):
        o["path"] = "DVD/The Last Ferry to Isenwerd.iso"
        o["size"] = 4613734400
    return d


def converted_variant(f):
    d = copy.deepcopy(f)
    d.update(id=CONVERTED_FILE, kind="mkv", role="conversion", origin="converter", derived_from=DVD_FILE, label="transcoded")
    d["tech"]["duration"] = DURATION - 1
    for o in d.get("locations", []):
        o["id"] = "so-9005"
        o["path"] = "DVD/.conversions/The Last Ferry to Isenwerd.title-1.h264.mkv"
    return d


class Forward(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def target(self, method, path, body=None, headers=None):
        u = urllib.parse.urlsplit(ARGS.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (headers if headers is not None else self.headers).items() if k.lower() not in HOP}
        if body is not None:
            h = {k: v for k, v in h.items() if k.lower() != "content-length"}
            h["Content-Length"] = str(len(body))
        c.request(method, path, body=body, headers=h)
        return c, c.getresponse()

    def respond(self, status, data=b"", content_type="application/json"):
        self.send_response(status)
        if data or status != 204:
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def json(self, status, o):
        self.respond(status, json.dumps(o, ensure_ascii=False).encode())

    def problem(self, status, code, detail, detail_code=None, values=None):
        o = {"type": "about:blank", "title": code, "status": status, "code": code, "detail": detail}
        if detail_code:
            o.update(detail_code=detail_code, detail_values=values or {})
        self.respond(status, json.dumps(o, ensure_ascii=False).encode(), "application/problem+json")

    def missing_permission(self, permission):
        return self.problem(403, "permission_missing", "The token lacks the permission %s." % permission,
                            "permission_missing", {"permission": permission})

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def pass_through(self, path=None, body=None):
        if body is None:
            body = self.body() or None
        c, r = self.target(self.command, path or self.path, body)
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() not in HOP:
                self.send_header(k, v)
        content_length = r.getheader("Content-Length")
        if content_length is None:
            self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            while True:
                chunk = r.read(256 * 1024)
                if not chunk:
                    break
                if content_length is None:
                    self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
                else:
                    self.wfile.write(chunk)
            if content_length is None:
                self.wfile.write(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            c.close()

    def send_file(self, path):
        """Local file with range (one span), the way the server streams it"""
        size = os.path.getsize(path)
        first, last = 0, size - 1
        m = re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", "") or "")
        if m and (m.group(1) or m.group(2)):
            if m.group(1):
                first = int(m.group(1))
                last = min(int(m.group(2)), size - 1) if m.group(2) else size - 1
            else:
                first = max(0, size - int(m.group(2)))
            self.send_response(206)
            self.send_header("Content-Range", "bytes %d-%d/%d" % (first, last, size))
        else:
            self.send_response(200)
        self.send_header("Content-Type", "video/x-matroska")
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(last - first + 1))
        self.end_headers()
        if self.command == "HEAD":
            return
        try:
            with open(path, "rb") as f:
                f.seek(first)
                remaining = last - first + 1
                while remaining > 0:
                    chunk = f.read(min(remaining, 256 * 1024))
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    remaining -= len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def fetch(self, method, path, body=None):
        headers = {"Authorization": self.headers.get("Authorization", ""), "Accept": "application/json"}
        if body is not None:
            headers["Content-Type"] = "application/json"
        c, r = self.target(method, path, body, headers=headers)
        d = r.read()
        c.close()
        return r.status, d, r.getheader("Content-Type") or "application/json"

    def title(self, path):
        st, d, content_type = self.fetch("GET", path)
        if st != 200:
            return self.respond(st, d, content_type)
        t = json.loads(d)
        self.rebuild_variants(t)
        self.json(200, t)

    def rebuild_variants(self, t):
        job_list(time.time())  # bring the state up to date (done -> converted)
        new = []
        for f in t.get("variants", []):
            if f.get("id") == DVD_FILE:
                new.append(dvd_variant(f))
                if STATE["transcoded"]:
                    new.append(converted_variant(f))
            else:
                new.append(f)
        t["variants"] = new

    def negotiate(self, raw):
        request = json.loads(raw or b"{}")
        w = GONE.get(request.get("title_id"))
        if w and not w.get("stream_only"):
            # Like the server (Negotiate.swift): every variant source_offline, suggestion check_source
            return self.json(200, {"title_id": request["title_id"], "offers": [],
                                   "rejected": [{"file_id": d, "reasons": [{"code": "source_offline", "text": "No location reachable",
                                                                            "text_code": "no_location"}]} for d in w["files"]],
                                   "suggestion": {"action": "check_source", "text": "Check the source",
                                                  "text_code": "suggestion_check_source"}})
        if request.get("title_id") != ARGS.dvd:
            return self.pass_through(body=raw)
        st, d, content_type = self.fetch("POST", self.path, raw)
        if st != 200:
            return self.respond(st, d, content_type)
        a = json.loads(d)
        job_list(time.time())
        video = (request.get("capabilities") or {}).get("video") or []
        orig = next((x for x in a.get("offers", []) if x.get("file_id") == DVD_FILE), None)
        offers = []
        if orig and STATE["transcoded"]:
            u = copy.deepcopy(orig)
            u.update(kind="conversion", file_id=CONVERTED_FILE, url=u["url"].replace(DVD_FILE, CONVERTED_FILE), container="mkv",
                     video_codec="h264")
            u.pop("playlist", None)
        else:
            u = None
        rejected = [x for x in a.get("rejected", []) if x.get("file_id") != DVD_FILE]
        if "mpeg2" in video and orig:
            o = copy.deepcopy(orig)
            o.update(container="iso", video_codec="mpeg2")
            offers = [o] + ([u] if u else [])
        else:
            rejected.append({"file_id": DVD_FILE, "reasons": [{"code": "video_codec", "text": "Video codec MPEG-2 not supported",
                                                               "text_code": "video_codec", "text_values": {"codec": "mpeg2"}}]})
            offers = [u] if u else []
        for i, x in enumerate(offers):
            x["rank"] = i + 1
        a.update(offers=offers, rejected=rejected, suggestion=None)
        if not offers and "h264" in video:
            a["suggestion"] = {"action": "request_conversion",
                               "text": "Have the video of %s converted to h264 (the device cannot play MPEG-2)" % DVD_FILE,
                               "text_code": "suggestion_convert_video", "text_values": {"file_id": DVD_FILE, "codec": "h264"},
                               "job": {"kind": "convert_video", "file_id": DVD_FILE, "target": dict(TARGET_VIDEO)}}
        print("MOCK negotiate %s video=%s -> %s%s" % (ARGS.dvd, ",".join(video), [x["file_id"] for x in offers],
                                                     " suggestion convert_video" if a.get("suggestion") else ""), flush=True)
        self.json(200, a)

    def create_job(self, raw):
        if ARGS.without_maintain:
            return self.missing_permission("maintain")
        e = json.loads(raw or b"{}")
        if e.get("kind") != "convert_video":
            return self.problem(400, "invalid_request", "The mock only knows convert_video.")
        if "only_seconds" in (e.get("parameter") or {}):
            print("MOCK ERROR: job with only_seconds", flush=True)
        file_id = e.get("file_id") or (DVD_FILE if e.get("title_id") == ARGS.dvd else None)
        if file_id != DVD_FILE:
            return self.problem(400, "invalid_request", "convert_video exists only for DVD titles in a disc image",
                                "convert_video_only_dvd", {})
        now = time.time()
        with LOCK:
            open_jobs = [a for a in JOBS if not a.get("episode") and job_state(a, now)["status"] in ("waiting", "running")]
            if open_jobs:
                return self.json(200, job_state(open_jobs[0], now))
            if STATE["transcoded"]:
                return self.problem(400, "invalid_request", "The video is already h264", "video_already", {"codec": "h264"})
            a = {"id": new_id(), "title_id": ARGS.dvd, "file_id": DVD_FILE, "created": now}
            JOBS.append(a)
            o = job_state(a, now)
        print("MOCK job created %s" % a["id"], flush=True)
        self.json(201, o)

    def retry(self, job_id):
        if ARGS.without_maintain:
            return self.missing_permission("maintain")
        now = time.time()
        old = next((x for x in job_list(now) if x["id"] == job_id), None)
        if old is None:
            return self.problem(404, "not_found", "Job %s does not exist." % job_id)
        if old["status"] not in ("error", "canceled"):
            return self.problem(409, "job_not_retryable", "%s is %s; retry only works after error or canceled." % (job_id, old["status"]),
                                "job_not_retryable", {"job_id": job_id, "status": old["status"]})
        with LOCK:
            open_jobs = [a for a in JOBS if a["title_id"] == old.get("title_id") and job_state(a, now)["status"] in ("waiting", "running")]
            if open_jobs:
                return self.json(200, job_state(open_jobs[0], now))
            a = {"id": new_id(), "title_id": old.get("title_id"), "file_id": old.get("file_id"), "created": now,
                 "episode": old.get("title_id") != ARGS.dvd, "space": 2, "retried_from": job_id}
            JOBS.append(a)
            o = job_state(a, now)
        RETRIED.append(job_id)
        print("MOCK job retried %s -> %s" % (job_id, a["id"]), flush=True)
        self.send_response(201)
        d = json.dumps(o, ensure_ascii=False).encode()
        self.send_header("Content-Type", "application/json")
        self.send_header("Location", "/api/v2/jobs/" + a["id"])
        self.send_header("Content-Length", str(len(d)))
        self.end_headers()
        self.wfile.write(d)

    def episode_dvds(self):
        """Episodes of the DVD season (from the demo server, fetched once): list of title summaries"""
        if "episodes" not in STATE:
            st, d, _ = self.fetch("GET", "/api/v2/series/%s/episodes?limit=500" % urllib.parse.quote(ARGS.dvd_series))
            everything = json.loads(d)["items"] if st == 200 else []
            STATE["episodes"] = [f for f in everything if (f.get("series") or {}).get("season") == ARGS.dvd_season]
        return STATE["episodes"]

    def conversion(self, tid, now):
        """Conversion state of a title like on the server (possible, waiting, running, done) or None (no DVD)"""
        if tid == ARGS.dvd:
            if STATE["transcoded"]:
                return "done"
            with LOCK:
                st = [job_state(a, now)["status"] for a in JOBS if not a.get("episode")]
            return "running" if "running" in st else "waiting" if "waiting" in st else "done" if STATE["transcoded"] else "possible"
        if tid in {f["id"] for f in self.episode_dvds()}:
            with LOCK:
                st = [job_state(a, now)["status"] for a in JOBS if a.get("episode") and a["title_id"] == tid]
            return "done" if "done" in st else "waiting" if "waiting" in st else "possible"
        return None

    def mark(self, items):
        now = time.time()
        for e in items:
            u = self.conversion(e.get("id"), now)
            if u:
                e["conversion"] = u
            v = PREVIEW.get(e.get("id"))
            if v:
                e["poster"] = "/api/v2/titles/%s/images/poster" % e["id"] if v["state"] == "present" else None
            if e.get("id") in DAMAGED:
                e["damaged"] = True
            w = GONE.get(e.get("id"))
            if w and not w.get("stream_only"):
                e["available"] = False
                e["available_reason"] = w["reason"]
        return items

    def all_titles(self):
        """All titles of the demo server (summary form), page by page"""
        after, everything = None, []
        for _ in range(20):
            st, d, _ = self.fetch("GET", "/api/v2/titles?limit=500" + ("&after=" + urllib.parse.quote(after) if after else ""))
            if st != 200:
                break
            o = json.loads(d)
            everything += o["items"]
            if not o.get("next") or not o["items"]:
                break
            after = o["next"]
        return everything

    def gone(self, raw, back):
        e = json.loads(raw or b"{}")
        tid = e.get("title_id")
        if back:
            with LOCK:
                for t in ([tid] if tid else list(GONE)):
                    GONE.pop(t, None)
            print("MOCK back: %s" % (tid or "all"), flush=True)
            return self.json(200, {"gone": sorted(GONE)})
        reason = e.get("reason", "disc_image_missing")
        if not tid or reason not in ("disc_image_missing", "being_copied", "source_unreachable"):
            return self.problem(400, "invalid_request", "title_id and reason (disc_image_missing, being_copied, source_unreachable)")
        c, r = self.target("GET", "/api/v2/titles/" + urllib.parse.quote(tid), None,
                           headers={"Authorization": "Bearer " + ARGS.token, "Accept": "application/json"})
        d = r.read()
        c.close()
        if r.status != 200:
            return self.respond(r.status, d)
        files = [f["id"] for f in json.loads(d).get("variants", [])]
        with LOCK:
            GONE[tid] = {"reason": reason, "files": files, "stream_only": bool(e.get("stream_only"))}
        print("MOCK gone: %s (%s, %s)" % (tid, reason, ", ".join(files)), flush=True)
        return self.json(200, {"gone": sorted(GONE), "files": files})

    def gone_file(self, path):
        m = re.search(r"/api/v2/files/([^/]+)/stream", path)
        if not m:
            return None
        d = urllib.parse.unquote(m.group(1))
        return d if any(d in w["files"] for w in GONE.values()) else None

    def title_list(self):
        """GET /titles: with conversion= filtered from the DVD title and the episode DVDs, otherwise passed on and marked"""
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        if "damaged" in q:
            wanted = q["damaged"][0] == "true"
            hits = [e for e in self.mark(self.all_titles()) if e.get("damaged", False) == wanted]
            return self.json(200, {"items": hits, "next": None, "total": len(hits)})
        if "available" in q and "conversion" not in q:
            # The demo server has everything available; the mock filters itself
            wanted = q["available"][0] == "true"
            everything = self.mark(self.all_titles())
            hits = [e for e in everything if e.get("available", True) == wanted]
            limit = int(q.get("limit", ["50"])[0])
            print("MOCK titles available=%s: %d" % (q["available"][0], len(hits)), flush=True)
            return self.json(200, {"items": hits[:limit], "next": None, "total": len(hits)})
        if "conversion" not in q:
            st, d, content_type = self.fetch("GET", self.path)
            if st != 200:
                return self.respond(st, d, content_type)
            o = json.loads(d)
            self.mark(o.get("items", []))
            return self.json(200, o)
        wanted = set(",".join(q["conversion"]).split(","))
        if "dvd_summary" not in STATE:
            # Summary form of the DVD title from the demo server's list (the detail page has another form)
            after, summary = None, None
            for _ in range(20):
                st, d, _ = self.fetch("GET", "/api/v2/titles?limit=500" + ("&after=" + urllib.parse.quote(after) if after else ""))
                if st != 200:
                    break
                o = json.loads(d)
                summary = next((e for e in o["items"] if e["id"] == ARGS.dvd), None)
                if summary or not o.get("next") or not o["items"]:
                    break
                after = o["next"]
            STATE["dvd_summary"] = summary
        candidates = [copy.deepcopy(STATE["dvd_summary"])] if STATE["dvd_summary"] else []
        candidates += copy.deepcopy(self.episode_dvds())
        hits = [e for e in self.mark(candidates) if e.get("conversion") in wanted]
        limit = int(q.get("limit", ["50"])[0])
        print("MOCK titles conversion=%s: %d" % (",".join(sorted(wanted)), len(hits)), flush=True)
        return self.json(200, {"items": hits[:limit], "next": None, "total": len(hits)})

    def batch(self, raw):
        if ARGS.without_maintain:
            return self.missing_permission("maintain")
        try:
            e = json.loads(raw or b"{}")
        except ValueError:
            return self.problem(400, "invalid_request", "The body is not JSON.")
        if e.get("kind") != "convert_video":
            return self.problem(400, "invalid_request", "The mock only knows convert_video.")
        ids, series, season = e.get("title_ids"), e.get("series_id"), e.get("season")
        if season is not None and not series:
            return self.problem(400, "invalid_request", "season without series_id", "season_without_series", {})
        if bool(ids) == bool(series):
            return self.problem(400, "invalid_request", "exactly one of title_ids and series_id", "batch_title_or_series", {})
        if series:
            st, d, _ = self.fetch("GET", "/api/v2/series/%s/episodes?limit=500" % urllib.parse.quote(series))
            if st == 404:
                return self.problem(404, "not_found", "Series %s does not exist" % series, "series_unknown", {"series_id": series})
            episodes = json.loads(d)["items"] if st == 200 else []
            ids = [f["id"] for f in episodes if season is None or (f.get("series") or {}).get("season") == season]
        dvds = {f["id"] for f in self.episode_dvds()}
        now = time.time()
        items, rejected, new = [], [], 0
        with LOCK:
            for tid in ids:
                if tid not in dvds:
                    rejected.append({"title_id": tid, "reason": "convert_video exists only for DVD titles in a disc image",
                                     "reason_code": "convert_video_only_dvd", "reason_values": {}})
                    continue
                open_job = next((a for a in JOBS if a.get("episode") and a["title_id"] == tid
                                 and job_state(a, now)["status"] in ("waiting", "running", "done")), None)
                if open_job and job_state(open_job, now)["status"] == "done":
                    rejected.append({"title_id": tid, "reason": "A converted variant already exists",
                                     "reason_code": "already_converted", "reason_values": {}})
                    continue
                if open_job is None:
                    space = 3 + sum(1 for a in JOBS if a.get("episode") and job_state(a, now)["status"] == "waiting")
                    open_job = {"id": new_id(), "title_id": tid, "file_id": "dat-dvd-" + tid,
                                "created": now, "episode": True, "space": space}
                    JOBS.append(open_job)
                    new += 1
                items.append(job_state(open_job, now))
        print("MOCK batch %s: new %d, %d items, %d rejected" % (series or "title_ids", new, len(items), len(rejected)),
              flush=True)
        self.json(201 if new else 200, {"items": items, "new": new, "rejected": rejected})

    def settings_without_tmdb(self):
        """--without-tmdb: like a server before session 65: `tmdb_key_set` is missing in the answer, PATCH with
        `tmdb_key` is 400 (unknown field). The rest goes to the demo server."""
        body = self.body() if self.command == "PATCH" else None
        if body and "tmdb_key" in json.loads(body or b"{}"):
            return self.problem(400, "invalid_request", "Unknown field tmdb_key.")
        st, d, content_type = self.fetch(self.command, "/api/v2/settings", body or None)
        if st != 200:
            return self.respond(st, d, content_type)
        e = json.loads(d)
        e.pop("tmdb_key_set", None)
        (e.get("origin") or {}).pop("tmdb_key", None)
        return self.json(200, e)

    def settings(self):
        st, d, _ = self.fetch("GET", "/api/v2/settings")
        return json.loads(d) if st == 200 else {}

    def enqueue(self, raw):
        if ARGS.without_maintain:
            return self.missing_permission("maintain")
        try:
            e = json.loads(raw or b"{}")
        except ValueError:
            return self.problem(400, "invalid_request", "The body is not JSON.")
        q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        probe = bool(e.get("probe")) or q.get("probe", ["0"])[0] in ("1", "true")
        cap = int(e.get("cap") or 100)
        if not 1 <= cap <= 500:
            return self.problem(400, "invalid_request", "cap 1 to 500")
        now = time.time()
        candidates = []
        if self.conversion(ARGS.dvd, now) == "possible":
            candidates.append({"title_id": ARGS.dvd, "title": (STATE.get("dvd_summary") or {}).get("title", "DVD"), "duration": DURATION})
        skipped = []
        for f in self.episode_dvds():
            u = self.conversion(f["id"], now)
            s_ = f.get("series") or {}
            if u == "possible":
                candidates.append({"title_id": f["id"], "title": f["title"], "series_id": ARGS.dvd_series, "season": s_.get("season"),
                                   "episode": s_.get("episode"), "duration": 2700.0})
            elif u in ("waiting", "running"):
                with LOCK:
                    a = next((x for x in JOBS if x.get("episode") and x["title_id"] == f["id"]), None)
                job_id = a["id"] if a else "-"
                skipped.append({"title_id": f["id"], "reason": "Job %s is open (%s)" % (job_id, u),
                                "reason_code": "skipped_job_open", "reason_values": {"job_id": job_id, "status": u}})
        skipped += [
            {"source_id": "qu-demo", "path": "Harbor Office Lindholm S02E01-E04.iso", "episodes": 4,
             "reason": "Disc image missing, only the sidecar is there (moved or deleted)", "reason_code": "skipped_disc_image_missing",
             "reason_values": {}},
            {"source_id": "src-archive", "path": "archive/The Last Ferry.iso",
             "reason": "Same file as The Last Ferry.iso (%s), counted there" % ARGS.dvd,
             "reason_code": "skipped_same_file", "reason_values": {"path": "The Last Ferry.iso", "title_id": ARGS.dvd}},
        ]
        possible = len(candidates)
        chosen = candidates[:cap]
        new = 0
        if not probe:
            with LOCK:
                space = 3 + sum(1 for a in JOBS if job_state(a, now)["status"] == "waiting")
                for k in chosen:
                    a = {"id": new_id(), "title_id": k["title_id"], "file_id": "dat-dvd-" + k["title_id"],
                         "created": now, "episode": True, "space": space}
                    if k["title_id"] == ARGS.dvd:
                        # like POST /jobs: goes through the queue (with hold it stays at space 2)
                        a = {"id": a["id"], "title_id": ARGS.dvd, "file_id": DVD_FILE, "created": now}
                    JOBS.append(a)
                    k["job_id"], k["space"] = a["id"], space
                    space += 1
                    new += 1
        else:
            new = len(chosen)
        movies = sum(1 for k in chosen if "series_id" not in k)
        episodes = len(chosen) - movies
        duration = sum(k["duration"] for k in chosen)
        hours = int(round(duration / 3600))
        remaining = possible - len(chosen) if probe else possible - new
        values = {"new": new, "movies": movies, "episodes": episodes, "hours": hours, "remaining": remaining}
        if probe:
            message = "%d convert_video jobs would be created (%d movies, %d episodes, %d h of film), %d DVD titles would remain" % (
                new, movies, episodes, hours, remaining)
        else:
            message = "%d convert_video jobs created (%d movies, %d episodes, %d h of film), %d DVD titles remain" % (
                new, movies, episodes, hours, remaining)
        o = {"probe": probe, "possible": possible, "new": new, "remaining": remaining, "movies": movies, "episodes": episodes,
             "duration": duration, "title": chosen, "rejected": [], "skipped": skipped, "message": message,
             "message_code": "enqueue_dry_run" if probe else "enqueue_result", "message_values": values}
        window = self.settings().get("conversion_night_window")
        if window:
            o["night_window"], o["night_window_open"] = window, False
        print("MOCK enqueue probe=%s: possible %d, new %d" % (probe, possible, new), flush=True)
        self.json(201 if new and not probe else 200, o)

    def overview(self):
        now = time.time()
        jobs = job_list(now)
        count, video = {}, {}
        for a in jobs:
            count[a["status"]] = count.get(a["status"], 0) + 1
            if a["kind"] == "convert_video":
                video[a["status"]] = video.get(a["status"], 0) + 1
        open_jobs = [a for a in jobs if a["kind"] == "convert_video" and a["status"] in ("waiting", "running")]
        film = sum(DURATION if a["title_id"] in (ARGS.dvd, "tit-2008") else 2700.0 for a in open_jobs)
        e = self.settings()
        o = {"count": count, "video": video, "started_today": 1, "movie_seconds": film, "measured": 2, "speed": 2.8,
             "remaining_time": round(film / 2.8), "used": 3123468628, "used_video": 3123468628, "space_estimated": int(film * 950000),
             "free": [{"source_id": "qu-demo", "free": 1200000000000}]}
        if e.get("conversion_night_window"):
            o["night_window"], o["night_window_open"] = e["conversion_night_window"], False
        per_day = e.get("conversion_per_day")
        if per_day:
            o["per_day"] = per_day
        if e.get("conversion_concurrent"):
            o["concurrent"] = e["conversion_concurrent"]
        if video.get("waiting"):
            o["next_start"] = iso(now + 3600)
            o["eta"] = iso(now + 3600 + film / 2.8)
            if e.get("conversion_night_window"):
                o["waiting_on"] = "night_window"
        # Server session 22: start of the longest running one, end of the next one (smallest remaining_time)
        running = [a for a in open_jobs if a["status"] == "running"]
        since = [a["started_at"] for a in running if a.get("started_at")]
        rest = [a["remaining_time"] for a in running if a.get("remaining_time") is not None]
        if since:
            o["running_since"] = min(since)
        if rest:
            o["next_done"] = iso(now + min(rest))
        w, la, fe = video.get("waiting", 0), video.get("running", 0), video.get("done", 0)
        st = int(round(film / 3600))
        o.update(message="%d waiting (%d h of film), %d running, %d done; at 2.8x real time %d h of compute time" % (
                     w, st, la, fe, round(film / 2.8 / 3600)),
                 message_code="jobs_overview_time",
                 message_values={"waiting": w, "running": la, "done": fe, "hours": st, "speed": 2.8,
                                 "compute_hours": int(round(film / 2.8 / 3600))})
        if DAMAGED:
            o["integrity"] = {"checked": 812, "total": 1540, "damaged": len(DAMAGED), "automatic": True}
        if STATE.get("without_ffmpeg"):
            o["converter"] = [{"name": "converter-pi", "converter": {"name": "cinevia-converter", "version": "0.3.0"},
                               "last": iso(now - 40), "kinds": [], "missing": ["ffmpeg"]}]
        self.json(200, o)

    def handle_request(self):
        path = urllib.parse.urlsplit(self.path).path
        if path == "/mock/reset" and self.command == "POST":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            with LOCK:
                JOBS.clear()
                GONE.clear()
                RETRIED.clear()
                PREVIEW.clear()
                STATE["error"] = False
                STREAM_404.clear()
                DAMAGED.clear()
                STATE["transcoded"] = ARGS.converted
                STATE["without_ffmpeg"] = ARGS.without_ffmpeg
                ARGS.hold = q.get("hold", ["0"])[0] == "1" or ARGS.hold_at_start
            print("MOCK reset", flush=True)
            return self.json(200, {"reset": True})
        if path == "/mock/damaged" and self.command == "POST":
            e = json.loads(self.body() or b"{}")
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            tid = e.get("title_id") or q.get("title", ["tit-2001"])[0]
            DAMAGED[tid] = e.get("damage", [{"from": 2741, "to": 3318, "bytes": 3400000000}])
            print("MOCK damaged: %s" % tid, flush=True)
            return self.json(200, {"damaged": sorted(DAMAGED)})
        m = re.fullmatch(r"/api/v2/titles/([^/]+)", path)
        if m and m.group(1) in DAMAGED and self.command == "GET":
            st, dd, content_type = self.fetch("GET", self.path)
            if st != 200:
                return self.respond(st, dd, content_type)
            t = json.loads(dd)
            places = DAMAGED[m.group(1)]
            for f in t.get("variants", [])[:1]:
                f["integrity"] = {"state": "damaged", "checked_at": "2026-12-25T11:00:00Z",
                                  "lost_bytes": sum(p["bytes"] for p in places), "damage": places}
            return self.json(200, t)
        if path in ("/mock/gone", "/mock/back") and self.command == "POST":
            return self.gone(self.body(), path.endswith("/back"))
        if path == "/mock/status" and self.command == "GET":
            return self.json(200, {"gone": GONE, "stream_404": STREAM_404, "retried": RETRIED, "preview": PREVIEW})
        if path in ("/mock/without-poster", "/mock/thumbnail") and self.command == "POST":
            tid = json.loads(self.body() or b"{}").get("title_id", "tit-2003")
            with LOCK:
                v = PREVIEW.setdefault(tid, {"created": time.time(), "requests": 0})
                v["state"] = "present" if path.endswith("thumbnail") else "without"
                v["since"] = time.time()
            print("MOCK %s %s" % (tid, v["state"]), flush=True)
            return self.json(200, {"title_id": tid, "state": v["state"]})
        m = re.fullmatch(r"/api/v2/titles/([^/]+)/images/poster", path)
        if m and os.environ.get("MOCK_IMAGES"):
            print("MOCK image %s %s" % (self.path, "preview" if m.group(1) in PREVIEW else "through"), flush=True)
        if m and m.group(1) in PREVIEW and self.command == "GET":
            v = PREVIEW[m.group(1)]
            v["requests"] += 1
            if v["state"] != "present":
                return self.problem(404, "not_found", "No poster for %s." % m.group(1))
            # The image itself: the demo server's poster stands in for the thumbnail
            st, d, content_type = self.fetch("GET", self.path)
            return self.respond(st, d, content_type)
        m = re.fullmatch(r"/api/v2/titles/([^/]+)", path)
        if m and m.group(1) in PREVIEW and m.group(1) not in GONE and m.group(1) != ARGS.dvd and self.command == "GET":
            st, dd, content_type = self.fetch("GET", self.path)
            if st != 200:
                return self.respond(st, dd, content_type)
            t = json.loads(dd)
            t.setdefault("images", {})["poster"] = ("/api/v2/titles/%s/images/poster" % m.group(1)) \
                if PREVIEW[m.group(1)]["state"] == "present" else None
            return self.json(200, t)
        d = self.gone_file(path)
        if d:
            STREAM_404[d] = STREAM_404.get(d, 0) + 1
            print("MOCK stream 404 %s (%d.)" % (d, STREAM_404[d]), flush=True)
            return self.problem(404, "not_found", "File %s is missing (moved or deleted); its sidecar is still there." % d,
                                "file_missing", {"file_id": d})
        m = re.fullmatch(r"/api/v2/titles/([^/]+)", path)
        if m and m.group(1) in GONE and not GONE[m.group(1)].get("stream_only") and self.command == "GET":
            st, dd, content_type = self.fetch("GET", self.path)
            if st != 200:
                return self.respond(st, dd, content_type)
            t = json.loads(dd)
            if GONE[m.group(1)]["reason"] != "being_copied":
                for f in t.get("variants", []):
                    for o in f.get("locations", []):
                        o["reachable"] = False
            return self.json(200, t)
        if path == "/mock/failed" and self.command == "POST":
            STATE["error"] = True
            return self.json(200, {"failed": [a["id"] for a in failed(time.time())]})
        m = re.fullmatch(r"/api/v2/jobs/([^/]+)/retry", path)
        if m and self.command == "POST":
            self.body()
            return self.retry(urllib.parse.unquote(m.group(1)))
        if path == "/mock/without-ffmpeg" and self.command == "POST":
            k = json.loads(self.body() or b"{}")
            STATE["without_ffmpeg"] = bool(k.get("on", True))
            print("MOCK without ffmpeg: %s" % STATE["without_ffmpeg"], flush=True)
            return self.json(200, {"without_ffmpeg": STATE["without_ffmpeg"]})
        if path == "/api/v2/health" and self.command == "GET" and STATE.get("without_ffmpeg"):
            st, d, content_type = self.fetch("GET", self.path)
            if st != 200:
                return self.respond(st, d, content_type)
            o = json.loads(d)
            o["status"] = "limited"
            o["reasons"] = [g for g in o.get("reasons", []) if g != "converter_without_tool"] + ["converter_without_tool"]
            return self.json(200, o)
        if path == "/mock/finish" and self.command == "POST":
            with LOCK:
                for a in JOBS:
                    a["finish_now"] = True
            return self.json(200, {"done": True})
        if path == "/api/v2/me" and self.command == "GET" and (ARGS.without_maintain or ARGS.without_manage):
            st, d, content_type = self.fetch("GET", self.path)
            if st == 200:
                o = json.loads(d)
                drop = ({"maintain"} if ARGS.without_maintain else set()) | ({"manage"} if ARGS.without_manage else set())
                o["permissions"] = [r for r in o.get("permissions", []) if r not in drop]
                return self.json(200, o)
            return self.respond(st, d, content_type)
        if path == "/api/v2/settings" and ARGS.without_manage:
            return self.missing_permission("manage")
        if path == "/api/v2/settings" and ARGS.without_tmdb and self.command in ("GET", "PATCH"):
            return self.settings_without_tmdb()
        if path == "/api/v2/jobs/enqueue" and self.command == "POST":
            return self.enqueue(self.body())
        if path == "/api/v2/jobs/overview" and self.command == "GET":
            return self.overview()
        if path == "/api/v2/titles/" + ARGS.dvd and self.command == "GET":
            return self.title(self.path)
        if path == "/api/v2/titles/%s/variants" % ARGS.dvd and self.command == "GET":
            st, d, content_type = self.fetch("GET", "/api/v2/titles/" + ARGS.dvd)
            if st != 200:
                return self.respond(st, d, content_type)
            t = json.loads(d)
            self.rebuild_variants(t)
            return self.json(200, {"items": t["variants"], "next": None})
        if path == "/api/v2/titles" and self.command == "GET":
            return self.title_list()
        if re.fullmatch(r"/api/v2/series/[^/]+/episodes", path) and self.command == "GET":
            st, d, content_type = self.fetch("GET", self.path)
            if st != 200:
                return self.respond(st, d, content_type)
            o = json.loads(d)
            self.mark(o.get("items", []))
            return self.json(200, o)
        if path == "/api/v2/jobs/batch" and self.command == "POST":
            return self.batch(self.body())
        if path == "/api/v2/playback/negotiate" and self.command == "POST":
            return self.negotiate(self.body())
        if path == "/api/v2/jobs":
            if self.command == "POST":
                return self.create_job(self.body())
            if self.command in ("GET", "HEAD"):
                q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
                jobs = job_list(time.time())
                if "kind" in q:
                    jobs = [a for a in jobs if a["kind"] in q["kind"]]
                if "status" in q:
                    jobs = [a for a in jobs if a["status"] in q["status"]]
                return self.json(200, {"items": jobs, "next": None})
        m = re.fullmatch(r"/api/v2/jobs/([^/]+)", path)
        if m:
            job_id = urllib.parse.unquote(m.group(1))
            now = time.time()
            if self.command in ("GET", "HEAD"):
                a = next((x for x in job_list(now) if x["id"] == job_id), None)
                return self.json(200, a) if a else self.problem(404, "not_found", "Job %s does not exist." % job_id)
            if self.command == "DELETE":
                if ARGS.without_maintain:
                    return self.missing_permission("maintain")
                with LOCK:
                    a = next((x for x in JOBS if x["id"] == job_id), None)
                    if a is None:
                        return self.problem(404, "not_found", "Job %s does not exist." % job_id)
                    if job_state(a, now)["status"] not in ("waiting", "running"):
                        return self.problem(409, "job_finished", "Job %s has already finished." % job_id)
                    a["canceled"] = now
                    o = job_state(a, now)
                print("MOCK job canceled %s" % job_id, flush=True)
                return self.json(200, o)
        # Media and chapters of the conversion: the demo server's file, or with --converted-file our own (for example
        # TestData/dvd_transcoded_169.mkv, 720x576 anamorphic 16:9, for the aspect ratio check)
        if ARGS.converted_file and re.search(r"/files/%s/stream" % CONVERTED_FILE, path) and self.command in ("GET", "HEAD"):
            return self.send_file(ARGS.converted_file)
        if CONVERTED_FILE in self.path:
            return self.pass_through(path=self.path.replace(CONVERTED_FILE, DVD_FILE))
        raw = self.body()
        if CONVERTED_FILE.encode() in raw:
            raw = raw.replace(CONVERTED_FILE.encode(), DVD_FILE.encode())
        return self.pass_through(body=raw or None)

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.handle_request()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8795)
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--dvd", default="tit-2005", help="title that appears as a DVD (variant dat-2005)")
    p.add_argument("--dvd-series", default="ser-n-hafenamt-lindholm", help="series whose episodes are DVDs")
    p.add_argument("--dvd-season", type=int, default=1, help="season of that series with DVDs")
    p.add_argument("--step", type=float, default=3, help="seconds per step of the queue")
    p.add_argument("--night-window", action="store_true", help="two steps waiting_on_night_window before running")
    p.add_argument("--hold", action="store_true", help="jobs of the mock stay at space 2")
    p.add_argument("--without-maintain", action="store_true", help="token without maintain (GET /me, POST/DELETE 403)")
    p.add_argument("--without-manage", action="store_true", help="token without manage (GET /me, /settings 403)")
    p.add_argument("--without-tmdb", action="store_true", help="/settings like a server before session 65 (without tmdb_key_set)")
    p.add_argument("--token", default="demo", help="token of the demo server for /mock/gone")
    p.add_argument("--without-ffmpeg", action="store_true", help="converter without ffmpeg (overview converter, /health reason)")
    p.add_argument("--converted", action="store_true", help="the converted variant exists from the start")
    p.add_argument("--converted-file", help="local MKV for the stream of the conversion (otherwise the demo server's file)")
    ARGS = p.parse_args()
    ARGS.hold_at_start = ARGS.hold
    STATE["transcoded"] = ARGS.converted
    STATE["without_ffmpeg"] = ARGS.without_ffmpeg
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Forward)
    print("Convert mock: http://127.0.0.1:%d -> %s (DVD %s)" % (ARGS.port, ARGS.target, ARGS.dvd), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
