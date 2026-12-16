#!/bin/bash
# Store-Bilder je Plattform und Sprache ueber die UI-Tests (StoreBilderTests, App/UITests-Gemeinsam).
#
#   werkzeuge/screenshots.sh [plattform …]           # tvos iphone ipad macos, Standard: alle; gegen den Demo-Server
#   SPRACHEN="de" werkzeuge/screenshots.sh iphone     # nur Deutsch
#   FILMHORT_SERVER=https://<server>:48443 FILMHORT_TOKEN=<lesen> FILMHORT_PIN=<spki> \
#     FILMHORT_STOREBILD_SERIE=ser-… FILMHORT_STOREBILD_FOLGE=tit-… werkzeuge/screenshots.sh   # anderer Server
#
# Ohne FILMHORT_SERVER startet das Skript den Demo-Server (werkzeuge/demo-server.sh: frei erfundene Titel,
# erzeugte Poster) und nimmt dessen Serie "Hafenamt Lindholm" und Folge tit-2102.
#
# Ergebnis: ~/Projekte/store-bilder/<plattform>/<sprache>/NN-name.png (ABLAGE=… fuer einen anderen Ordner; nicht im Repo)
# in den Groessen, die App Store Connect verlangt:
#   tvos   1920 x 1080   (Apple TV)
#   iphone 1320 x 2868   (6,9 Zoll, iPhone Pro Max)
#   ipad   2064 x 2752   (13 Zoll, iPad Pro)
#   macos  2880 x 1800   (16:10)
# Weicht das Seitenverhaeltnis des Geraets ab, wird skaliert und mit der Hintergrundfarbe aufgefuellt
# (Meldung "aufgefuellt"); dann besser ein passendes Geraet waehlen (GERAET_<PLATTFORM>=…).
#
# Die Uhrzeit in der Statusleiste (iOS) steht fest auf 9:41, voller Akku, volles Netz.
# macOS braucht fuer UI-Tests den Automation Mode (einmal durch den Owner, docs/offen.md); ohne ihn bricht der Lauf ab.
# Navigiert wird ueber die Steuerung der App (Port 47881 im Testbetrieb), nichts wird am Server geaendert.
# Der Demo-Server laeuft danach weiter (werkzeuge/demo-server.sh --stopp).
set -uo pipefail

cd "$(dirname "$0")/.."
if [ -z "${FILMHORT_SERVER:-}" ]; then
    werkzeuge/demo-server.sh --hintergrund || exit 1
    FILMHORT_SERVER="http://127.0.0.1:${DEMO_PORT:-8799}"
    FILMHORT_TOKEN="${DEMO_TOKEN:-demo}"
    FILMHORT_STOREBILD_SERIE=${FILMHORT_STOREBILD_SERIE:-ser-n-hafenamt-lindholm}
    FILMHORT_STOREBILD_FOLGE=${FILMHORT_STOREBILD_FOLGE:-tit-2102}
    FILMHORT_STOREBILD_FILM=${FILMHORT_STOREBILD_FILM:-tit-2004}
fi
: "${FILMHORT_TOKEN:?FILMHORT_TOKEN fehlt}"
SPRACHEN=${SPRACHEN:-"de en"}
PLATTFORMEN=${*:-"tvos iphone ipad macos"}
ARBEIT=${ARBEIT:-$(mktemp -d -t storebilder)}; mkdir -p "$ARBEIT"
export TEST_RUNNER_FILMHORT_STOREBILDER=1 TEST_RUNNER_FILMHORT_SERVER="$FILMHORT_SERVER" TEST_RUNNER_FILMHORT_TOKEN="$FILMHORT_TOKEN"
[ -n "${FILMHORT_PIN:-}" ] && export TEST_RUNNER_FILMHORT_PIN="$FILMHORT_PIN"
[ -n "${FILMHORT_STOREBILD_SERIE:-}" ] && export TEST_RUNNER_FILMHORT_STOREBILD_SERIE="$FILMHORT_STOREBILD_SERIE"
[ -n "${FILMHORT_STOREBILD_FOLGE:-}" ] && export TEST_RUNNER_FILMHORT_STOREBILD_FOLGE="$FILMHORT_STOREBILD_FOLGE"
[ -n "${FILMHORT_STOREBILD_FILM:-}" ] && export TEST_RUNNER_FILMHORT_STOREBILD_FILM="$FILMHORT_STOREBILD_FILM"

daten() {   # plattform -> schema ziel geraet breite hoehe
    case "$1" in
        tvos)   echo "Cinevia-tvOS Cinevia-tvOS-UITests ${GERAET_TVOS:-Apple TV 4K (4th generation)} 1920 1080" ;;
        iphone) echo "Cinevia-iOS Cinevia-iOS-UITests ${GERAET_IPHONE:-iPhone 18 Pro Max} 1320 2868" ;;
        ipad)   echo "Cinevia-iOS Cinevia-iOS-UITests ${GERAET_IPAD:-iPad Pro 13-inch (M5)} 2064 2752" ;;
        macos)  echo "Cinevia-macOS Cinevia-macOS-UITests Mac 2880 1800" ;;
        *) echo "Unbekannte Plattform: $1 (tvos iphone ipad macos)" >&2; return 1 ;;
    esac
}

