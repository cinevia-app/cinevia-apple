#!/bin/bash
# Demo-Server fuer Store-Bilder und App-Pruefung: der Beispielserver aus dem Submodul (FilmhortMCP,
# mcp-beispielserver --demo) mit dem frei erfundenen Katalog aus werkzeuge/demo/katalog.json, erzeugten Postern
# (werkzeuge/demo-poster.py) und den synthetischen Testmedien (pruefen/testmedien.sh) als abspielbare Bytes.
#
#   werkzeuge/demo-server.sh                    # Vordergrund, http://127.0.0.1:8799, Token "demo"
#   werkzeuge/demo-server.sh --hintergrund      # im Hintergrund; Log und PID in build/demo/
#   werkzeuge/demo-server.sh --stopp            # Hintergrund-Server beenden
#   DEMO_PORT=8800 DEMO_HOST=0.0.0.0 DEMO_TOKEN=geheim werkzeuge/demo-server.sh
#   DEMO_SYNTHETISCH=1600 DEMO_PORT=8797 werkzeuge/demo-server.sh --hintergrund
#                                               # statt des Demo-Katalogs synthetische Titel (Lasttest, Ruckler-Messung:
#                                               # 1600 = 600 Filme und 50 Serien zu 20 Folgen, rund 660 Kacheln, ohne Poster);
#                                               # eigene PID-Datei, laeuft neben dem Demo-Server; --stopp mit derselben Variable
#   DEMO_GRENZE=2 DEMO_SYNTHETISCH=1600 DEMO_PORT=8796 werkzeuge/demo-server.sh --hintergrund
#                                               # Anfragegrenze wie am Server (Standard 20 je Sekunde): mit 2 bekommt die App
#                                               # beim Laden 429 und muss Retry-After abwarten; eigene PID-Datei
#   DEMO_OHNE_TESSERACT=1 DEMO_PORT=8786 werkzeuge/demo-server.sh --hintergrund
#                                               # Demo-Katalog, aber der simulierte Umwandler meldet fehlt: tesseract
#                                               # (--umwandler-ohne-tesseract; Untertitel erkennen wartet); eigene PID-Datei
#   DEMO_POSTER_HERKUNFT=1 DEMO_PORT=8788 werkzeuge/demo-server.sh --hintergrund
#                                               # Demo-Katalog, aber tit-2006 und tit-2003 ohne Plakat: der Beispielserver
#                                               # nimmt das Bild ihres Kandidaten (poster_herkunft kandidat, Bildnachweis),
#                                               # siehe demo-poster.py --herkunft; eigener Ordner build/demo/herkunft und
#                                               # eigene PID-Datei (PosterHerkunftTests)
#
# Der Demo-Katalog laeuft mit --umwandler-demo (Server-Sitzung 48): ein simulierter Umwandler erkennt Untertitel
# (tit-2001 hat die Bildspuren 3 VobSub ger und 4 PGS eng, "bilduntertitel" in katalog.json) und legt die Spur
# 10001 ab; Fehler und Pruefliste tragen die Codes des Servers. Hintergruende (tit-2001, tit-2002) erzeugt
# FilmhortMCP/scripts/demo-hintergrund.py.
# Kandidaten der Zuordnung (tit-2006) tragen Jahr, Originaltitel, Quelle und Gruende; ihre Bilder legt demo-poster.py
# unter build/demo/kandidaten/ ab (einer bewusst ohne Bild), der Beispielserver (1172964) nennt dann `bild`.
#
# Mit der App: -server http://127.0.0.1:8799 -server-token demo (UI-Tests: TEST_RUNNER_FILMHORT_SERVER/_TOKEN).
# Der Server haelt alles im Speicher: Fortschritt, Zuordnung und Kopplungen sind nach dem Neustart wieder wie im Katalog.
# Braucht swift, python3 mit Pillow und ffmpeg/ffprobe (nur beim ersten Lauf fuer die Testmedien).
set -euo pipefail
cd "$(dirname "$0")/.."

