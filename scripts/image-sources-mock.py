#!/usr/bin/env python3
"""Mock in front of the demo server: image subtitles (`format=images`), source content and "Scan now" (server 0.2.0).

The example server (submodule) does not know the extension `subtitle_images`, `GET /sources/{id}/content` and
`POST /sources/{id}/scan`. The mock emulates what the real server does from server session 26 (cc8f6a3) on and passes
everything else on to the demo server (videos with range too):

- `GET /server`: `extensions` with `subtitle_images`.
- `GET /files/{id}/subtitles` (any file): track 3 VobSub `ger` and track 4 PGS `eng` (forced), both with
  `offered: [images, raw]`; with --without-offer without `images` (like a server before 0.2.0, or disc images today).
- `GET /files/{id}/subtitles/{3|4}?format=images`: schedule, one item every 2 s (0.3 to 1.7 s), 600 s long (with
  `--being-read N` the first N fetches answer `503 subtitle_being_read` with `percent` and `Retry-After: 2`), VobSub
  720x576, PGS 1920x1080 with every fifth item `forced`. Without `format=images` 406.
- `GET /files/{id}/subtitles/{track}/images/{number}`: PNG with transparency and the number as text ("Subtitle 12"),
  size as in the schedule; unknown number 404 `subtitle_image_unknown`. --delay MS holds up every image (to emulate
  the Pi). Counts requests and how many ran at the same time.
- `GET /sources/{id}/content` (permission `manage`, --without-manage 403): 51 files sorted by `path` (movies with
  sidecar, without sidecar, series disc images, three orphaned sidecars with `available_reason disc_image_missing`, one
  file without a title), filters `path`, `media_kind`, `sidecar`, pages with `limit` (default 50) and `after` (`s50`).
- `POST /sources/{id}/scan` (permission `maintain`, --without-maintain 403): 202 with a job `kind scan`, `Location`; it
  waits one step (`scan_waiting`), runs three (`scan_reading`, `progress`), then `done` with `scan_done` (values `total`
  63, `new` 2 …). If one is already running: 409 `scan_running` / `scan_already_running` with `job_id`.
  With `checksums: true` (server 0.3.0): afterwards four steps `scan_checksums` (progress by bytes, values `done`,
  `total`, `gb_done`, `gb_total`), then `scan_done_with_checksums`; the videos and disc images then have `sha256` in
  the file list. With `--night-window 23:00-06:30` it waits instead (`scan_checksums_waiting`, value `night_window`)
  until `DELETE /jobs/{id}` cancels it (200, `canceled`). --step S (default 2). `GET /jobs/{id}` returns it; other jobs
  go to the demo server.
- `GET /sources` and `GET /sources/{id}` (server 1d90169): the first source of the demo server gets `links` (four
  `SourceLink`: folder tracked, file tracked, `target_missing`, an unknown reason; `target` is missing with
  --without-maintain) and `unreadable` (server session 65: files the service may not read; --unreadable N, default 143
  like on the Pi in run 59, 0 leaves the field out like the server).
- Runtime hints (server session 65, matching state 14): `GET /titles/tit-2006` gets a runtime evidence entry
  `matches: null` with `hint_code runtime_other_variant` (values `minutes` 12, `percent` 13, `version` "super duper
  cut"), `GET /titles/tit-2008` one with `matches: true` and `runtime_parts` (values `parts` 2, `minutes` 90); the
  example server reads evidence without hints.
- `GET /sources/{id}/findings` (server 51709bd, permission `manage`, --without-manage 403): four findings, one per
  suggestion (`move` with candidate `name_and_size` in `src-archive`, `recompute` with candidate `size`, `keep` and
  `sidecar_orphan` without), with counters; texts and codes like the server (`finding_*`).
- `POST /sources` (permission `manage`): `/`, system folders (`/etc` and everything in it, `/var`, `/media` exactly …) and
  everything under `/var/lib/cinevia` (data directory) `400 source_locked` with `path`; a path inside a source
  (`/media/movies/…`) `409 source_overlap`; otherwise `400 no_folder` like the example server (no file system).
- Recognize subtitles (server ad55d70, server session 46, the server's converter docs, item 11): `GET /titles/{--recognize-title}`
  (default tit-2001) names the image tracks 3 and 4 in `tech.subtitles` of every variant, so the detail page offers
  recognition. `POST /jobs` with `kind recognize_subtitles` (permission `maintain`, --without-maintain 403) checks like
  the server (`integer_from`, `track_unknown`, `track_no_image`, `language_code`), adds `format` and
  `tesseract_language`, returns an open job for the same file and track with 200 and otherwise creates one (201): one
  step `waiting` (space 1), three `running` ("Image n of 300", `progress`, `remaining_time`), then `done` ("Subtitles
  recognized: … .de.ocr.vtt"). Afterwards the file appears in `GET /files/{id}/subtitles` as a track from 10001
  (`webvtt`, `file` `….ocr.vtt`, `offered` webvtt and raw) and `GET /files/{id}/subtitles/10001` returns WebVTT
  ("Recognized n" every 2 s). With --without-tesseract or `POST /mock/without-tesseract` (`{"on": false}` switches it
  off) the job stays at space 1, and `GET /jobs/overview` names the converter "converter-pi" with its other kinds and
  `missing: ["tesseract"]`. `POST /mock/recognize-error` (`{"on": false}` switches it off): new jobs end with `error`,
  `message_code subtitle_invalid`. `GET /jobs` returns the mock's jobs (scans and recognition) as soon as there is such
  a job (before that the demo server's list without its recognition jobs, so that a job for tit-2001 already done there
  does not show through), `GET`/`DELETE /jobs/{id}` for them too.
- `GET /mock/status`: counters (schedules, images, at most concurrent, numbers), scans.
  `POST /mock/reset` sets the counters to zero; with `{"step": S}` S applies to the scans created afterwards (without:
  --step again), for example so a test reliably catches a running scan; with `{"being_read": N}` the first N schedule
  fetches answer 503 (without: --being-read again). Reset also forgets the recognition jobs and the recognized tracks
  and puts without-tesseract and recognize-error back to their start values.

Usage:
    scripts/demo-server.sh --background
    scripts/image-sources-mock.py [--port 8792] [--target http://127.0.0.1:8799] [--delay 150]
    App: -server http://127.0.0.1:8792 -server-token demo

Keeps nothing on disk. Never against the Pi: there the real server scans.
"""
import argparse
import datetime
import http.client
import io
import json
import re
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
ARGS = None
HOP = {"connection", "keep-alive", "transfer-encoding", "te", "trailer", "upgrade", "proxy-authorization", "host"}
STATUS = {"schedules": 0, "images": 0, "concurrent": 0, "at_most_concurrent": 0, "numbers": [], "content": 0,
          "scans": 0, "scan_409": 0, "findings": 0, "source_create": 0}
