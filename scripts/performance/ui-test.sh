#!/bin/bash
# App in the tvOS simulator against a real server of its own: performance check from the settings, playback log over a slow line.
#
#   scripts/performance/ui-test.sh SIMULATOR_ID DERIVED_DATA VIDEO_FILE [RESULT_BUNDLE]
# Build first: xcodebuild -scheme Cinevia-tvOS -destination 'generic/platform=tvOS Simulator' -derivedDataPath … build-for-testing
set -euo pipefail
cd "$(dirname "$0")/../.."
SERVER=Dependencies/cinevia/.build/debug/cinevia-server
W=$(mktemp -d "${TMPDIR:-/tmp}/performance-ui.XXXXXX"); PIDS=()
trap 'for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done; rm -rf "$W"' EXIT
PORT=$((20000 + RANDOM % 20000))
mkdir -p "$W/films"
head -c 400000000 /dev/urandom > "$W/films/Noise (2000).mkv"
cp "$3" "$W/films/Film (2001).${3##*.}"
TOKEN=$("$SERVER" token create --data "$W/data" --name ui --permissions read,play,manage,maintain,control | tail -1)
"$SERVER" start --source "$W/films" --data "$W/data" --address 127.0.0.1 --port $PORT --without-bonjour --without-tls > "$W/server.log" 2>&1 & PIDS+=($!)
for _ in $(seq 30); do curl -sf "http://127.0.0.1:$PORT/api/v2/health" > /dev/null && break; sleep 0.5; done
python3 scripts/performance/history.py "http://127.0.0.1:$PORT/api/v2" "$TOKEN"
python3 scripts/performance/throttle.py $((PORT + 1)) $PORT --mbit "${SLOW_MBIT:-2}" --after "${SLOW_AFTER_MB:-9}" & PIDS+=($!)
export TEST_RUNNER_CINEVIA_SERVER=http://127.0.0.1:$PORT TEST_RUNNER_CINEVIA_SLOW=http://127.0.0.1:$((PORT + 1)) TEST_RUNNER_CINEVIA_TOKEN=$TOKEN
[ -z "${OUT:-}" ] || export TEST_RUNNER_CINEVIA_OUT=$OUT          # keeps the exported files
[ -z "${LANGUAGE_CODE:-}" ] || export TEST_RUNNER_CINEVIA_LANGUAGE=$LANGUAGE_CODE
xcodebuild test-without-building -project Cinevia.xcodeproj -scheme Cinevia-tvOS -destination "platform=tvOS Simulator,id=$1" -derivedDataPath "$2" \
  -collect-test-diagnostics never -only-testing:Cinevia-tvOS-UITests/PerformanceTests${ONLY:+/$ONLY} ${4:+-resultBundlePath "$4"}
