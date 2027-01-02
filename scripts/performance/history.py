#!/usr/bin/env python3
"""Fills a test server with earlier checks and playbacks, so that curves, log and export have something to show.

    scripts/performance/history.py http://127.0.0.1:PORT/api/v2 TOKEN
"""
import datetime
import json
import sys
import time
import urllib.request

BASE, TOKEN = sys.argv[1], sys.argv[2]
NOW = datetime.datetime.now(datetime.timezone.utc)


def call(method, path, body=None):
    r = urllib.request.Request(BASE + path, method=method, data=json.dumps(body).encode() if body else None,
                               headers={"Authorization": "Bearer " + TOKEN, "Content-Type": "application/json"})
    with urllib.request.urlopen(r, timeout=10) as a:
        return json.load(a)


def probe(speed):
    seconds = [round(speed * f, 1) for f in (0.7, 1, 1.02, 0.97, 0.88, 1.01, 1, 0.99, 1.03, 0.95, 1, 1)]
    return {"average_mbit": speed, "worst_second_mbit": min(seconds[1:]), "seconds": 12, "bytes": int(speed * 1.5e6), "idle_ms": 1.4,
            "loaded_ms": 3.1, "jitter_ms": 0.3, "interrupted": False, "per_second_mbit": seconds}


def player(link):
    return {"model": "AppleTV14,1", "system": "tvOS 27.0", "link": link, "away": False, "thermal": "nominal", "decodes_4k": True,
            "matches_frame_rate": True, "hdr": True, "audio_output": "HDMI", "audio_channels": 6}


for _ in range(60):
    titles = call("GET", "/titles?limit=20")["items"]
    if titles:
        break
    time.sleep(0.5)
film = next((t["id"] for t in titles if t["title"] == "Film"), titles[0]["id"] if titles else None)

for network, disk, link in ((96, 1500, "wifi"), (310, 1480, "wifi"), (930, 420, "wired"), (934, 1510, "wired")):
    call("POST", "/performance/reports", {"kind": "check", "check": {
        "machine": {"model": "Raspberry Pi 5", "cores": 4, "memory_total": 8e9, "memory_available": 5.5e9, "temperature_celsius": 46, "own_cpu_percent": 3,
                    "foreign_cpu_percent": 5, "network": {"name": "eth0", "wireless": False, "speed_mbit": 1000},
                    "disks": [{"source_id": "s1", "name": "=Films & Series", "reachable": True, "network_drive": False, "raid": "raid1", "usb_mbit": 5000, "free_bytes": 2.1e12}],
                    "background": [], "playback_running": False, "container": False},
        "disks": [{"source_id": "s1", "name": "=Films & Series", "sequential_mbit": disk, "slowest_mbit": disk * 0.8, "seek_ms": 9.5, "seek_ms_max": 22,
                   "first_access_ms": 12, "uncached": True}],
        "network": probe(network), "film": probe(min(network, disk) * 0.97), "player": player(link),
        "demands": [{"kind": "dvd", "average_mbit": 7, "peak_mbit": 12, "films": 200}, {"kind": "bluray", "average_mbit": 39, "peak_mbit": 67, "films": 800},
                    {"kind": "uhd", "average_mbit": 90, "peak_mbit": 177, "films": 150}]}})

for hours, stalls in ((50, 3), (26, 0), (5, 1), (2, 0)):
    at = NOW - datetime.timedelta(hours=hours)
    call("POST", "/performance/reports", {"kind": "playback", "playback": {
        "title_id": film, "started_at": at.strftime("%Y-%m-%dT%H:%M:%SZ"), "seconds": 5400, "start_ms": 420, "average_mbit": 61.2, "dropped_frames": 0,
        "demand": {"kind": "uhd", "average_mbit": 62, "peak_mbit": 110, "films": 1}, "player": player("wifi" if stalls else "wired"), "more_stalls": 0,
        "stalls": [{"at": (at + datetime.timedelta(minutes=9 * (i + 1))).strftime("%Y-%m-%dT%H:%M:%SZ"), "position": 540.0 * (i + 1), "seconds": 2.4, "cause": "wifi" if i != 1 else "disk_foreign",
                    "background": [], "samples": [{"position": 540.0 * (i + 1) - 5 + n, "received_mbit": 30 - 5 * n, "network_buffer_mb": 20 - 5 * n, "picture_lead": 1.5} for n in range(5)]}
                   for i in range(stalls)]}})
