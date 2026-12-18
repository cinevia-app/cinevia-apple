#!/bin/bash
# Store screenshots per platform and language through the UI tests (StoreScreenshotsTests, App/UITests-Shared).
#
#   scripts/screenshots.sh [platform …]            # tvos iphone ipad macos, default: all; against the demo server
#   LANGUAGES="de" scripts/screenshots.sh iphone    # German only
#   CINEVIA_SERVER=https://<server>:48443 CINEVIA_TOKEN=<read> CINEVIA_PIN=<spki> \
#     CINEVIA_STORE_SCREENSHOT_SERIES=ser-… CINEVIA_STORE_SCREENSHOT_EPISODE=tit-… scripts/screenshots.sh   # another server
#
# Without CINEVIA_SERVER the script starts the demo server (scripts/demo-server.sh: made-up titles, generated
# posters) and takes its series "Hafenamt Lindholm" and episode tit-2102.
#
# Result: ~/Projekte/store-bilder/<platform>/<language>/NN-name.png (OUTPUT=… for another folder; not in the repo)  # language-check: german-data (existing folder)
# in the sizes App Store Connect requires:
#   tvos   1920 x 1080   (Apple TV)
#   iphone 1320 x 2868   (6.9 inch, iPhone Pro Max)
#   ipad   2064 x 2752   (13 inch, iPad Pro)
#   macos  2880 x 1800   (16:10)
# If the device's aspect ratio differs, the image is scaled and padded with the background color (message
# "padded"); better pick a matching device then (DEVICE_<PLATFORM>=…).
#
# The time in the status bar (iOS) is fixed at 9:41, full battery, full signal.
# macOS needs Automation Mode for UI tests (once by the owner, docs/offen.md); without it the run aborts.
# Navigation goes through the app's control API (port 47881 in test mode); nothing is changed on the server.
# The demo server keeps running afterwards (scripts/demo-server.sh --stop).
set -uo pipefail

cd "$(dirname "$0")/.."
if [ -z "${CINEVIA_SERVER:-}" ]; then
    scripts/demo-server.sh --background || exit 1
    CINEVIA_SERVER="http://127.0.0.1:${DEMO_PORT:-8799}"
    CINEVIA_TOKEN="${DEMO_TOKEN:-demo}"
    CINEVIA_STORE_SCREENSHOT_SERIES=${CINEVIA_STORE_SCREENSHOT_SERIES:-ser-n-hafenamt-lindholm}
    CINEVIA_STORE_SCREENSHOT_EPISODE=${CINEVIA_STORE_SCREENSHOT_EPISODE:-tit-2102}
    CINEVIA_STORE_SCREENSHOT_FILM=${CINEVIA_STORE_SCREENSHOT_FILM:-tit-2004}
fi
: "${CINEVIA_TOKEN:?CINEVIA_TOKEN missing}"
LANGUAGES=${LANGUAGES:-"de en"}
PLATFORMS=${*:-"tvos iphone ipad macos"}
WORK_DIR=${WORK_DIR:-$(mktemp -d -t store-screenshots)}; mkdir -p "$WORK_DIR"
export TEST_RUNNER_CINEVIA_STORE_SCREENSHOTS=1 TEST_RUNNER_CINEVIA_SERVER="$CINEVIA_SERVER" TEST_RUNNER_CINEVIA_TOKEN="$CINEVIA_TOKEN"
[ -n "${CINEVIA_PIN:-}" ] && export TEST_RUNNER_CINEVIA_PIN="$CINEVIA_PIN"
[ -n "${CINEVIA_STORE_SCREENSHOT_SERIES:-}" ] && export TEST_RUNNER_CINEVIA_STORE_SCREENSHOT_SERIES="$CINEVIA_STORE_SCREENSHOT_SERIES"
[ -n "${CINEVIA_STORE_SCREENSHOT_EPISODE:-}" ] && export TEST_RUNNER_CINEVIA_STORE_SCREENSHOT_EPISODE="$CINEVIA_STORE_SCREENSHOT_EPISODE"
[ -n "${CINEVIA_STORE_SCREENSHOT_FILM:-}" ] && export TEST_RUNNER_CINEVIA_STORE_SCREENSHOT_FILM="$CINEVIA_STORE_SCREENSHOT_FILM"

platform_data() {   # platform -> scheme target device width height
    case "$1" in
        tvos)   echo "Cinevia-tvOS Cinevia-tvOS-UITests ${DEVICE_TVOS:-Apple TV 4K (4th generation)} 1920 1080" ;;
        iphone) echo "Cinevia-iOS Cinevia-iOS-UITests ${DEVICE_IPHONE:-iPhone 18 Pro Max} 1320 2868" ;;
        ipad)   echo "Cinevia-iOS Cinevia-iOS-UITests ${DEVICE_IPAD:-iPad Pro 13-inch (M5)} 2064 2752" ;;
        macos)  echo "Cinevia-macOS Cinevia-macOS-UITests Mac 2880 1800" ;;
        *) echo "Unknown platform: $1 (tvos iphone ipad macos)" >&2; return 1 ;;
    esac
}

