#!/bin/sh
# NTSC-DVD-Testdatei: 24p-Film mit Soft-Telecine (3:2-Pulldown-Flags) als VOB, dazu AC-3 Stereo.
#   Testdaten/ntsc_pulldown.vob   720×480, Kopf 29,97 Bilder/s, im Strom 23,976 (RFF/TFF im 3:2-Takt)
#   Testdaten/ntsc_2997.vob       Gegenprobe: echtes 29,97 ohne Pulldown
#   Testdaten/ntsc_hardtelecine.vob  Hard-Telecine: 24p-Film mit eingebranntem 3:2 (ffmpeg telecine), 29,97 im Zeilensprung
#   Testdaten/ntsc_halbbilder.vob    Gegenprobe: echtes Zeilensprung-Video (59,94 Halbbilder mit eigener Bewegung)
# Braucht ffmpeg. Laeuft in wenigen Sekunden.
set -e
cd "$(dirname "$0")/.."
mkdir -p Testdaten
T=$(mktemp -d)
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=24000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -map 0:v -c:v mpeg2video -b:v 5M -g 12 -bf 2 -aspect 16:9 -f mpeg2video "$T/film.m2v" \
    -map 1:a -c:a ac3 -b:a 192k -ac 2 "$T/ton.ac3"
python3 werkzeuge/pulldown.py "$T/film.m2v" "$T/pulldown.m2v"
ffmpeg -v error -y -fflags +genpts -f mpegvideo -i "$T/pulldown.m2v" -i "$T/ton.ac3" -c copy -f vob Testdaten/ntsc_pulldown.vob
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=30000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -c:v mpeg2video -b:v 5M -g 15 -bf 2 -aspect 4:3 -c:a ac3 -b:a 192k -ac 2 -f vob Testdaten/ntsc_2997.vob
# Hard-Telecine: Halbbilder AA BB BC CD DD, als Zeilensprung kodiert (oberes Halbbild zuerst)
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=24000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "telecine=first_field=top:pattern=23,setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 15 -bf 2 \
    -aspect 16:9 -c:a ac3 -b:a 192k -ac 2 -f vob Testdaten/ntsc_hardtelecine.vob
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x480:rate=60000/1001" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "tinterlace=mode=interleave_top,setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 15 -bf 2 \
    -aspect 4:3 -c:a ac3 -b:a 192k -ac 2 -f vob Testdaten/ntsc_halbbilder.vob
rm -rf "$T"
ls -l Testdaten/ntsc_pulldown.vob Testdaten/ntsc_2997.vob Testdaten/ntsc_hardtelecine.vob Testdaten/ntsc_halbbilder.vob