ziel_ort() {   # plattform geraet -> -destination
    case "$1" in
        tvos)  echo "platform=tvOS Simulator,name=$2" ;;
        macos) echo "platform=macOS" ;;
        *)     echo "platform=iOS Simulator,name=$2" ;;
    esac
}

region() { case "$1" in de) echo DE ;; en) echo US ;; *) echo "$(echo "$1" | tr a-z A-Z)" ;; esac; }

# Bild auf genau breite x hoehe bringen: skalieren, bei anderem Seitenverhaeltnis auffuellen
einpassen() {   # datei breite hoehe
    local d=$1 w=$2 h=$3 bw bh
    bw=$(sips -g pixelWidth "$d" | awk '/pixelWidth/ {print $2}')
    bh=$(sips -g pixelHeight "$d" | awk '/pixelHeight/ {print $2}')
    if python3 -c "import sys; a=$bw/$bh; b=$w/$h; sys.exit(0 if abs(a-b)/b < 0.01 else 1)"; then
        sips -z "$h" "$w" "$d" >/dev/null
    else
        sips -Z "$(python3 -c "print(int(min($w/$bw, $h/$bh) * max($bw, $bh)))")" "$d" >/dev/null
        sips --padToHeightWidth "$h" "$w" --padColor FFFFFF "$d" >/dev/null
        echo "    aufgefuellt: $(basename "$d") war ${bw}x${bh}"
    fi
}

fehler=0
for p in $PLATTFORMEN; do
    read -r schema ziel rest <<<"$(daten "$p")" || { fehler=1; continue; }
    breite=$(echo "$rest" | awk '{print $(NF-1)}'); hoehe=$(echo "$rest" | awk '{print $NF}')
    geraet=$(echo "$rest" | awk '{$NF=""; $(NF)=""; NF-=2; print}')
    ort=$(ziel_ort "$p" "$geraet")
    dd="build/dd-store-$p"
    echo "== $p ($geraet, ${breite}x${hoehe})"
    if [ "$p" = iphone ] || [ "$p" = ipad ]; then
        xcrun simctl boot "$geraet" 2>/dev/null
        xcrun simctl status_bar "$geraet" override --time "9:41" --batteryState charged --batteryLevel 100 \
            --cellularMode active --cellularBars 4 --wifiBars 3 2>/dev/null
    fi
    if ! xcodebuild build-for-testing -project Cinevia.xcodeproj -scheme "$schema" -derivedDataPath "$dd" \
            -destination "$ort" >"$ARBEIT/bau-$p.log" 2>&1; then
        echo "   Bauen fehlgeschlagen: $ARBEIT/bau-$p.log"; fehler=1; continue
    fi
    for s in $SPRACHEN; do
        ergebnis="$ARBEIT/$p-$s.xcresult"; rm -rf "$ergebnis" "$ARBEIT/anh-$p-$s"
        xcodebuild test-without-building -project Cinevia.xcodeproj -scheme "$schema" -derivedDataPath "$dd" \
            -destination "$ort" -testLanguage "$s" -testRegion "$(region "$s")" \
            -only-testing:"$ziel/StoreBilderTests" -resultBundlePath "$ergebnis" >"$ARBEIT/test-$p-$s.log" 2>&1
        status=$?
        xcrun xcresulttool export attachments --path "$ergebnis" --output-path "$ARBEIT/anh-$p-$s" >/dev/null 2>&1
        aus="${ABLAGE:-$HOME/Projekte/store-bilder}/$p/$s"; rm -rf "$aus"; mkdir -p "$aus"
        n=$(python3 - "$ARBEIT/anh-$p-$s" "$aus" <<'EOF'
import json, os, re, shutil, sys
quelle, ziel = sys.argv[1], sys.argv[2]
try:
    manifest = json.load(open(os.path.join(quelle, "manifest.json")))
except OSError:
    print(0); sys.exit()
n = 0
for test in manifest:
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName", "")
        m = re.match(r"storebild-(\d\d-[a-z-]+)", name)
        if m:
            shutil.copy(os.path.join(quelle, a["exportedFileName"]), os.path.join(ziel, m.group(1) + ".png"))
            n += 1
print(n)
EOF
)
        for d in "$aus"/*.png; do [ -f "$d" ] && einpassen "$d" "$breite" "$hoehe"; done
        if [ "$status" -ne 0 ] || [ "$n" -lt 5 ]; then
            echo "   $s: $n Bilder, Test mit Status $status ($ARBEIT/test-$p-$s.log)"; fehler=1
        else
            echo "   $s: $n Bilder in $aus"
        fi
    done
    if [ "$p" = iphone ] || [ "$p" = ipad ]; then xcrun simctl status_bar "$geraet" clear 2>/dev/null; fi
done
echo "Arbeitsordner: $ARBEIT"
exit $fehler