SCANS = {}       # job_id -> {"created", "created_at", "source_id", "path", "step"}
STEP = None      # from /mock/reset, otherwise --step
BEING_READ = None   # from /mock/reset, otherwise --being-read
NEXT_ID = [500]
IMAGE_CACHE = {}
RECOGNIZE = {}   # job_id -> {"created", "created_at", "file_id", "track", "language", "step", "error", "canceled"}
SWITCHES = {"without_tesseract": None, "recognize_error": False}
TWO_LETTER = {"ger": "de", "eng": "en", "fre": "fr", "spa": "es", "ita": "it", "dut": "nl"}
TESSERACT_LANGUAGE = {"ger": "deu", "fre": "fra", "cze": "ces", "dut": "nld", "chi": "chi_sim", "gre": "ell", "und": "eng"}

TRACKS = [
    {"track": 3, "format": "vobsub", "language": "ger", "forced": False, "standard": False, "resolution": (720, 576)},
    {"track": 4, "format": "pgs", "language": "eng", "forced": True, "standard": False, "resolution": (1920, 1080)},
]
DURATION = 600


def now(offset=0.0):
    t = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=offset)
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def schedule_items(track):
    """Schedule of a track: one image every 2 s, visible for 1.4 s"""
    w, h = track["resolution"]
    r = []
    for n in range(DURATION // 2):
        width, height = (w * 5 // 9, h // 10)
        e = {"number": n, "start": round(n * 2 + 0.3, 3), "end": round(n * 2 + 1.7, 3),
             "x": (w - width) // 2, "y": h - height - h // 12, "width": width, "height": height}
        if track["format"] == "pgs" and n % 5 == 0:
            e["forced"] = True
        r.append(e)
    return r


def png(width, height, text):
    from PIL import Image, ImageDraw, ImageFont
    key = (width, height, text)
    if key in IMAGE_CACHE:
        return IMAGE_CACHE[key]
    image = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    d = ImageDraw.Draw(image)
    size = max(10, height * 6 // 10)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", size)
    except OSError:
        font = ImageFont.load_default()
    w = d.textlength(text, font=font)
    x, y = (width - w) / 2, (height - size) / 2
    d.text((x, y), text, font=font, fill=(255, 255, 255, 255), stroke_width=max(1, size // 12), stroke_fill=(0, 0, 0, 255))
    buffer = io.BytesIO()
    image.save(buffer, "PNG")
    IMAGE_CACHE[key] = buffer.getvalue()
    return IMAGE_CACHE[key]


# Like the server's source management (51709bd): system folders with everything in them, others only exactly, plus the
# data directory
SYSTEM_FOLDERS = ["/proc", "/sys", "/dev", "/run", "/etc", "/boot", "/root", "/usr", "/bin", "/sbin", "/lib", "/private/etc", "/System"]
SYSTEM_FOLDERS_EXACT = ["/", "/var", "/var/lib", "/private", "/private/var", "/home", "/Users", "/mnt", "/media"]
DATA_DIRECTORY = "/var/lib/cinevia"


def is_inside(p, folder):
    return p == folder or p.startswith(folder.rstrip("/") + "/")


def locked(path):
    """Like the server's source management check: root, system folders, overlap with the data directory"""
    p = "/" + path.strip("/") if path.strip("/") else "/"
    if p in SYSTEM_FOLDERS_EXACT or any(is_inside(p, o) for o in SYSTEM_FOLDERS):
        return True
    return is_inside(p, DATA_DIRECTORY) or is_inside(DATA_DIRECTORY, p)


# Runtime evidence with a hint like the server from matching state 14 (server session 65)
RUNTIME_HINTS = {
    "tit-2006": {"field": "runtime", "source": "disc", "value": 6120, "comparison_source": "tmdb", "comparison_value": 5400,
                 "tolerance": 180, "matches": None,
                 "hint": "Another variant possible: the file runs 12 min (13 %) longer",
                 "hint_code": "runtime_other_variant",
                 "hint_values": {"minutes": 12, "percent": 13, "version": "super duper cut"}},
    "tit-2008": {"field": "runtime", "source": "disc", "value": 2700, "comparison_source": "wikidata", "comparison_value": 5400,
                 "tolerance": 180, "matches": True,
                 "hint": "Part of a variant: 2 parts run 90 min together",
                 "hint_code": "runtime_parts", "hint_values": {"parts": 2, "minutes": 90}},
}


def links():
    """Links of the first source like GET /sources on the server from 1d90169: a tracked folder link to a second disk, a
    tracked file link out of the sources, a folder link without a target, one with a reason the app does not know (open
    enumeration). `target` only with the permission maintain."""
    links = [{"path": "series-archive", "target": "/media/raid2/series-archive", "kind": "folder", "tracked": True},
             {"path": "Movies/Harbor Light (2019).mkv", "target": "/media/raid2/movies/Harbor Light (2019).mkv", "kind": "file",
              "tracked": True},
             {"path": "old", "target": "../disk-gone/old", "kind": "folder", "tracked": False, "reason": "target_missing"},
             {"path": "foreign", "target": "/srv/foreign", "kind": "folder", "tracked": False, "reason": "future_reason"}]
    if ARGS.without_maintain:
        for k in links:
            del k["target"]
    return links


def findings(source_id):
    """Findings like GET /sources/{id}/findings on the server (one per suggestion)"""
    def title(i, name, year, in_catalog):
        return {"id": i, "title": name, "year": year, "in_catalog": in_catalog}
    b = [
        {"path": "Movies/The Cartographer of Clouds (2019).iso", "reason": "disc_image_missing", "kind": "iso", "size": 7834583040,
         "missing_since": now(-7200), "title": [title("tit-2003", "The Cartographer of Clouds", 2019, True)],
         "candidate": {"source_id": "src-archive", "path": "move/The Cartographer of Clouds (2019).iso", "size": 7834583040,
                       "matches": "name_and_size", "file_ids": ["dat-2003-b"]},
         "candidates": 1, "suggestion": "move",
         "suggestion_text": "src-archive:move/The Cartographer of Clouds (2019).iso has the name and size of the missing file: "
                            "move it back to Movies/The Cartographer of Clouds (2019).iso",
         "suggestion_code": "finding_move",
         "suggestion_values": {"candidate": "src-archive:move/The Cartographer of Clouds (2019).iso",
                               "path": "Movies/The Cartographer of Clouds (2019).iso"}},
        {"path": "Movies/Project Half Moon-7 (2021).mkv", "reason": "disc_image_missing", "kind": "mkv", "size": 2147483648,
         "missing_since": now(-3600), "title": [title("tit-2004", "Project Half Moon-7", 2021, True)],
         "candidate": {"source_id": source_id, "path": "New/halfmoon.mkv", "size": 2147483648, "matches": "size"},
         "candidates": 2, "suggestion": "recompute",
         "suggestion_text": "%s:New/halfmoon.mkv matches only by size: compare the checksum, then move or clean up" % source_id,
         "suggestion_code": "finding_recompute", "suggestion_values": {"candidate": "%s:New/halfmoon.mkv" % source_id, "matches": "size"}},
        {"path": "Movies/Northern Lights over Varnsholm (2018).iso", "reason": "disc_image_missing", "kind": "iso",
         "size": 4214403072, "missing_since": None,
         "title": [title("tit-2002", "Northern Lights over Varnsholm", 2018, True)], "candidates": 0,
         "suggestion": "keep",
         "suggestion_text": "No matching file in the sources; progress is attached to tit-2002: bring the file back or give it up on purpose",
         "suggestion_code": "finding_keep", "suggestion_values": {"title_ids": "tit-2002", "attached": "progress"}},
        {"path": "Old/Gattaca (1997).iso", "reason": "sidecar_orphaned", "kind": "iso", "size": 4214403072,
         "title": [title("tit-88", "Gattaca", 1997, False)], "candidates": 0, "suggestion": "sidecar_orphan",
         "suggestion_text": "No file of the same name or size in the sources: move the sidecar to .orphaned (clean up)",
         "suggestion_code": "finding_sidecar_orphan", "suggestion_values": {"target": ".orphaned"}},
    ]
    suggestions = {}
    for e in b:
        suggestions[e["suggestion"]] = suggestions.get(e["suggestion"], 0) + 1
    return {"source_id": source_id, "read_at": now(), "disc_image_missing": 3, "sidecar_orphaned": 1, "titles_in_catalog": 3,
            "with_candidate": 2, "suggestions": suggestions, "findings": sorted(b, key=lambda e: e["path"])}


def content_list():
    """Files of the source as the server reports them (source items), sorted by path"""
    r = []

    def file(path, size, kind, ids=None, sidecar=None, reason=None, days=3):
        e = {"path": path, "size": size, "changed_at": now(-86400 * days), "media_kind": kind}
        if ids:
            e["file_ids"] = ids
        if sidecar:
            e["sidecar"] = sidecar
        if reason:
            e["available_reason"] = reason
        return e
    # ".cinevia.json" is the server's sidecar file name on disk (CineviaProtocol WireProtocol.sidecarSuffix)
    for i in range(1, 21):
        p = "Movies/Demo Movie %02d (20%02d).mkv" % (i, i)
        r.append(file(p, 1_800_000_000 + i * 10_000_000, "video", ["dat-%d" % (2000 + i)], "present" if i % 4 else "missing"))
        if i % 4:
            r.append(file(p + ".cinevia.json", 2400 + i, "other", ["dat-%d" % (2000 + i)], None, None, 1))
    for s in range(1, 6):
        p = "Series/Harbor Office Lindholm/S%02d_D1.img" % s
        ids = ["dat-%d" % (2100 + s * 10 + k) for k in range(4)]
        r.append(file(p, 7_900_000_000, "disc_image", ids, "present"))
        r.append(file(p + ".cinevia.json", 3100 + s, "other", ids, None, None, 1))
    for n, ids in (("Series/Dr. Demo/S02E01-E04.iso", ["dat-51", "dat-52", "dat-53", "dat-54"]),
                   ("Movies/Moved Away (1999).img", ["dat-77"]), ("Movies/Old Copy (2003).mkv", None)):
        r.append(file(n + ".cinevia.json", 2817, "other", ids, "orphaned", "disc_image_missing" if ids else None, 9))
    r.append(file("Movies/untitled/sample.mkv", 12_345_678, "video", None, "missing"))
    r.append(file("Movies/untitled/readme.txt", 412, "other"))
    r.append(file("Movies/Demo Movie 01 (2001).de.srt", 41_000, "subtitles", ["dat-2001"]))
    if STATUS.get("checksums_done"):
        import hashlib
        for e in r:
            if e["media_kind"] in ("video", "disc_image"):
                e["sha256"] = hashlib.sha256(e["path"].encode()).hexdigest()
    return sorted(r, key=lambda e: e["path"])


def scan_job(job_id):
    s = SCANS[job_id]
    step = max(0.2, s.get("step") or ARGS.step)
    phase = int((time.time() - s["created"]) / step)
    a = {"id": job_id, "kind": "scan", "source_id": s["source_id"], "parameter": {"path": s["path"]} if s["path"] else {},
         "created_at": s["created_at"], "progress": 0}
    subfolder = (" (%s)" % s["path"]) if s["path"] else ""
    if s.get("checksums"):
        a["parameter"]["checksums"] = True
    if s.get("canceled"):
        a.update(status="canceled", progress=s.get("progress_at_cancel", 0), ended_at=s["canceled"],
                 message="Canceled", message_code="job_canceled")
        return a
    total_gb, files = 63.2, 26
    if s.get("checksums") and phase >= 4:
        if ARGS.night_window:
            a.update(status="running", progress=0, started_at=s["created_at"], message_code="scan_checksums_waiting",
                     message="SHA-256 waits for the night window %s (0 of %d files done)" % (ARGS.night_window, files),
                     message_values={"night_window": ARGS.night_window, "done": 0, "total": files})
            return a
        if phase < 8:
            share = (phase - 4 + 0.5) / 4
            done = int(files * share)
            a.update(status="running", progress=round(share, 3), started_at=s["created_at"], message_code="scan_checksums",
                     message="SHA-256: %d of %d files (%.1f of %.1f GB)" % (done, files, total_gb * share, total_gb),
                     message_values={"done": done, "total": files, "gb_done": round(total_gb * share, 1),
                                     "gb_total": total_gb})
            return a
        STATUS["checksums_done"] = True
        w = {"total": 63, "new": 2, "changed": 1, "removed": 0, "title_new": 1, "title_removed": 0,
             "checksums": files, "skipped": 0}
        a.update(status="done", progress=1, started_at=s["created_at"], ended_at=now(),
                 message="%(total)d files read, %(new)d new, %(changed)d changed, %(removed)d removed; "
                         "%(title_new)d titles new, %(title_removed)d removed. SHA-256 for %(checksums)d files, "
                         "%(skipped)d skipped" % w,
                 message_code="scan_done_with_checksums", message_values=w)
        return a
    if phase < 1:
        a.update(status="waiting", message="Waiting for the running ingest", message_code="scan_waiting")
    elif phase < 4:
        a.update(status="running", progress=round((phase - 1 + 0.5) / 3, 2), started_at=s["created_at"],
                 message="Reading %s%s" % (s["source_id"], subfolder), message_code="scan_reading",
                 message_values={"source_id": s["source_id"], "subfolder": subfolder})
    else:
        w = {"total": 63, "new": 2, "changed": 1, "removed": 0, "title_new": 1, "title_removed": 0}
        a.update(status="done", progress=1, started_at=s["created_at"], ended_at=now(),
                 message="%(total)d files read, %(new)d new, %(changed)d changed, %(removed)d removed; "
                         "%(title_new)d titles new, %(title_removed)d removed" % w,
                 message_code="scan_done", message_values=w)
    return a


def without_tesseract():
    return ARGS.without_tesseract if SWITCHES["without_tesseract"] is None else SWITCHES["without_tesseract"]


def recognize_job(job_id):
    """Job recognize_subtitles in the server's form"""
    e = RECOGNIZE[job_id]
    language = e["language"]
    p = {"track": e["track"], "language": language, "format": next(x["format"] for x in TRACKS if x["track"] == e["track"]),
         "tesseract_language": TESSERACT_LANGUAGE.get(language, language)}
    a = {"id": job_id, "kind": "recognize_subtitles", "file_id": e["file_id"], "parameter": p, "created_at": e["created_at"],
         "progress": 0}
    if e.get("title_id"):
        a["title_id"] = e["title_id"]
    if e.get("canceled"):
        a.update(status="canceled", ended_at=e["canceled"], message="Canceled")
        return a
    phase = int((time.time() - e["created"]) / e["step"])
    if phase < 1 or without_tesseract():
        a.update(status="waiting", space=1, message="Waiting for a converter")
    elif phase < 4:
        f = round((phase - 1 + 0.5) / 3, 3)
        a.update(status="running", progress=f, started_at=e["created_at"], editor="converter-pi",
                 remaining_time=int(round((4 - phase) * e["step"])), message="Image %d of 300" % int(300 * f))
    elif e.get("error"):
        a.update(status="error", progress=1, started_at=e["created_at"], ended_at=now(), editor="converter-pi",
                 message="No valid WebVTT: timestamp 01:41:03.200 after the runtime", message_code="subtitle_invalid",
                 message_values={"reason": "timestamp 01:41:03.200 after the runtime"})
    else:
        a.update(status="done", progress=1, started_at=e["created_at"], ended_at=now(), editor="converter-pi",
                 message="Subtitles recognized: " + recognized_name(e))
    return a


def recognized_name(e):
    z = TWO_LETTER.get(e["language"])
    return "Demo %s%s.ocr.vtt" % (e["file_id"], ("." + z) if z else "")


def recognized_tracks(file_id):
    """Finished recognition jobs of a file as subtitle files from 10001 (in order of creation)"""
    r = []
    for job_id in sorted(RECOGNIZE, key=lambda a: RECOGNIZE[a]["created"]):
        e = RECOGNIZE[job_id]
        if e["file_id"] == file_id and recognize_job(job_id)["status"] == "done":
            r.append({"track": 10001 + len(r), "format": "webvtt", "language": e["language"], "forced": False, "standard": False,
                      "sdh": False, "offered": ["webvtt", "raw"], "file": recognized_name(e)})
    return r


def recognized_vtt(track):
    z = ["WEBVTT", ""]
    for n in range(DURATION // 2):
        a, b = n * 2 + 0.3, n * 2 + 1.7
        z += ["00:%02d:%06.3f --> 00:%02d:%06.3f" % (a // 60, a % 60, b // 60, b % 60), "Recognized %d (track %d)" % (n, track), ""]
    return "\n".join(z).encode()


class Forward(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def target(self, method, path, body=None, headers=None):
        u = urllib.parse.urlsplit(ARGS.target)
        c = http.client.HTTPConnection(u.hostname, u.port, timeout=60)
        h = {k: v for k, v in (headers if headers is not None else self.headers).items() if k.lower() not in HOP}
        c.request(method, path, body=body, headers=h)
        return c, c.getresponse()

    def respond(self, status, data=b"", content_type="application/json", headers=None):
        self.send_response(status)
        if data or status != 204:
            self.send_header("Content-Type", content_type)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def json(self, status, obj, headers=None):
        self.respond(status, json.dumps(obj, ensure_ascii=False).encode(), headers=headers)

    def problem(self, status, code, detail, detail_code=None, values=None, headers=None, **more):
        p = {"type": "about:blank", "title": code, "status": status, "code": code, "detail": detail,
             "detail_code": detail_code or code}
        if values:
            p["detail_values"] = values
        p.update(more)
        self.respond(status, json.dumps(p, ensure_ascii=False).encode(), "application/problem+json", headers)

    def pass_through(self, body=None):
        if body is None:
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length) if length else None
        c, r = self.target(self.command, self.path, body)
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

    def json_from_target(self, path):
        c, r = self.target("GET", path, headers={"Authorization": self.headers.get("Authorization", "")})
        data = r.read()
        c.close()
        return r.status, (json.loads(data) if data else None)

    def signed_in(self):
        status, _ = self.json_from_target("/api/v2/me")
        if status == 401:
            self.problem(401, "not_authenticated", "Not signed in.")
            return False
        return True

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def recognize(self, path):
        """recognize_subtitles: titles with image tracks, creation, jobs, overview, switches. True if handled."""
        if path == "/mock/without-tesseract" and self.command == "POST":
            k = json.loads(self.body() or b"{}") or {}
            SWITCHES["without_tesseract"] = k.get("on", True) is not False
            self.json(200, {"without_tesseract": SWITCHES["without_tesseract"]})
            return True
        if path == "/mock/recognize-error" and self.command == "POST":
            k = json.loads(self.body() or b"{}") or {}
            SWITCHES["recognize_error"] = k.get("on", True) is not False
            self.json(200, {"recognize_error": SWITCHES["recognize_error"]})
            return True
        m = re.fullmatch(r"/api/v2/titles/([^/]+)", path)
        if m and self.command == "GET" and m.group(1) in RUNTIME_HINTS and m.group(1) != ARGS.recognize_title:
            status, d = self.json_from_target(self.path)
            if status == 200 and isinstance(d, dict):
                i = d.setdefault("identity", {})
                i["evidence"] = [b for b in (i.get("evidence") or []) if b.get("field") != "runtime"] + [RUNTIME_HINTS[m.group(1)]]
            self.json(status, d)
            return True
        if m and self.command == "GET" and m.group(1) == ARGS.recognize_title:
            status, d = self.json_from_target(self.path)
            if status == 200 and isinstance(d, dict):
                for f in d.get("variants") or []:
                    t = f.setdefault("tech", {})
                    u = [x for x in (t.get("subtitles") or []) if x.get("track") not in (3, 4)]
                    t["subtitles"] = u + [{"track": x["track"], "format": x["format"], "language": x["language"],
                                           "forced": x["forced"], "standard": x["standard"]} for x in TRACKS]
            self.json(status, d)
            return True
        if path == "/api/v2/jobs" and self.command == "POST":
            k = self.body()
            try:
                request = json.loads(k or b"{}") or {}
            except ValueError:
                request = {}
            if request.get("kind") != "recognize_subtitles":
                self.pass_through(k)
                return True
            if not self.signed_in():
                return True
            if ARGS.without_maintain:
                self.problem(403, "permission_missing", "The permission maintain is missing.", values={"permission": "maintain"})
                return True
            file_id = request.get("file_id")
            if not file_id:
                self.problem(400, "invalid_request", "file_id is missing.", "required_field", {"field": "file_id"})
                return True
            par = request.get("parameter") or {}
            track = par.get("track")
            if not isinstance(track, int) or isinstance(track, bool) or track < 1:
                self.problem(400, "invalid_request", "parameter.track: integer from 1 expected", "integer_from", {"from": 1})
                return True
            with LOCK:
                recognized = next((x for x in recognized_tracks(file_id) if x["track"] == track), None)
            if recognized:
                self.problem(400, "invalid_request", "Track %d is webvtt, not an image subtitle (pgs, vobsub)" % track,
                             "track_no_image", {"track": track, "format": "webvtt"})
                return True
            image = next((x for x in TRACKS if x["track"] == track), None)
            if image is None:
                self.problem(400, "invalid_request", "Track %d does not exist" % track, "track_unknown", {"track": track})
                return True
            language = par.get("language") or image["language"]
            if not isinstance(language, str) or not re.fullmatch(r"[a-z]{2,3}(-[A-Za-z]{2})?", language):
                self.problem(400, "invalid_request", "Language code like ger, de or de-DE", "language_code")
                return True
            if len(language.split("-")[0]) == 2:
                language = {v: k for k, v in TWO_LETTER.items()}.get(language[:2], language)
            with LOCK:
                open_job = next((a for a, e in RECOGNIZE.items() if e["file_id"] == file_id and e["track"] == track
                                 and recognize_job(a)["status"] in ("waiting", "running")), None)
                if open_job is None:
                    NEXT_ID[0] += 1
                    job_id = "job-%d" % NEXT_ID[0]
                    RECOGNIZE[job_id] = {"created": time.time(), "created_at": now(), "file_id": file_id, "track": track,
                                         "language": language, "step": STEP or ARGS.step, "error": SWITCHES["recognize_error"],
                                         "title_id": request.get("title_id")}
                    STATUS["recognize"] = STATUS.get("recognize", 0) + 1
                    a = recognize_job(job_id)
                else:
                    STATUS["recognize_duplicate"] = STATUS.get("recognize_duplicate", 0) + 1
                    a = recognize_job(open_job)
            if open_job:
                self.json(200, a)
            else:
                self.json(201, a, {"Location": "/api/v2/jobs/" + a["id"]})
            return True
        if path == "/api/v2/jobs" and self.command == "GET" and RECOGNIZE:
            if not self.signed_in():
                return True
            with LOCK:
                jobs = [recognize_job(a) for a in RECOGNIZE] + [scan_job(a) for a in SCANS]
            jobs.sort(key=lambda a: (a["created_at"], int(a["id"].split("-")[-1])), reverse=True)
            self.json(200, {"items": jobs, "next": None})
            return True
        if path == "/api/v2/jobs" and self.command == "GET":
            # No recognition job of our own yet: the target's list, but without its recognition jobs. Recognition belongs
            # to the mock; otherwise the app in front of the demo server with the simulated converter would see its finished job
            # for track 3 (RecognitionTests.testRecognitionAndTrackSelection) and offer no button (test order, Engine 34).
            status, d = self.json_from_target(self.path)
            if status == 200 and isinstance(d, dict):
                d["items"] = [a for a in d.get("items") or [] if a.get("kind") != "recognize_subtitles"]
            self.json(status, d if d is not None else {})
            return True
        if path == "/api/v2/jobs/overview" and self.command == "GET" and (without_tesseract() or RECOGNIZE):
            if not self.signed_in():
                return True
            with LOCK:
                jobs = [recognize_job(a) for a in RECOGNIZE]
            count = {}
            for a in jobs:
                count[a["status"]] = count.get(a["status"], 0) + 1
            o = {"count": count, "video": {}, "started_today": 0, "movie_seconds": 0, "measured": 0, "used": 0,
                 "used_video": 0, "free": [], "message": "%d waiting, %d running, %d done" % (
                     count.get("waiting", 0), count.get("running", 0), count.get("done", 0))}
            kinds = ["convert_audio", "convert_video", "thumbnail"]
            u = {"name": "converter-pi", "converter": {"name": "cinevia-converter", "version": "0.3.0"},
                 "last": now(-40), "kinds": kinds if without_tesseract() else kinds + ["recognize_subtitles"]}
            if without_tesseract():
                u["missing"] = ["tesseract"]
            o["converter"] = [u]
            self.json(200, o)
            return True
        m = re.fullmatch(r"/api/v2/jobs/([^/]+)", path)
        if m and m.group(1) in RECOGNIZE and self.command in ("GET", "DELETE"):
            if not self.signed_in():
                return True
            with LOCK:
                a = recognize_job(m.group(1))
                if self.command == "DELETE":
                    if a["status"] not in ("waiting", "running"):
                        self.problem(409, "job_finished", "Job %s has already finished." % m.group(1))
                        return True
                    RECOGNIZE[m.group(1)]["canceled"] = now()
                    a = recognize_job(m.group(1))
            self.json(200, a)
            return True
        return False

    def handle_request(self):
        u = urllib.parse.urlsplit(self.path)
        path, query = u.path, urllib.parse.parse_qs(u.query)

        if path == "/mock/status":
            with LOCK:
                s = dict(STATUS, numbers=sorted(set(STATUS["numbers"])), scan_jobs=sorted(SCANS),
                         recognize_jobs={a: recognize_job(a)["status"] for a in RECOGNIZE}, without_tesseract=without_tesseract())
            return self.json(200, s)
        if path == "/mock/reset" and self.command == "POST":
            global STEP, BEING_READ
            try:
                k = json.loads(self.body() or b"{}") or {}
                STEP = float(k.get("step") or 0) or None
                BEING_READ = int(k["being_read"]) if "being_read" in k else None
            except (ValueError, AttributeError, TypeError):
                STEP = None
                BEING_READ = None
            with LOCK:
                RECOGNIZE.clear()
                SWITCHES.update(without_tesseract=None, recognize_error=False)
                STATUS.update(schedules=0, images=0, at_most_concurrent=0, numbers=[], content=0, scans=0, scan_409=0,
                              findings=0, source_create=0, scans_with_checksums=0, canceled=0, checksums_done=False)
            return self.json(200, {"ok": True})

        if path == "/api/v2/server" and self.command == "GET":
            status, d = self.json_from_target(self.path)
            if status == 200 and isinstance(d, dict):
                d["extensions"] = sorted(set(d.get("extensions") or []) | {"subtitle_images"})
            return self.json(status, d)
        if path == "/api/v2/me" and self.command == "GET" and (ARGS.without_manage or ARGS.without_maintain):
            status, d = self.json_from_target(self.path)
            if status == 200:
                drop = ({"manage"} if ARGS.without_manage else set()) | ({"maintain"} if ARGS.without_maintain else set())
                d["permissions"] = [r for r in d.get("permissions", []) if r not in drop]
            return self.json(status, d)

        if self.recognize(path):
            return

        # Image subtitles
        m = re.fullmatch(r"/api/v2/files/([^/]+)/subtitles", path)
        if m and self.command == "GET":
            if not self.signed_in():
                return
            e = [{"track": s["track"], "format": s["format"], "language": s["language"], "forced": s["forced"],
                  "standard": s["standard"], "offered": ["raw"] if ARGS.without_offer else ["images", "raw"]} for s in TRACKS]
            with LOCK:
                e += recognized_tracks(m.group(1))
            return self.json(200, {"items": e})
        m = re.fullmatch(r"/api/v2/files/([^/]+)/subtitles/(\d+)", path)
        if m and self.command == "GET":
            track = next((s for s in TRACKS if s["track"] == int(m.group(2))), None)
            with LOCK:
                recognized = next((x for x in recognized_tracks(m.group(1)) if x["track"] == int(m.group(2))), None)
            if recognized is not None:
                if query.get("format", ["webvtt"])[0] not in ("webvtt", "raw"):
                    return self.problem(406, "format_not_available", "Recognized subtitles are available as webvtt and raw.")
                if not self.signed_in():
                    return
                with LOCK:
                    STATUS["recognized_fetches"] = STATUS.get("recognized_fetches", 0) + 1
                return self.respond(200, recognized_vtt(recognized["track"]), "text/vtt; charset=utf-8")
            if track is None:
                return self.problem(404, "not_found", "Subtitle track %s does not exist in %s." % (m.group(2), m.group(1)),
                                    "subtitle_track_unknown", {"track": int(m.group(2)), "file_id": m.group(1)})
            if query.get("format", [""])[0] != "images" or ARGS.without_offer:
                return self.problem(406, "format_not_available", "Only format=images in the mock.")
            if not self.signed_in():
                return
            with LOCK:
                STATUS["schedules"] += 1
                # Server 0.3.0 reads image tracks from disc images on first use: 503 subtitle_being_read with percent
                n = STATUS["schedules"]
            limit = ARGS.being_read if BEING_READ is None else BEING_READ
            if n <= limit:
                return self.problem(503, "subtitle_being_read", "The subtitles are still being read.", values={
                    "file_id": m.group(1), "percent": int(100 * (n - 1) / max(1, limit)), "before": 0},
                    headers={"Retry-After": "2"})
            base = "/api/v2/files/%s/subtitles/%d/images/" % (m.group(1), track["track"])
            e = [dict(x, image=base + str(x["number"])) for x in schedule_items(track)]
            w, h = track["resolution"]
            return self.json(200, {"track": track["track"], "resolution": {"width": w, "height": h}, "items": e})
        m = re.fullmatch(r"/api/v2/files/([^/]+)/subtitles/(\d+)/images/(\d+)", path)
        if m and self.command == "GET":
            track = next((s for s in TRACKS if s["track"] == int(m.group(2))), None)
            n = int(m.group(3))
            items = schedule_items(track) if track else []
            if n >= len(items):
                return self.problem(404, "not_found", "Image %d does not exist in subtitle track %s of %s." % (n, m.group(2), m.group(1)),
                                    "subtitle_image_unknown", {"number": n, "track": int(m.group(2)), "file_id": m.group(1)})
            with LOCK:
                STATUS["images"] += 1
                STATUS["concurrent"] += 1
                STATUS["at_most_concurrent"] = max(STATUS["at_most_concurrent"], STATUS["concurrent"])
                STATUS["numbers"].append(n)
            try:
                if ARGS.delay:
                    time.sleep(ARGS.delay / 1000)
                e = items[n]
                text = ("Subtitle %d" % n) + (" (forced)" if e.get("forced") else "")
                data = png(e["width"], e["height"], text)
            finally:
                with LOCK:
                    STATUS["concurrent"] -= 1
            return self.respond(200, data, "image/png")

        # Sources: links (server 1d90169, `Source.links`); the example server names none
        m = re.fullmatch(r"/api/v2/sources(?:/([^/]+))?", path)
        if m and self.command == "GET":
            status, d = self.json_from_target(self.path)
            if status != 200 or not isinstance(d, dict):
                return self.pass_through()
            for q in ([d] if m.group(1) else d.get("items") or [])[:1]:
                q["links"] = links()
                if ARGS.unreadable > 0:
                    q["unreadable"] = ARGS.unreadable
            return self.json(200, d)
        m = re.fullmatch(r"/api/v2/sources/([^/]+)/findings", path)
        if m and self.command == "GET":
            if not self.signed_in():
                return
            if ARGS.without_manage:
                return self.problem(403, "permission_missing", "The permission manage is missing.", values={"permission": "manage"})
            status, _ = self.json_from_target("/api/v2/sources/" + m.group(1))
            if status == 404:
                return self.problem(404, "not_found", "Source %s does not exist." % m.group(1), "source_unknown",
                                    {"source_id": m.group(1)})
            with LOCK:
                STATUS["findings"] += 1
            return self.json(200, findings(m.group(1)))
        if path == "/api/v2/sources" and self.command == "POST":
            k = self.body()
            if not self.signed_in():
                return
            if ARGS.without_manage:
                return self.problem(403, "permission_missing", "The permission manage is missing.", values={"permission": "manage"})
            try:
                folder = (json.loads(k or b"{}") or {}).get("path")
            except ValueError:
                folder = None
            with LOCK:
                STATUS["source_create"] += 1
            if not isinstance(folder, str) or not folder.startswith("/"):
                return self.problem(400, "invalid_request", "path: an absolute folder on the server.", "invalid_request",
                                    {"field": "path"})
            if locked(folder):
                return self.problem(400, "invalid_request",
                                    "%s cannot be a source (root, system folder or the server's data directory)" % folder,
                                    "source_locked", {"path": folder})
            if folder.rstrip("/") == "/media/movies" or folder.startswith("/media/movies/"):
                return self.problem(409, "source_overlap", "%s lies inside the source src-movies." % folder,
                                    "source_overlap", {"path": folder, "source_id": "src-movies"})
            return self.problem(400, "invalid_request", "%s is not a folder on this server." % folder, "no_folder",
                                {"path": folder})
        m = re.fullmatch(r"/api/v2/sources/([^/]+)/content", path)
        if m and self.command == "GET":
            if not self.signed_in():
                return
            if ARGS.without_manage:
                return self.problem(403, "permission_missing", "The permission manage is missing.", values={"permission": "manage"})
            status, q = self.json_from_target("/api/v2/sources/" + m.group(1))
            if status == 404:
                return self.problem(404, "not_found", "Source %s does not exist." % m.group(1), "source_unknown",
                                    {"source_id": m.group(1)})
            items = content_list()
            subfolder = query.get("path", [""])[0].strip("/")
            if subfolder:
                if subfolder.startswith(".") or ".." in subfolder.split("/"):
                    return self.problem(400, "invalid_request", "path: a folder of the source, relative.", "invalid_request",
                                        {"field": "path", "message_code": "subfolder"})
                items = [e for e in items if e["path"].startswith(subfolder + "/")]
                if not items:
                    return self.problem(404, "not_found", "Folder %s does not exist in source %s." % (subfolder, m.group(1)),
                                        "folder_unknown", {"path": subfolder, "source_id": m.group(1)})
            kinds = [a for v in query.get("media_kind", []) for a in v.split(",") if a]
            if kinds:
                items = [e for e in items if e["media_kind"] in kinds]
            sc = query.get("sidecar", [""])[0]
            if sc:
                items = [e for e in items if e.get("sidecar") == sc]
            limit = max(1, min(200, int(query.get("limit", ["50"])[0])))
            first = int(query.get("after", ["s0"])[0][1:] or 0)
            page = items[first:first + limit]
            with LOCK:
                STATUS["content"] += 1
            return self.json(200, {"items": page, "next": ("s%d" % (first + limit)) if first + limit < len(items) else None})
        m = re.fullmatch(r"/api/v2/sources/([^/]+)/scan", path)
        if m and self.command == "POST":
            k = self.body()
            if not self.signed_in():
                return
            if ARGS.without_maintain:
                return self.problem(403, "permission_missing", "The permission maintain is missing.", values={"permission": "maintain"})
            status, _ = self.json_from_target("/api/v2/sources/" + m.group(1))
            if status == 404:
                return self.problem(404, "not_found", "Source %s does not exist." % m.group(1), "source_unknown",
                                    {"source_id": m.group(1)})
            try:
                request = json.loads(k or b"{}") or {}
                subfolder = request.get("path") or ""
                checksums = request.get("checksums") is True
            except ValueError:
                return self.problem(400, "invalid_request", "The body is not JSON.")
            with LOCK:
                running = next((a for a, s in SCANS.items() if s["source_id"] == m.group(1)
                                and scan_job(a)["status"] in ("waiting", "running")), None)
                if running:
                    STATUS["scan_409"] += 1
                else:
                    NEXT_ID[0] += 1
                    job_id = "job-%d" % NEXT_ID[0]
                    SCANS[job_id] = {"created": time.time(), "created_at": now(), "source_id": m.group(1), "path": subfolder,
                                     "step": STEP or ARGS.step, "checksums": checksums}
                    STATUS["scans_with_checksums"] = STATUS.get("scans_with_checksums", 0) + (1 if checksums else 0)
                    STATUS["scans"] += 1
            if running:
                return self.problem(409, "scan_running", "A scan is already running for source %s (%s)." % (m.group(1), running),
                                    "scan_already_running", {"source_id": m.group(1), "job_id": running}, job_id=running)
            return self.json(202, scan_job(job_id), {"Location": "/api/v2/jobs/" + job_id})
        m = re.fullmatch(r"/api/v2/jobs/([^/]+)", path)
        if m and self.command == "GET" and m.group(1) in SCANS:
            if not self.signed_in():
                return
            return self.json(200, scan_job(m.group(1)))
        if m and self.command == "DELETE" and m.group(1) in SCANS:
            if not self.signed_in():
                return
            with LOCK:
                a = scan_job(m.group(1))
                if a["status"] not in ("waiting", "running"):
                    return self.problem(409, "job_finished", "Job %s has already finished." % m.group(1))
                SCANS[m.group(1)]["canceled"] = now()
                SCANS[m.group(1)]["progress_at_cancel"] = a.get("progress", 0)
                STATUS["canceled"] = STATUS.get("canceled", 0) + 1
            return self.json(200, scan_job(m.group(1)))
        return self.pass_through()

    do_GET = do_PUT = do_DELETE = do_POST = do_PATCH = do_HEAD = lambda self: self.handle_request()


def main():
    global ARGS
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--port", type=int, default=8792)
    p.add_argument("--target", default="http://127.0.0.1:8799")
    p.add_argument("--delay", type=int, default=0, help="hold up every subtitle image for this many ms")
    p.add_argument("--step", type=float, default=2.0, help="seconds per step of the scan job")
    p.add_argument("--without-offer", action="store_true", help="subtitle tracks without images in offered")
    p.add_argument("--being-read", type=int, default=0,
                   help="the first N schedule fetches answer 503 subtitle_being_read (percent, Retry-After 2 s)")
    p.add_argument("--without-manage", action="store_true", help="GET /me without manage, content 403")
    p.add_argument("--without-maintain", action="store_true", help="GET /me without maintain, scan 403")
    p.add_argument("--recognize-title", default="tit-2001",
                   help="title whose variants name the image tracks 3 and 4 in tech.subtitles")
    p.add_argument("--without-tesseract", action="store_true",
                   help="the converter lacks tesseract: recognize_subtitles stays waiting")
    p.add_argument("--unreadable", type=int, default=143, help="unreadable of the first source (0: field left out)")
    p.add_argument("--night-window", help="checksums wait for this night window (e.g. 23:00-06:30) instead of computing")
    ARGS = p.parse_args()
    s = ThreadingHTTPServer(("127.0.0.1", ARGS.port), Forward)
    print("Image sources mock: http://127.0.0.1:%d -> %s" % (ARGS.port, ARGS.target), flush=True)
    s.serve_forever()


if __name__ == "__main__":
    main()
