#!/bin/bash
# TestData/ for the engine tests on the runner: all generators (scripts/test-files*.sh) with the pinned ffmpeg from
# scripts/ci-ffmpeg.sh. The result (about 830 MB, about three minutes) stays in the runner's cache folder outside the
# checkout and is only cloned into the next one; its name carries the checksum of the generators and the ffmpeg pin, so
# a changed generator makes new files. Nothing is installed on the machine.
#
#   FFMPEG_DIR=$(scripts/ci-ffmpeg.sh); export PATH="$FFMPEG_DIR:$PATH"
#   scripts/ci-test-data.sh
set -euo pipefail
cd "$(dirname "$0")/.."

ffmpeg_dir=$(scripts/ci-ffmpeg.sh)
export PATH="$ffmpeg_dir:$PATH"
cache=$(dirname "$ffmpeg_dir")
generators=(scripts/test-files.sh scripts/test-files-ntsc.sh scripts/test-files-pal.sh scripts/test-files-dv.sh scripts/test-files-angles.sh)
helpers=(scripts/test-files-mp4.sh scripts/broken-seam.py scripts/pulldown.py Dependencies/cinevia/check/tools/*.py)
key=$( (basename "$ffmpeg_dir"; cat "${generators[@]}" "${helpers[@]}") | shasum -a 256 | cut -c1-16)
stored=$cache/engine-test-data-$key

# Outside the CI there may be files of one's own in TestData/
if [ -z "${CI:-}" ] && [ -e TestData ]; then
    echo "ci-test-data: TestData/ exists already; move it away first" >&2
    exit 1
fi

if [ ! -f "$stored/complete" ]; then
    rm -rf TestData
    log=$(mktemp)
    for g in "${generators[@]}"; do
        echo "ci-test-data: $g"
        "$g" > "$log" 2>&1 < /dev/null || { tail -40 "$log"; echo "ci-test-data: $g failed"; exit 1; }
    done
    rm -f "$log"
    # Two jobs can get here at the same time: each stores a folder of its own, the rename decides
    work=$(mktemp -d "$cache/storing.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    cp -Rc TestData "$work/TestData"
    touch "$work/complete"
    [ -f "$stored/complete" ] || { rm -rf "$stored"; mv "$work" "$stored"; }
    # Files of older generators go once no branch has used them for two weeks
    find "$cache" -maxdepth 1 -name 'engine-test-data-*' ! -name "$(basename "$stored")" -mtime +14 -exec rm -rf {} +
else
    rm -rf TestData
    cp -Rc "$stored/TestData" TestData
    # In use: the two weeks start again
    touch "$stored"
fi
echo "ci-test-data: $(find TestData -type f | wc -l | tr -d ' ') files, $(du -sh TestData | cut -f1), key $key"
