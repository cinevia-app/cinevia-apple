#!/bin/bash
# Demo server for store images and app checks: the example server from the submodule (CineviaMCP,
# mcp-example-server --demo) with the made-up catalog from scripts/demo/catalog.json, generated posters
# (scripts/demo-poster.py) and the synthetic test media (the submodule's test media script) as playable bytes.
#
#   scripts/demo-server.sh                    # foreground, http://127.0.0.1:8799, token "demo"
#   scripts/demo-server.sh --background       # in the background; log and PID in build/demo/
#   scripts/demo-server.sh --stop             # stop the background server
#   DEMO_PORT=8800 DEMO_HOST=0.0.0.0 DEMO_TOKEN=secret scripts/demo-server.sh
#   DEMO_SYNTHETIC=1600 DEMO_PORT=8797 scripts/demo-server.sh --background
#                                               # synthetic titles instead of the demo catalog (load test, stutter
#                                               # measurement: 1600 = 600 movies and 50 series of 20 episodes, about 660
#                                               # tiles, without posters); own PID file, runs next to the demo server;
#                                               # --stop with the same variable
#   DEMO_RATE_LIMIT=2 DEMO_SYNTHETIC=1600 DEMO_PORT=8796 scripts/demo-server.sh --background
#                                               # request limit like on the server (default 20 per second): with 2 the
#                                               # app gets 429 while loading and has to wait for Retry-After; own PID file
#   DEMO_WITHOUT_TESSERACT=1 DEMO_PORT=8786 scripts/demo-server.sh --background
#                                               # demo catalog, but the simulated converter reports missing: tesseract
#                                               # (recognizing subtitles waits); own PID file
#   DEMO_POSTER_ORIGIN=1 DEMO_PORT=8788 scripts/demo-server.sh --background
#                                               # demo catalog, but tit-2006 and tit-2003 without a poster: the example
#                                               # server takes the image of their candidate (poster_origin candidate,
#                                               # image credit), see demo-poster.py; own folder build/demo/origin and own
#                                               # PID file (PosterOriginTests)
#
# The demo catalog runs with the simulated converter (server session 48): it recognizes subtitles (tit-2001 has the
# image tracks 3 VobSub ger and 4 PGS eng in the catalog) and stores track 10001; errors and the checklist carry the
# server's codes. Backdrops (tit-2001, tit-2002) come from the example server's backdrop tool.
# Candidates of the matching (tit-2006) carry year, original title, source and reasons; demo-poster.py stores their
# images under build/demo/candidates/ (one on purpose without an image), the example server (1172964) then names the
# image.
#
# With the app: -server http://127.0.0.1:8799 -server-token demo (UI tests: TEST_RUNNER_CINEVIA_SERVER/_TOKEN).
# The server keeps everything in memory: progress, matching and pairings are back as in the catalog after a restart.
# Needs swift, python3 with Pillow and ffmpeg/ffprobe (only on the first run, for the test media).
set -euo pipefail
cd "$(dirname "$0")/.."

PORT=${DEMO_PORT:-8799}
HOST=${DEMO_HOST:-127.0.0.1}
TOKEN=${DEMO_TOKEN:-demo}
FOLDER=build/demo
SYN=${DEMO_SYNTHETIC:-}
RATE_LIMIT=${DEMO_RATE_LIMIT:-}
WITHOUT_TESS=${DEMO_WITHOUT_TESSERACT:-}
ORIGIN=${DEMO_POSTER_ORIGIN:-}
SUFFIX="${SYN:+-synthetic}${RATE_LIMIT:+-rate-limit}${WITHOUT_TESS:+-without-tesseract}${ORIGIN:+-origin}"
PID="$FOLDER/server$SUFFIX.pid"
LOG="$FOLDER/server$SUFFIX.log"
# Catalog, posters, candidates and backdrops; test media and the built server stay shared in $FOLDER
CATALOG="$FOLDER${ORIGIN:+/origin}"
MEDIA="$FOLDER/test_media"
# Submodule paths and tools
MCP=Dependencies/cinevia/CineviaMCP
CHECKS=Dependencies/cinevia/check

if [ "${1:-}" = "--stop" ]; then
    [ -f "$PID" ] && kill "$(cat "$PID")" 2>/dev/null && echo "Demo server stopped"
    rm -f "$PID"
    exit 0
fi

mkdir -p "$FOLDER"
# Generate the test media once (about 70 MB, 12 s); outside the submodule so that it stays clean
if ! ls "$MEDIA"/*.expected.json >/dev/null 2>&1 || [ ! -f "$MEDIA/h264-1080p23976-sdr.mkv" ]; then
    echo "Generating test media …"
    python3 "$CHECKS/tools/test_media.py" generate --target "$MEDIA" >"$FOLDER/test_media.log" 2>&1 \
        || { echo "Test media failed, see $FOLDER/test_media.log"; exit 1; }
fi
mkdir -p "$CATALOG"
# The example server reads <folder>/catalog.json
cp scripts/demo/catalog.json "$CATALOG/catalog.json"
python3 scripts/demo-poster.py --catalog "$CATALOG/catalog.json" --target "$CATALOG/poster" --candidates "$CATALOG/candidates" ${ORIGIN:+--origin}
# Made-up backdrops from the example server's tool (created by hand before)
rm -rf "$CATALOG/backdrop"
python3 "$MCP/scripts/demo-backdrop.py" "$CATALOG" tit-2001 tit-2002 >/dev/null
swift build --package-path "$MCP" --scratch-path "$FOLDER/swift" --product mcp-example-server -c release >"$FOLDER/build.log" 2>&1 \
    || { echo "Build failed, see $FOLDER/build.log"; exit 1; }
SERVER="$FOLDER/swift/release/mcp-example-server"
ARGS=(--host "$HOST" --port "$PORT" --token "$TOKEN" --test-media "$MEDIA" --demo "$CATALOG" --converter-demo)
[ -n "$WITHOUT_TESS" ] && ARGS+=(--converter-without-tesseract)
[ -n "$SYN" ] && ARGS=(--host "$HOST" --port "$PORT" --token "$TOKEN" --synthetic "$SYN")
[ -n "$RATE_LIMIT" ] && ARGS+=(--requests-per-second "$RATE_LIMIT")

# Ready as soon as /server answers: protocol v2, or v1 while the submodule still serves only that
ready() {
    curl -fs "http://127.0.0.1:$PORT/api/v2/server" >/dev/null 2>&1 || curl -fs "http://127.0.0.1:$PORT/api/v1/server" >/dev/null 2>&1
}

if [ "${1:-}" = "--background" ]; then
    [ -f "$PID" ] && kill "$(cat "$PID")" 2>/dev/null || true
    "$SERVER" "${ARGS[@]}" >/dev/null 2>"$LOG" &
    echo $! >"$PID"
    for _ in $(seq 1 50); do
        ready && break
        sleep 0.2
    done
    ready || { echo "Server does not answer, see $LOG"; exit 1; }
    # If another process answers on the port (bind failed), ours is already gone
    kill -0 "$(cat "$PID")" 2>/dev/null || { echo "Server exited (port $PORT in use?), see $LOG"; rm -f "$PID"; exit 1; }
    echo "Demo server running: http://$HOST:$PORT (token $TOKEN, PID $(cat "$PID"), log $LOG)"
else
    echo "Demo server: http://$HOST:$PORT (token $TOKEN), stop with Ctrl-C"
    exec "$SERVER" "${ARGS[@]}"
fi
