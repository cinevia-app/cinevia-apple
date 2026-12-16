#!/bin/bash
# Mac-App: Pfeiltaste halten spult beschleunigt (Menue Wiedergabe, TastenSpulen). Echte Tastenereignisse ueber
# CGEvent (der UI-Testlauf darf keine schicken); das Terminal braucht dafuer Bedienungshilfen.
#
#     werkzeuge/tasten-halten-pruefen.sh            # App vorher bauen (build/dd-mac), Medium build/spulen/lang.mkv
set -euo pipefail
cd "$(dirname "$0")/.."
APP=$(ls -d build/dd-mac/Build/Products/Debug/*.app | head -1)
MEDIUM=${1:-$PWD/build/spulen/lang.mkv}
mkdir -p build/halten
swiftc -O -o build/halten/halten werkzeuge/halten/halten.swift
"$APP/Contents/MacOS/$(basename "$APP" .app)" -oeffnen "$MEDIUM" -steuerung-port 47899 -steuerung-token t \
  -einrichtung-hinweise aus > build/halten/app.log 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null' EXIT
sleep 6
osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"
sleep 1
pos() { sleep 1.1; curl -s -H "Authorization: Bearer t" http://127.0.0.1:47899/api/v1/zustand | python3 -c 'import json,sys; print(json.load(sys.stdin)["position"])'; }
fehler=0
a=$(pos); build/halten/halten 124 3 >/dev/null; b=$(pos)
python3 -c "import sys; d=$b-$a; print('Halten rechts 3 s: %+.1f s' % d, 'ok' if d > 50 else 'FEHLER'); sys.exit(0 if d > 50 else 1)" || fehler=1
build/halten/halten 123 3 >/dev/null; c=$(pos)
python3 -c "import sys; d=$c-$b; print('Halten links 3 s: %+.1f s' % d, 'ok' if d < -50 else 'FEHLER'); sys.exit(0 if d < -50 else 1)" || fehler=1
build/halten/halten 124 0.1 >/dev/null; e=$(pos)
python3 -c "import sys; d=$e-$c; print('Tipp rechts: %+.1f s' % d, 'ok' if 8 < d < 14 else 'FEHLER'); sys.exit(0 if 8 < d < 14 else 1)" || fehler=1
exit $fehler