destination() {   # platform device -> -destination
    case "$1" in
        tvos)  echo "platform=tvOS Simulator,name=$2" ;;
        macos) echo "platform=macOS" ;;
        *)     echo "platform=iOS Simulator,name=$2" ;;
    esac
}

region() { case "$1" in de) echo DE ;; en) echo US ;; *) echo "$(echo "$1" | tr a-z A-Z)" ;; esac; }

# Bring an image to exactly width x height: scale, pad if the aspect ratio differs
fit() {   # file width height
    local d=$1 w=$2 h=$3 bw bh
    bw=$(sips -g pixelWidth "$d" | awk '/pixelWidth/ {print $2}')
    bh=$(sips -g pixelHeight "$d" | awk '/pixelHeight/ {print $2}')
    if python3 -c "import sys; a=$bw/$bh; b=$w/$h; sys.exit(0 if abs(a-b)/b < 0.01 else 1)"; then
        sips -z "$h" "$w" "$d" >/dev/null
    else
        sips -Z "$(python3 -c "print(int(min($w/$bw, $h/$bh) * max($bw, $bh)))")" "$d" >/dev/null
        sips --padToHeightWidth "$h" "$w" --padColor FFFFFF "$d" >/dev/null
        echo "    padded: $(basename "$d") was ${bw}x${bh}"
    fi
}

failed=0
for p in $PLATFORMS; do
    read -r scheme target rest <<<"$(platform_data "$p")" || { failed=1; continue; }
    width=$(echo "$rest" | awk '{print $(NF-1)}'); height=$(echo "$rest" | awk '{print $NF}')
    device=$(echo "$rest" | awk '{$NF=""; $(NF)=""; NF-=2; print}')
    dest=$(destination "$p" "$device")
    dd="build/dd-store-$p"
    echo "== $p ($device, ${width}x${height})"
    if [ "$p" = iphone ] || [ "$p" = ipad ]; then
        xcrun simctl boot "$device" 2>/dev/null
        xcrun simctl status_bar "$device" override --time "9:41" --batteryState charged --batteryLevel 100 \
            --cellularMode active --cellularBars 4 --wifiBars 3 2>/dev/null
    fi
    if ! xcodebuild build-for-testing -project Cinevia.xcodeproj -scheme "$scheme" -derivedDataPath "$dd" \
            -destination "$dest" >"$WORK_DIR/build-$p.log" 2>&1; then
        echo "   Build failed: $WORK_DIR/build-$p.log"; failed=1; continue
    fi
    for s in $LANGUAGES; do
        result="$WORK_DIR/$p-$s.xcresult"; rm -rf "$result" "$WORK_DIR/att-$p-$s"
        xcodebuild test-without-building -project Cinevia.xcodeproj -scheme "$scheme" -derivedDataPath "$dd" \
            -destination "$dest" -testLanguage "$s" -testRegion "$(region "$s")" \
            -only-testing:"$target/StoreScreenshotsTests" -resultBundlePath "$result" >"$WORK_DIR/test-$p-$s.log" 2>&1
        status=$?
        xcrun xcresulttool export attachments --path "$result" --output-path "$WORK_DIR/att-$p-$s" >/dev/null 2>&1
        out="${OUTPUT:-$HOME/Projekte/store-bilder}/$p/$s"; rm -rf "$out"; mkdir -p "$out"  # language-check: german-data (existing folder)
        n=$(python3 - "$WORK_DIR/att-$p-$s" "$out" <<'EOF'
import json, os, re, shutil, sys
source, target = sys.argv[1], sys.argv[2]
try:
    manifest = json.load(open(os.path.join(source, "manifest.json")))
except OSError:
    print(0); sys.exit()
n = 0
for test in manifest:
    for a in test.get("attachments", []):
        name = a.get("suggestedHumanReadableName", "")
        # Attachment name of StoreScreenshotsTests
        m = re.match(r"storebild-(\d\d-[a-z-]+)", name)
        if m:
            shutil.copy(os.path.join(source, a["exportedFileName"]), os.path.join(target, m.group(1) + ".png"))
            n += 1
print(n)
EOF
)
        for d in "$out"/*.png; do [ -f "$d" ] && fit "$d" "$width" "$height"; done
        if [ "$status" -ne 0 ] || [ "$n" -lt 5 ]; then
            echo "   $s: $n images, test with status $status ($WORK_DIR/test-$p-$s.log)"; failed=1
        else
            echo "   $s: $n images in $out"
        fi
    done
    if [ "$p" = iphone ] || [ "$p" = ipad ]; then xcrun simctl status_bar "$device" clear 2>/dev/null; fi
done
echo "Work folder: $WORK_DIR"
exit $failed
