#!/bin/bash
# ffmpeg and ffprobe for the tests on a macOS arm64 runner: a pinned build, checked against the SHA-256 below,
# kept in the runner's cache folder outside the checkout. Nothing is installed on the machine.
#
#   FFMPEG_DIR=$(scripts/ci-ffmpeg.sh)       # prints the folder with ffmpeg and ffprobe
#   export PATH="$FFMPEG_DIR:$PATH"
#
# Folder: $CINEVIA_TOOL_CACHE, otherwise ~/.gitlab-runner/cache/cinevia-tools on a runner, otherwise
# ~/Library/Caches/cinevia-tools. Exit 1 with a reason when the archive cannot be loaded or has another checksum.
#
# Source: https://github.com/jellyfin/jellyfin-ffmpeg, the portable GPL build of a release (static, with libx264,
# libx265, ac3 and eac3; source and build scripts in the same repository). License: GPL version 3 or later.
# A test tool only: not in the repository, not in an artifact, not in an image and never shipped with the
# server or the converter. On Linux the tests use the distribution's ffmpeg.
#
# Not every build does: with ffmpeg 6.0 check/test-media.sh reports a wrong field order and an extra frame.
# macOS: the DTS encoder reads just before its buffer. With the large cache of the system's malloc that crashed (SIGBUS)
# in 9 of 100 runs with 5.1 audio, without it in none of 1000. `ffmpeg` is therefore a two-line script that turns the
# cache off and starts `ffmpeg-program`.
#
# New version: change VERSION and SHA256, then run scripts/check-ci-ffmpeg.sh, check/test-media.sh and all tests.
set -euo pipefail

VERSION=7.1.4-3
SHA256=99d689816a41075574928a0b3059101fd454fc58f465c99105a73b5c415ac86d
BASE=${CINEVIA_FFMPEG_URL:-https://github.com/jellyfin/jellyfin-ffmpeg/releases/download/v$VERSION}
ARCHIVE=jellyfin-ffmpeg_${VERSION}_portable_macarm64-gpl.tar.xz

say() { echo "ci-ffmpeg: $*" >&2; }

if [ "$(uname -s)-$(uname -m)" != Darwin-arm64 ]; then
    say "only for macOS on arm64; on Linux: apt install ffmpeg"
    exit 1
fi

if [ -n "${CINEVIA_TOOL_CACHE:-}" ]; then cache=$CINEVIA_TOOL_CACHE
elif [ -d "$HOME/.gitlab-runner/cache" ]; then cache=$HOME/.gitlab-runner/cache/cinevia-tools
else cache=$HOME/Library/Caches/cinevia-tools; fi

sum() { shasum -a 256 < "$1" | cut -d' ' -f1; }

# The checksum is part of the name: another pin never meets an old folder. SUMS holds the checksums of the
# files as they came out of the verified archive.
folder=$cache/ffmpeg-$VERSION-${SHA256:0:12}-nocache
complete() { [ -f "$folder/SUMS" ] && (cd "$folder" && shasum -a 256 -c SUMS) > /dev/null 2>&1; }

if ! complete; then
    mkdir -p "$cache"
    # Two jobs can get here at the same time: each fills a folder of its own, the rename decides
    work=$(mktemp -d "$cache/loading.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    say "loading $BASE/$ARCHIVE"
    # Own loop instead of --retry: curl on macOS ends with 0 after a failed retry
    for attempt in 1 2 3; do
        curl -fsSL --connect-timeout 20 --max-time 300 -o "$work/archive" "$BASE/$ARCHIVE" && break
        [ $attempt = 3 ] && { say "cannot be loaded"; exit 1; }
        sleep $((attempt * 5))
    done
    actual=$(sum "$work/archive")
    [ "$actual" = "$SHA256" ] || { say "SHA-256 is $actual instead of $SHA256, not used"; exit 1; }
    mkdir "$work/new"
    tar -xf "$work/archive" -C "$work/new" ffmpeg ffprobe
    mv "$work/new/ffmpeg" "$work/new/ffmpeg-program"
    printf '%s\n' '#!/bin/sh' 'MallocLargeCache=0 exec "${0%/*}/ffmpeg-program" "$@"' > "$work/new/ffmpeg"
    chmod 755 "$work/new/ffmpeg"
    (cd "$work/new" && shasum -a 256 ffmpeg ffmpeg-program ffprobe > SUMS)
    if ! complete; then
        rm -rf "$folder"
        mv "$work/new" "$folder" 2>/dev/null || true
    fi
    complete || { say "$folder is not complete"; exit 1; }
fi

"$folder/ffprobe" -version > /dev/null 2>&1 || { say "$folder/ffprobe does not start"; exit 1; }
# Read the list first: grep -q would end the pipe early (SIGPIPE with pipefail)
encoders=$("$folder/ffmpeg" -hide_banner -encoders 2>/dev/null) || { say "$folder/ffmpeg does not start"; exit 1; }
for encoder in libx264 libx265 ac3 eac3; do
    grep -q " $encoder " <<< "$encoders" || { say "encoder $encoder is missing"; exit 1; }
done
echo "$folder"
