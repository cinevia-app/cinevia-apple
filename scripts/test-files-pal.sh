#!/bin/sh
# PAL DVD test files (720x576, 25 frames/s, interlaced MPEG-2 as on DVDs), plus AC-3 stereo.
#   TestData/pal_film.vob    25p film, coded as interlaced (both fields from the same frame, like Running Man)
#   TestData/pal_fields.vob  real 50i: 50 fields/s with their own motion (top field first)
# For cadence and deinterlacing (docs/offen.md 0s). Needs ffmpeg, runs in a few seconds.
set -e
cd "$(dirname "$0")/.."
mkdir -p TestData
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x576:rate=25" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 12 -bf 2 \
    -aspect 16:9 -c:a ac3 -b:a 192k -ac 2 -f vob TestData/pal_film.vob
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x576:rate=50" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "tinterlace=mode=interleave_top,setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 12 -bf 2 \
    -aspect 4:3 -c:a ac3 -b:a 192k -ac 2 -f vob TestData/pal_fields.vob
ls -l TestData/pal_film.vob TestData/pal_fields.vob
