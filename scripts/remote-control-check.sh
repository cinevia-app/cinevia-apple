#!/bin/bash
# iPhone as the remote of an Apple TV, both in the simulator and in demo mode: starts the app in the tvOS simulator as the
# device to be controlled, then runs App/UITests-iOS/RemoteControlTests by touch. No server, no real device.
#
#   scripts/remote-control-check.sh                 # builds what is missing, about 3 minutes
#   scripts/remote-control-check.sh --no-build      # uses build/sim-ios and build/sim-tv as they are
#   PHONE="iPhone 17" TV="Apple TV 4K (3rd generation)" JOBS=6 scripts/remote-control-check.sh
#
# Screenshots: build/remote-control-check.xcresult. Shuts down only the simulators it has started itself.
set -euo pipefail
cd "$(dirname "$0")/.."
PHONE=${PHONE:-iPhone 17}
TV=${TV:-Apple TV 4K (3rd generation)}
JOBS=${JOBS:-6}
PORT=${PORT:-47893}
TOKEN=remote_check
ID=software.juergenkoller.cinevia

udid() { xcrun simctl list devices available -j | python3 -c '
import json, sys
print(next(d["udid"] for l in json.load(sys.stdin)["devices"].values() for d in l if d["name"] == sys.argv[1]))' "$1"; }
booted() { xcrun simctl list devices booted | grep -q "$1"; }
phone=$(udid "$PHONE")
tv=$(udid "$TV")

if [ "${1:-}" != "--no-build" ]; then
  xcodebuild -project Cinevia.xcodeproj -scheme Cinevia-tvOS -destination "id=$tv" -derivedDataPath build/sim-tv -jobs "$JOBS" -quiet build
  xcodebuild -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination "id=$phone" -derivedDataPath build/sim-ios -jobs "$JOBS" -quiet build-for-testing
fi

started=()
watcher=
finish() {
  [ -z "$watcher" ] || kill "$watcher" 2>/dev/null || true
  xcrun simctl terminate "$tv" $ID 2>/dev/null || true
  for d in ${started[@]+"${started[@]}"}; do xcrun simctl shutdown "$d" || true; done
}
trap finish EXIT
for d in "$tv" "$phone"; do
  booted "$d" || { xcrun simctl boot "$d"; started+=("$d"); }
  xcrun simctl bootstatus "$d" >/dev/null
done

xcrun simctl install "$tv" build/sim-tv/Build/Products/Debug-appletvsimulator/Cinevia.app
app=$(xcrun simctl launch --terminate-running-process "$tv" $ID -without-server -setup-hints off -restore off -profile-picker off \
  -control-port "$PORT" -control-token $TOKEN -control-lan -pairing-pin-file remote-pin)
app=${app##*: }
api="http://127.0.0.1:$PORT"
for _ in $(seq 60); do curl -fs "$api/api/v2/health" >/dev/null && break; sleep 1; done
curl -fsS -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -d '{"activate":"demo"}' "$api/api/v2/view" >/dev/null

rm -rf build/remote-control-check.xcresult
code="$(xcrun simctl get_app_container "$tv" $ID data)/tmp/remote-pin"
rm -f "$code.quit"
# The test asks for the Apple TV side to go off
# Directly: on a busy machine `simctl terminate` took 55 s to reach the app, longer than the test waits.
(for _ in $(seq 600); do [ -e "$code.quit" ] && { kill -9 "$app"; break; }; sleep 1; done) >/dev/null 2>&1 &
watcher=$!
TEST_RUNNER_CINEVIA_REMOTE_CODE="$code" \
TEST_RUNNER_CINEVIA_REMOTE_API="$api" TEST_RUNNER_CINEVIA_REMOTE_TOKEN=$TOKEN \
  xcodebuild test-without-building -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination "id=$phone" \
  -derivedDataPath build/sim-ios -resultBundlePath build/remote-control-check.xcresult \
  -only-testing:Cinevia-iOS-UITests/RemoteControlTests -collect-test-diagnostics never