PORT=${DEMO_PORT:-8799}
HOST=${DEMO_HOST:-127.0.0.1}
TOKEN=${DEMO_TOKEN:-demo}
ORDNER=build/demo
SYN=${DEMO_SYNTHETISCH:-}
GRENZE=${DEMO_GRENZE:-}
OHNE_TESS=${DEMO_OHNE_TESSERACT:-}
HERKUNFT=${DEMO_POSTER_HERKUNFT:-}
PID="$ORDNER/server${SYN:+-synthetisch}${GRENZE:+-grenze}${OHNE_TESS:+-ohne-tesseract}${HERKUNFT:+-herkunft}.pid"
LOG="$ORDNER/server${SYN:+-synthetisch}${GRENZE:+-grenze}${OHNE_TESS:+-ohne-tesseract}${HERKUNFT:+-herkunft}.log"
# Katalog, Poster, Kandidaten und Hintergruende; Testmedien und der gebaute Server bleiben gemeinsam in $ORDNER
KATALOG="$ORDNER${HERKUNFT:+/herkunft}"
MCP=Abhaengigkeiten/filmhort/FilmhortMCP
PRUEFEN=Abhaengigkeiten/filmhort/pruefen

if [ "${1:-}" = "--stopp" ]; then
    [ -f "$PID" ] && kill "$(cat "$PID")" 2>/dev/null && echo "Demo-Server beendet"
    rm -f "$PID"
    exit 0
fi

mkdir -p "$ORDNER"
# Testmedien einmal erzeugen (rund 70 MB, 12 s); ausserhalb des Submoduls, damit es sauber bleibt
if ! ls "$ORDNER"/testmedien/*.soll.json >/dev/null 2>&1 || [ ! -f "$ORDNER/testmedien/h264-1080p23976-sdr.mkv" ]; then
    echo "Testmedien erzeugen …"
    python3 "$PRUEFEN/werkzeuge/testmedien.py" erzeugen --ziel "$ORDNER/testmedien" >"$ORDNER/testmedien.log" 2>&1 \
        || { echo "Testmedien fehlgeschlagen, siehe $ORDNER/testmedien.log"; exit 1; }
fi
mkdir -p "$KATALOG"
cp werkzeuge/demo/katalog.json "$KATALOG/katalog.json"
python3 werkzeuge/demo-poster.py --katalog "$KATALOG/katalog.json" --ziel "$KATALOG/poster" --kandidaten "$KATALOG/kandidaten" ${HERKUNFT:+--herkunft}
# Hintergruende frei erfunden aus dem Werkzeug des Beispielservers (vorher von Hand angelegt)
rm -rf "$KATALOG/hintergrund"
python3 "$MCP/scripts/demo-hintergrund.py" "$KATALOG" tit-2001 tit-2002 >/dev/null
swift build --package-path "$MCP" --scratch-path "$ORDNER/swift" --product mcp-beispielserver -c release >"$ORDNER/bau.log" 2>&1 \
    || { echo "Bauen fehlgeschlagen, siehe $ORDNER/bau.log"; exit 1; }
SERVER="$ORDNER/swift/release/mcp-beispielserver"
ARGS=(--host "$HOST" --port "$PORT" --token "$TOKEN" --testmedien "$ORDNER/testmedien" --demo "$KATALOG" --umwandler-demo)
[ -n "$OHNE_TESS" ] && ARGS+=(--umwandler-ohne-tesseract)
[ -n "$SYN" ] && ARGS=(--host "$HOST" --port "$PORT" --token "$TOKEN" --synthetisch "$SYN")
[ -n "$GRENZE" ] && ARGS+=(--anfragen-je-sekunde "$GRENZE")

if [ "${1:-}" = "--hintergrund" ]; then
    [ -f "$PID" ] && kill "$(cat "$PID")" 2>/dev/null || true
    "$SERVER" "${ARGS[@]}" >/dev/null 2>"$LOG" &
    echo $! >"$PID"
    for _ in $(seq 1 50); do
        curl -fs "http://127.0.0.1:$PORT/api/v1/server" >/dev/null 2>&1 && break
        sleep 0.2
    done
    curl -fs "http://127.0.0.1:$PORT/api/v1/server" >/dev/null || { echo "Server antwortet nicht, siehe $LOG"; exit 1; }
    # Antwortet ein anderer Prozess auf dem Port (bind fehlgeschlagen), ist unserer schon weg
    kill -0 "$(cat "$PID")" 2>/dev/null || { echo "Server beendet (Port $PORT belegt?), siehe $LOG"; rm -f "$PID"; exit 1; }
    echo "Demo-Server laeuft: http://$HOST:$PORT (Token $TOKEN, PID $(cat "$PID"), Log $LOG)"
else
    echo "Demo-Server: http://$HOST:$PORT (Token $TOKEN), Ende mit Ctrl-C"
    exec "$SERVER" "${ARGS[@]}"
fi
