#!/bin/sh
# NTSC DVD test file: 24p film with soft telecine (3:2 pulldown flags) as VOB, plus AC-3 stereo.
#   TestData/ntsc_pulldown.vob        720×480, header 29.97 frames/s, in the stream 23.976 (RFF/TFF in the 3:2 pattern)
#   TestData/ntsc_2997.vob            counter-check: real 29.97 without pulldown
#   TestData/ntsc_hard_telecine.vob   hard telecine: 24p film with burned-in 3:2 (ffmpeg telecine), 29.97 interlaced
#   TestData/ntsc_fields.vob          counter-check: real interlaced video (59.94 fields with their own motion)
# Needs ffmpeg. Runs in a few seconds.
set -e
cd "$(dirname "$0")/.."
mkdir -p TestData
T=$(mktemp -d)
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=24000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -map 0:v -c:v mpeg2video -b:v 5M -g 12 -bf 2 -aspect 16:9 -f mpeg2video "$T/film.m2v" \
    -map 1:a -c:a ac3 -b:a 192k -ac 2 "$T/audio.ac3"
python3 scripts/pulldown.py "$T/film.m2v" "$T/pulldown.m2v"
ffmpeg -v error -y -fflags +genpts -f mpegvideo -i "$T/pulldown.m2v" -i "$T/audio.ac3" -c copy -f vob TestData/ntsc_pulldown.vob
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=30000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -c:v mpeg2video -b:v 5M -g 15 -bf 2 -aspect 4:3 -c:a ac3 -b:a 192k -ac 2 -f vob TestData/ntsc_2997.vob
# Hard telecine: fields AA BB BC CD DD, coded as interlaced (top field first)
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=24000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "telecine=first_field=top:pattern=23,setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 15 -bf 2 \
    -aspect 16:9 -c:a ac3 -b:a 192k -ac 2 -f vob TestData/ntsc_hard_telecine.vob
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=60000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "tinterlace=mode=interleave_top,setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 15 -bf 2 \
    -aspect 4:3 -c:a ac3 -b:a 192k -ac 2 -f vob TestData/ntsc_fields.vob
rm -rf "$T"
ls -l TestData/ntsc_pulldown.vob TestData/ntsc_2997.vob TestData/ntsc_hard_telecine.vob TestData/ntsc_fields.vob
