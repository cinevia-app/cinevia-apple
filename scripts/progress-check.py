#!/usr/bin/env python3
"""Check continue watching across two devices against a real server (PUT/GET /progress, 409; server protocol v2).

    scripts/progress-check.py --server https://<pi>:48443 --state-file <file> \
        --code-command "ssh <pi> 'grep Pairing /tmp/cinevia-server-new.log | tail -1'" \
        --first tit-270 --second tit-655 step1|step2|delete

On the first run the script pairs two devices ("Progress check A/B", platform script) via POST /pairing; it reads the
code with --code-command from the server's log (the server logs the line "Pairing <id>: ... Code <n>"). The tokens
only end up in --state-file (mode 0600), never on stdout.

  step1   A reports the first episode halfway through; an older state from A gives 409 with `current`; B reads A's
          state, reports further, A sees B's state (device B in device_id)
  step2   B reports the first episode finished (watched), the second stays without a state
  delete  DELETE /progress for both episodes (initial state)
"""
import argparse, json, os, re, ssl, subprocess, sys, time, urllib.request, urllib.error
from datetime import datetime, timezone, timedelta

CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE


def now(offset=0):
    return (datetime.now(timezone.utc) + timedelta(seconds=offset)).strftime("%Y-%m-%dT%H:%M:%SZ")


def request(base, method, path, token=None, body=None):
    data = json.dumps(body).encode() if body is not None else None
    r = urllib.request.Request(base + "/api/v2" + path, data=data, method=method)
    if token:
        r.add_header("Authorization", "Bearer " + token)
    if data is not None:
        r.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=20) as a:
            raw = a.read()
            return a.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as f:
        raw = f.read()
        try:
            return f.code, json.loads(raw)
        except ValueError:
            return f.code, raw.decode(errors="replace")


def pair(base, name, code_command):
    s, v = request(base, "POST", "/pairing", body={"device_name": name, "device_kind": "script", "platform": "script"})
    if s not in (200, 201, 202):
        sys.exit(f"POST /pairing {s}: {v}")
    vid = v["id"]
    code = None
    for _ in range(10):
        line = subprocess.run(code_command, shell=True, capture_output=True, text=True).stdout
        m = re.search(r"Pairing " + re.escape(vid) + r":.*Code (\d+)", line)
        if m:
            code = m.group(1)
            break
        time.sleep(1)
    if not code:
        sys.exit(f"Code for {vid} not found in the log")
    s, e = request(base, "POST", f"/pairing/{vid}/confirm", body={"code": code})
    if s != 200:
        sys.exit(f"confirm {s}: {e}")
    return {"device": e["device_id"], "token": e["token"]}


def load_state(a):
    if os.path.exists(a.state_file):
        with open(a.state_file) as f:
            return json.load(f)
    z = {}
    for k, name in (("A", "Progress check A"), ("B", "Progress check B")):
        z[k] = pair(a.server, name, a.code_command)
    fd = os.open(a.state_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(z, f)
    return z


errors = []


def expect(text, condition):
    print(("ok    " if condition else "ERROR ") + "  " + text)
    if not condition:
        errors.append(text)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--server", required=True)
    p.add_argument("--state-file", required=True)
    p.add_argument("--code-command", required=True)
    p.add_argument("--first", required=True)
    p.add_argument("--second", required=True)
    p.add_argument("--duration", type=float, default=2700)
    p.add_argument("step", choices=["step1", "step2", "delete"])
    a = p.parse_args()
    z = load_state(a)
    A, B = z["A"], z["B"]
    print(f"Devices: A = {A['device']}, B = {B['device']}")
    f1 = "/progress/" + a.first

    if a.step == "step1":
        s, v = request(a.server, "PUT", f1, A["token"], {"position": 1200, "duration": a.duration, "changed_at": now(-120)})
        expect(f"A reports {a.first} at 1200 s: {s}, device {v.get('device_id') if isinstance(v, dict) else v}",
               s == 200 and v.get("device_id") == A["device"] and v.get("watched") is False)
        s, v = request(a.server, "PUT", f1, A["token"], {"position": 300, "duration": a.duration, "changed_at": now(-3600)})
        cur = v.get("current", {}) if isinstance(v, dict) else {}
        expect(f"A reports an older state (1 h ago, 300 s): {s} {v.get('code') if isinstance(v, dict) else v}, current {cur.get('position')}",
               s == 409 and v.get("code") == "progress_stale" and cur.get("position") == 1200)
        s, v = request(a.server, "GET", f1, B["token"])
        expect(f"B reads {a.first}: {s}, {v.get('position')} s from {v.get('device_id')}",
               s == 200 and v.get("position") == 1200 and v.get("device_id") == A["device"])
        s, v = request(a.server, "PUT", f1, B["token"], {"position": 1500, "duration": a.duration, "changed_at": now(-60)})
        expect(f"B reports further at 1500 s: {s}, device {v.get('device_id')}", s == 200 and v.get("device_id") == B["device"])
        s, v = request(a.server, "GET", f1, A["token"])
        expect(f"A reads {a.first}: {s}, {v.get('position')} s from {v.get('device_id')}",
               s == 200 and v.get("position") == 1500 and v.get("device_id") == B["device"])
        s, v = request(a.server, "PUT", f1, A["token"], {"position": 1300, "duration": a.duration, "changed_at": now(-90)})
        expect(f"A reports a state between the two (90 s ago): {s}, current {v.get('current', {}).get('position') if isinstance(v, dict) else v}",
               s == 409)
        s, v = request(a.server, "GET", "/progress/" + a.second, A["token"])
        expect(f"{a.second} without a state: {s}", s == 404)
    elif a.step == "step2":
        s, v = request(a.server, "PUT", f1, B["token"], {"position": a.duration - 30, "duration": a.duration, "changed_at": now(-10)})
        expect(f"B reports {a.first} at {a.duration - 30:.0f} s (over 92 %): {s}, watched {v.get('watched')}",
               s == 200 and v.get("watched") is True)
        s, v = request(a.server, "GET", "/progress?watched=true&limit=500", A["token"])
        ids = [e["title_id"] for e in v.get("items", [])]
        expect(f"A sees {a.first} under watched=true", a.first in ids)
    else:
        for t in (a.first, a.second):
            s, _ = request(a.server, "DELETE", "/progress/" + t, A["token"])
            expect(f"DELETE {t}: {s}", s in (204, 404))
    print("RESULT " + ("good" if not errors else f"{len(errors)} errors"))
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
