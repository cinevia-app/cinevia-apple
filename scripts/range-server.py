#!/usr/bin/env python3
"""Small HTTP server with range support (206) for tests of the engine in the simulator.

    scripts/range-server.py [folder] [port] [--share name=path ...] [--mbit N | --throttle KBIT]
                              [--pause MS [--pause-every S]] [--latency MS] [--address IP]

    folder        default: TestData/ next to scripts/
    port          default: 8642
    --share       mount another folder under /name/ (e.g. a mounted Blu-ray disc image) without copying
                  anything: --share disc=/Volumes/TITLE -> http://127.0.0.1:8642/disc/
                  (also with several parts like the server: --share dvd/content=/Volumes/TITLE)
    --mbit        throttle the transfer to N Mbit/s, shared by all requests (like a line; parallel requests
                  do not get faster than the line this way)
    --throttle    the same in kbit/s (audio under load, run AG: --throttle 40000 is a server that just about
                  manages a Blu-ray movie)
    --pause       every --pause-every seconds (default 5) the line stands still for MS milliseconds, like a server
                  with iowait 95 % (backup on the same RAID); applies to all requests at once
    --latency     wait MS milliseconds before every response (round trip of a remote server)
    --address     bind address, default 127.0.0.1. For the device test (Apple TV in the home network) give the
                  Mac's LAN address; the server has no sign-in, so only in your own network.

Paths below the root are allowed ("BDMV/STREAM/00001.m2ts"); anything that leads out of the root gives 404.
GET on a folder (".../PLAYLIST/") returns the names in it as a JSON array (agreement with the engine's
HTTPFileProvider). Only for tests: no TLS, no sign-in.
Every request is logged with its range so that the number of range requests can be checked.
"""
import argparse
import http.server
import json
import os
import re
import sys
import threading
import time
import urllib.parse

p = argparse.ArgumentParser()
p.add_argument('folder', nargs='?', default=os.path.join(os.path.dirname(__file__), '..', 'TestData'))
p.add_argument('port', nargs='?', type=int, default=8642)
p.add_argument('--share', action='append', default=[])
p.add_argument('--mbit', type=float, default=0)
p.add_argument('--throttle', type=float, default=0)
p.add_argument('--pause', type=float, default=0)
p.add_argument('--pause-every', type=float, default=5)
p.add_argument('--latency', type=float, default=0)
p.add_argument('--address', default='127.0.0.1')
ARGS = p.parse_args()

ROOT = os.path.realpath(ARGS.folder)
SHARES = {}
for f in ARGS.share:
    name, _, path = f.partition('=')
    SHARES[name.strip('/')] = os.path.realpath(path)


class Line:
    """Shared bandwidth: every chunk reserves its send slot on a timeline. Pauses: in the windows
    [k * every, k * every + pause) since the start nothing is sent."""
    def __init__(self, mbit, pause_ms=0, every=5):
        self.rate = mbit * 1e6 / 8 if mbit else 0
        self.pause = pause_ms / 1000
        self.every = every
        self.start = time.monotonic()
        self.free_from = 0.0
        self.lock = threading.Lock()

    def after_pause(self, t):
        if not self.pause:
            return t
        k, rest = divmod(t - self.start, self.every)
        if rest < self.pause:
            return self.start + k * self.every + self.pause
        return t

    def send(self, n):
        with self.lock:
            begin = self.after_pause(max(time.monotonic(), self.free_from))
            self.free_from = begin + (n / self.rate if self.rate else 0)
            end = self.free_from
        wait = end - time.monotonic()
        if wait > 0:
            time.sleep(wait)


MBIT = ARGS.mbit or ARGS.throttle / 1000
LINE = Line(MBIT, ARGS.pause, ARGS.pause_every) if MBIT or ARGS.pause else None


def resolve(url_path):
    """URL path -> file path inside a root, otherwise None."""
    parts = [t for t in urllib.parse.unquote(url_path).split('/') if t]
    root = ROOT
    # longest matching share; names may contain slashes (dvd/content=/Volumes/TITLE)
    for name in sorted(SHARES, key=len, reverse=True):
        n = name.split('/')
        if parts[:len(n)] == n:
            root = SHARES[name]
            parts = parts[len(n):]
            break
    if any(t in ('.', '..') for t in parts):
        return None
    path = os.path.realpath(os.path.join(root, *parts))
    if path != root and not path.startswith(root + os.sep):
        return None
    return path


class RangeHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'  # keep-alive, like a real server

    def do_HEAD(self):
        self.respond(head_only=True)

    def do_GET(self):
        self.respond(head_only=False)

    def respond(self, head_only):
        if ARGS.latency:
            time.sleep(ARGS.latency / 1000)
        url_path = self.path.split('?')[0]
        path = resolve(url_path)
        # Folder list: the path ends in / (also encoded as %2F as with /files/{id}/content/{inner_path})
        if path and os.path.isdir(path) and urllib.parse.unquote(url_path).endswith('/'):
            names = sorted(n for n in os.listdir(path) if not n.startswith('.'))
            data = json.dumps(names).encode()
            self.send_response(200)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(data)))
            self.end_headers()
            if not head_only:
                self.wfile.write(data)
            return
        if not path or not os.path.isfile(path):
            self.send_error(404)
            return
        size = os.path.getsize(path)
        range_header = self.headers.get('Range')
        start, end, status = 0, size - 1, 200
        if range_header:
            m = re.match(r'bytes=(\d*)-(\d*)$', range_header.strip())
            if not m:
                self.send_error(400)
                return
            if m.group(1):
                start = int(m.group(1))
                end = min(int(m.group(2)) if m.group(2) else size - 1, size - 1)
            else:  # suffix: the last n bytes
                start = max(size - int(m.group(2)), 0)
            if start >= size:
                self.send_response(416)
                self.send_header('Content-Range', f'bytes */{size}')
                self.send_header('Content-Length', '0')
                self.end_headers()
                return
            status = 206
        length = end - start + 1
        self.send_response(status)
        self.send_header('Accept-Ranges', 'bytes')
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Length', str(length))
        if status == 206:
            self.send_header('Content-Range', f'bytes {start}-{end}/{size}')
        self.end_headers()
        if head_only:
            return
        chunk_size = 1 << 16 if LINE else 1 << 20
        try:
            with open(path, 'rb') as f:
                f.seek(start)
                rest = length
                while rest > 0:
                    chunk = f.read(min(rest, chunk_size))
                    if not chunk:
                        break
                    if LINE:
                        LINE.send(len(chunk))
                    self.wfile.write(chunk)
                    rest -= len(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass  # the client gave up (seeking)

    def log_message(self, fmt, *args):
        sys.stderr.write('%.3f %s %s Range=%s\n' % (time.time(), self.command, self.path, self.headers.get('Range')))


if __name__ == '__main__':
    print(f'Range server: {ROOT} at http://{ARGS.address}:{ARGS.port}/', flush=True)
    for n, pf in SHARES.items():
        print(f'  /{n}/ -> {pf}', flush=True)
    if MBIT or ARGS.latency or ARGS.pause:
        print(f'  throttled: {MBIT or "-"} Mbit/s in total, latency {ARGS.latency:.0f} ms per request'
              + (f', pause {ARGS.pause:.0f} ms every {ARGS.pause_every:g} s' if ARGS.pause else ''), flush=True)
    http.server.ThreadingHTTPServer((ARGS.address, ARGS.port), RangeHandler).serve_forever()
