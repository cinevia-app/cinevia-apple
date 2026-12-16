#!/bin/sh
# PAL-DVD-Testdateien (720x576, 25 Bilder/s, MPEG-2 im Zeilensprung wie auf DVDs), dazu AC-3 Stereo.
#   Testdaten/pal_film.vob        25p-Film, als Zeilensprung kodiert (beide Halbbilder aus demselben Bild, wie Running Man)
#   Testdaten/pal_halbbilder.vob  echtes 50i: 50 Halbbilder/s mit eigener Bewegung (oberes Halbbild zuerst)
# Fuer Kadenz und Deinterlacing (docs/offen.md 0s). Braucht ffmpeg, laeuft in wenigen Sekunden.
set -e
cd "$(dirname "$0")/.."
mkdir -p Testdaten
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x576:rate=25" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 12 -bf 2 \
    -aspect 16:9 -c:a ac3 -b:a 192k -ac 2 -f vob Testdaten/pal_film.vob
ffmpeg -v error -y -f lavfi -t 20 -i "testsrc2=size=720x576:rate=50" -f lavfi -t 20 -i "sine=frequency=440:sample_rate=48000" \
    -vf "tinterlace=mode=interleave_top,setfield=tff" -c:v mpeg2video -flags +ilme+ildct -alternate_scan 1 -b:v 6M -g 12 -bf 2 \
    -aspect 4:3 -c:a ac3 -b:a 192k -ac 2 -f vob Testdaten/pal_halbbilder.vob
ls -l Testdaten/pal_film.vob Testdaten/pal_halbbilder.vob
