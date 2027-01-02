#!/bin/bash
# Test of scripts/ci-ffmpeg.sh without network, with small scripts in place of the two programs: an archive with another
# checksum is not used, a failed download is an error, a damaged cache is replaced, a good one is used as it is.
set -uo pipefail
cd "$(dirname "$0")/.."
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
bad=0
check() { local name=$1; shift; if "$@" > "$W/out" 2>&1; then echo "ok    $name"; else echo "ERROR $name"; sed 's/^/      /' "$W/out"; bad=1; fi; }

version=$(sed -n 's/^VERSION=//p' scripts/ci-ffmpeg.sh)
name=jellyfin-ffmpeg_${version}_portable_macarm64-gpl.tar.xz
archive() {   # FOLDER ENCODERS: an archive like the release, the programs are shell scripts
    mkdir "$W/$1"
    printf '#!/bin/sh\nfor e in %s; do echo " V....D $e  x"; done\n[ "$1" != probe ] || echo "cache=$MallocLargeCache $2"\n' "$2" > "$W/ffmpeg"
    cp "$W/ffmpeg" "$W/ffprobe"; chmod 755 "$W/ffmpeg" "$W/ffprobe"
    tar -cJf "$W/$1/$name" -C "$W" ffmpeg ffprobe
}
archive release "libx264 libx265 ac3 eac3"
archive forged "libx264 libx265 ac3 eac3 more"
archive poor "libx264 ac3"
# The script under test, pinned to the archive in FOLDER, for macOS and Linux, without waiting between the attempts
pinned() {
    sed -e "s/^SHA256=.*/SHA256=$(shasum -a 256 < "$W/$1/$name" | cut -d' ' -f1)/" -e 's/sleep .*/:/' \
        -e 's/^if \[ "$(uname.*/if false; then/' scripts/ci-ffmpeg.sh > "$W/$1.sh"
}
pinned release; pinned poor
run() { CINEVIA_TOOL_CACHE="$W/cache" CINEVIA_FFMPEG_URL="file://$W/$1" bash "$W/${2:-release}.sh"; }

forged_refused() { ! run forged && [ -z "$(ls "$W/cache")" ]; }
missing_refused() { ! run nowhere && [ -z "$(ls "$W/cache")" ]; }
loads() { local d; d=$(run release) && [ -x "$d/ffmpeg" ] && [ -x "$d/ffprobe" ]; }
offline() { [ "$(run nowhere)" = "$folder" ]; }
large_cache_off() { PATH="$folder:$PATH" ffmpeg probe "two words" | grep -qx "cache=0 two words"; }
repaired() { echo x >> "$folder/ffmpeg-program"; run release && (cd "$folder" && shasum -a 256 -c SUMS); }
one_folder() { [ "$(ls "$W/cache")" = "$(basename "$folder")" ]; }
poor_refused() { ! run poor poor; }

check "an archive with another checksum is refused and not kept" forged_refused
check "a failed download is an error" missing_refused
check "the pinned archive is loaded" loads
folder=$(run release)
check "a second run needs no download" offline
check "ffmpeg runs without the large malloc cache" large_cache_off
check "a changed program in the cache is replaced" repaired
check "nothing else stays in the cache" one_folder
check "a build without libx265 is refused" poor_refused
exit $bad
