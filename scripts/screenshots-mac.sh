#!/bin/bash
# Store screenshots for macOS without a UI test (that needs Automation Mode): start the debug app against the demo
# server, navigate through its control API (like StoreScreenshotsTests) and fetch the window with `screenshot`;
# scaled to 2880 x 1800.
#
#   scripts/screenshots-mac.sh              # de and en, output ~/Projekte/store-bilder/macos/<language>/  # language-check: german-data (existing folder)
#   LANGUAGES=de OUTPUT=/tmp/images scripts/screenshots-mac.sh
#   SERVER_ONLY=1 scripts/screenshots-mac.sh   # only check images of the server screen and pairing, output .../macos-check/
#
# The element ids for `activate` (section:library, title:<id>, series:<id>) are the app's view ids as the app
# names them; the values "off" of -setup-hints and -remote-control-badge are the app's argument values.
set -uo pipefail
cd "$(dirname "$0")/.."
LANGUAGES=${LANGUAGES:-"de en"}
OUTPUT=${OUTPUT:-$HOME/Projekte/store-bilder}  # language-check: german-data (existing folder)
PORT=47941; TOKEN=store-screenshots-mac
SERIES=ser-n-hafenamt-lindholm; EPISODE=tit-2102; FILM=tit-2004
scripts/demo-server.sh --background >/dev/null || exit 1
DD=build/dd-store-mac
xcodebuild build -project Cinevia.xcodeproj -scheme Cinevia-macOS -configuration Debug -derivedDataPath "$DD" \
    CODE_SIGNING_ALLOWED=NO >build/screenshots-mac-build.log 2>&1 || { echo "Build failed (build/screenshots-mac-build.log)"; exit 1; }
APP=$DD/Build/Products/Debug/Cinevia.app
codesign -s - --force --deep "$APP" >/dev/null 2>&1
U=http://127.0.0.1:$PORT/api/v2
navigate() { curl -s -m 40 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$1" "$U/view"; }
shot() {   # file
    curl -s -m 40 -H "Authorization: Bearer $TOKEN" -o "$1" "$U/screenshot" && sips -z 1800 2880 "$1" >/dev/null
    echo "   $(basename "$1"): $(sips -g pixelWidth -g pixelHeight "$1" | awk '/pixel/ {printf "%s ", $2}')"
}
failed=0
if [ -n "${SERVER_ONLY:-}" ]; then
    for s in $LANGUAGES; do
        out=$OUTPUT/macos-check/$s; mkdir -p "$out"
        "$APP/Contents/MacOS/Cinevia" -AppleLanguages "($s)" -without-server -setup-hints off -remote-control-badge off \
            -control-port $PORT -control-token $TOKEN >build/screenshots-mac-server-$s.log 2>&1 &
        PID=$!
        for _ in $(seq 1 60); do nc -z 127.0.0.1 $PORT 2>/dev/null && break; perl -e 'select(undef,undef,undef,0.5)'; done
        [ "$(navigate '{"screen":"server"}')" = 200 ] || failed=1; perl -e 'select(undef,undef,undef,4)'
        shot "$out/server.png"
        # Pairing area (Engine 56): connect to the demo server and request pairing
        post() { curl -s -m 40 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$2" "$U/$1"; }
        [ "$(post server '{"address":"http://127.0.0.1:8799"}')" = 200 ] || failed=1
        [ "$(post server/pairing '{}')" = 200 ] || failed=1; perl -e 'select(undef,undef,undef,3)'
        shot "$out/pairing.png"
        kill $PID 2>/dev/null; wait $PID 2>/dev/null
    done
    exit $failed
fi
for s in $LANGUAGES; do
    out=$OUTPUT/macos/$s; rm -rf "$out"; mkdir -p "$out"
    "$APP/Contents/MacOS/Cinevia" -AppleLanguages "($s)" -AppleLocale "${s}_$( [ "$s" = de ] && echo DE || echo US)" \
        -app.home start -setup-hints off -remote-control-badge off -server http://127.0.0.1:8799 -server-token demo \
        -control-port $PORT -control-token $TOKEN >build/screenshots-mac-$s.log 2>&1 &
    PID=$!
    for _ in $(seq 1 60); do nc -z 127.0.0.1 $PORT 2>/dev/null && break; perl -e 'select(undef,undef,undef,0.5)'; done
    perl -e 'select(undef,undef,undef,8)'                       # load posters
    shot "$out/01-start.png"
    [ "$(navigate '{"activate":"section:library"}')" = 200 ] || failed=1; perl -e 'select(undef,undef,undef,6)'
    shot "$out/02-library.png"
    [ "$(navigate "{\"activate\":\"title:$FILM\"}")" = 200 ] || failed=1; perl -e 'select(undef,undef,undef,4)'
    shot "$out/03-film.png"
    navigate '{"screen":"library"}' >/dev/null; navigate '{"activate":"section:library"}' >/dev/null
    [ "$(navigate "{\"activate\":\"series:$SERIES\"}")" = 200 ] || failed=1; perl -e 'select(undef,undef,undef,4)'
    shot "$out/04-series.png"
    [ "$(navigate '{"screen":"settings"}')" = 200 ] || failed=1; perl -e 'select(undef,undef,undef,3)'
    shot "$out/05-settings.png"
    kill $PID 2>/dev/null; wait $PID 2>/dev/null
done
exit $failed
