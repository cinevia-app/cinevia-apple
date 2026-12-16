#!/bin/bash
# Store-Bilder fuer macOS ohne UI-Test (der braucht den Automation Mode): die Debug-App gegen den Demo-Server starten,
# ueber ihre Steuerung navigieren (wie StoreBilderTests) und das Fenster mit `bildschirmfoto` holen; auf 2880 x 1800.
#
#   werkzeuge/screenshots-mac.sh              # de und en, Ablage ~/Projekte/store-bilder/macos/<sprache>/
#   SPRACHEN=de ABLAGE=/tmp/bilder werkzeuge/screenshots-mac.sh
#   NUR_SERVER=1 werkzeuge/screenshots-mac.sh   # nur Pruefbilder Server-Bildschirm und Koppeln, Ablage .../macos-pruefen/
set -uo pipefail
cd "$(dirname "$0")/.."
SPRACHEN=${SPRACHEN:-"de en"}
ABLAGE=${ABLAGE:-$HOME/Projekte/store-bilder}
PORT=47941; TOKEN=storebilder-mac
SERIE=ser-n-hafenamt-lindholm; FOLGE=tit-2102; FILM=tit-2004
werkzeuge/demo-server.sh --hintergrund >/dev/null || exit 1
DD=build/dd-store-mac
xcodebuild build -project Cinevia.xcodeproj -scheme Cinevia-macOS -configuration Debug -derivedDataPath "$DD" \
    CODE_SIGNING_ALLOWED=NO >build/screenshots-mac-bau.log 2>&1 || { echo "Bauen fehlgeschlagen (build/screenshots-mac-bau.log)"; exit 1; }
APP=$DD/Build/Products/Debug/Cinevia.app
codesign -s - --force --deep "$APP" >/dev/null 2>&1
U=http://127.0.0.1:$PORT/api/v1
steuere() { curl -s -m 40 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$1" "$U/ansicht"; }
bild() {   # datei
    curl -s -m 40 -H "Authorization: Bearer $TOKEN" -o "$1" "$U/bildschirmfoto" && sips -z 1800 2880 "$1" >/dev/null
    echo "   $(basename "$1"): $(sips -g pixelWidth -g pixelHeight "$1" | awk '/pixel/ {printf "%s ", $2}')"
}
fehler=0
if [ -n "${NUR_SERVER:-}" ]; then
    for s in $SPRACHEN; do
        aus=$ABLAGE/macos-pruefen/$s; mkdir -p "$aus"
        "$APP/Contents/MacOS/Cinevia" -AppleLanguages "($s)" -ohne-server -einrichtung-hinweise aus -fernsteuerung-plakette aus \
            -steuerung-port $PORT -steuerung-token $TOKEN >build/screenshots-mac-server-$s.log 2>&1 &
        PID=$!
        for _ in $(seq 1 60); do nc -z 127.0.0.1 $PORT 2>/dev/null && break; perl -e 'select(undef,undef,undef,0.5)'; done
        [ "$(steuere '{"bildschirm":"server"}')" = 200 ] || fehler=1; perl -e 'select(undef,undef,undef,4)'
        bild "$aus/server.png"
        # Koppel-Bereich (Engine 56): mit dem Demo-Server verbinden und Kopplung anfragen
        post() { curl -s -m 40 -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' -d "$2" "$U/$1"; }
        [ "$(post server '{"adresse":"http://127.0.0.1:8799"}')" = 200 ] || fehler=1
        [ "$(post server/kopplung '{}')" = 200 ] || fehler=1; perl -e 'select(undef,undef,undef,3)'
        bild "$aus/koppeln.png"
        kill $PID 2>/dev/null; wait $PID 2>/dev/null
    done
    exit $fehler
fi
for s in $SPRACHEN; do
    aus=$ABLAGE/macos/$s; rm -rf "$aus"; mkdir -p "$aus"
    sprache=$s; [ "$s" = en ] && sprache=en
    "$APP/Contents/MacOS/Cinevia" -AppleLanguages "($sprache)" -AppleLocale "${s}_$( [ "$s" = de ] && echo DE || echo US)" \
        -app.startseite start -einrichtung-hinweise aus -fernsteuerung-plakette aus -server http://127.0.0.1:8799 -server-token demo \
        -steuerung-port $PORT -steuerung-token $TOKEN >build/screenshots-mac-$s.log 2>&1 &
    PID=$!
    for _ in $(seq 1 60); do nc -z 127.0.0.1 $PORT 2>/dev/null && break; perl -e 'select(undef,undef,undef,0.5)'; done
    perl -e 'select(undef,undef,undef,8)'                       # Poster laden
    bild "$aus/01-start.png"
    [ "$(steuere '{"aktivieren":"bereich:bibliothek"}')" = 200 ] || fehler=1; perl -e 'select(undef,undef,undef,6)'
    bild "$aus/02-bibliothek.png"
    [ "$(steuere "{\"aktivieren\":\"titel:$FILM\"}")" = 200 ] || fehler=1; perl -e 'select(undef,undef,undef,4)'
    bild "$aus/03-film.png"
    steuere '{"bildschirm":"mediathek"}' >/dev/null; steuere '{"aktivieren":"bereich:bibliothek"}' >/dev/null
    [ "$(steuere "{\"aktivieren\":\"serie:$SERIE\"}")" = 200 ] || fehler=1; perl -e 'select(undef,undef,undef,4)'
    bild "$aus/04-serie.png"
    [ "$(steuere '{"bildschirm":"einstellungen"}')" = 200 ] || fehler=1; perl -e 'select(undef,undef,undef,3)'
    bild "$aus/05-einstellungen.png"
    kill $PID 2>/dev/null; wait $PID 2>/dev/null
done
exit $fehler
