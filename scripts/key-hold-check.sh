#!/bin/bash
# Mac app: holding an arrow key seeks faster and faster (Playback menu, key seeking). Real key events via CGEvent
# (the UI test run may not send any); the terminal needs Accessibility permission for that.
#
#     scripts/key-hold-check.sh            # build the app first (build/dd-mac), medium build/seek/long.mkv
set -euo pipefail
cd "$(dirname "$0")/.."
APP=$(ls -d build/dd-mac/Build/Products/Debug/*.app | head -1)
MEDIUM=${1:-$PWD/build/seek/long.mkv}
mkdir -p build/hold
swiftc -O -o build/hold/hold scripts/hold/hold.swift
# "-setup-hints aus": the app's argument value
"$APP/Contents/MacOS/$(basename "$APP" .app)" -open "$MEDIUM" -control-port 47899 -control-token t \
  -setup-hints aus > build/hold/app.log 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null' EXIT
sleep 6
osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"
sleep 1
pos() { sleep 1.1; curl -s -H "Authorization: Bearer t" http://127.0.0.1:47899/api/v2/state | python3 -c 'import json,sys; print(json.load(sys.stdin)["position"])'; }
failed=0
a=$(pos); build/hold/hold 124 3 >/dev/null; b=$(pos)
python3 -c "import sys; d=$b-$a; print('hold right 3 s: %+.1f s' % d, 'ok' if d > 50 else 'FAILED'); sys.exit(0 if d > 50 else 1)" || failed=1
build/hold/hold 123 3 >/dev/null; c=$(pos)
python3 -c "import sys; d=$c-$b; print('hold left 3 s: %+.1f s' % d, 'ok' if d < -50 else 'FAILED'); sys.exit(0 if d < -50 else 1)" || failed=1
build/hold/hold 124 0.1 >/dev/null; e=$(pos)
python3 -c "import sys; d=$e-$c; print('tap right: %+.1f s' % d, 'ok' if 8 < d < 14 else 'FAILED'); sys.exit(0 if 8 < d < 14 else 1)" || failed=1
exit $failed
