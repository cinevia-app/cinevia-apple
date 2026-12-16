#!/bin/sh
# Dolby-Vision-Testdaten (Spike 4) nach Testdaten/dv. Braucht Netz und ffmpeg. Nicht eingecheckt.
#  - Jellyfin-Testvideos (CC BY-SA 4.0, repo.jellyfin.org/test-videos): 1080p60, Profil 5 und 8.1 als MP4,
#    davon 10 s nur Video als MKV (ffmpeg schreibt dvcC/dvvC als BlockAdditionMapping).
#  - RPU-Testvektoren aus dovi_tool (MIT, github.com/quietvoid/dovi_tool, assets/tests): Profil 7 MEL/FEL im
#    Original und nach 8.1 gewandelt; dienen als Soll fuer die Umsetzung in der Engine.
set -e
cd "$(dirname "$0")/.."
mkdir -p Testdaten/dv/rpu
cd Testdaten/dv
J="https://repo.jellyfin.org/test-videos/HDR/Dolby%20Vision"
for p in P5 P8.1; do
  [ -f "jellyfin_1080p_dv_$p.mp4" ] || curl -fsS -o "jellyfin_1080p_dv_$p.mp4" "$J/Test%20Jellyfin%201080p%20DV%20$p.mp4"
  # Codec-Tag hvc1: der Matroska-Muxer lehnt 'dvh1' ab, die DV-Konfiguration bleibt erhalten
  ffmpeg -v error -y -i "jellyfin_1080p_dv_$p.mp4" -map 0:v -c copy -tag:v hvc1 -t 10 "dv_$p.mkv"
done
D="https://raw.githubusercontent.com/quietvoid/dovi_tool/main/assets/tests"
for n in mel_orig mel_to_81 fel_orig fel_to_81 profile5 profile8; do
  [ -f "rpu/$n.bin" ] || curl -fsS -o "rpu/$n.bin" "$D/$n.bin"
done
ls -la . rpu
