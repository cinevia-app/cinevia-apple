#!/bin/sh
# Dolby Vision test data (spike 4) into TestData/dv. Needs the network and ffmpeg. Not checked in.
#  - Jellyfin test videos (CC BY-SA 4.0, repo.jellyfin.org/test-videos): 1080p60, profile 5 and 8.1 as MP4,
#    10 s of them video only as MKV (ffmpeg writes dvcC/dvvC as BlockAdditionMapping).
#  - RPU test vectors from dovi_tool (MIT, github.com/quietvoid/dovi_tool, assets/tests): profile 7 MEL/FEL in the
#    original and converted to 8.1; they serve as the expected values for the engine's conversion.
set -e
cd "$(dirname "$0")/.."
mkdir -p TestData/dv/rpu
cd TestData/dv
J="https://repo.jellyfin.org/test-videos/HDR/Dolby%20Vision"
for p in P5 P8.1; do
  [ -f "jellyfin_1080p_dv_$p.mp4" ] || curl -fsS -o "jellyfin_1080p_dv_$p.mp4" "$J/Test%20Jellyfin%201080p%20DV%20$p.mp4"
  # Codec tag hvc1: the Matroska muxer rejects 'dvh1', the DV configuration is kept
  ffmpeg -v error -y -i "jellyfin_1080p_dv_$p.mp4" -map 0:v -c copy -tag:v hvc1 -t 10 "dv_$p.mkv"
done
D="https://raw.githubusercontent.com/quietvoid/dovi_tool/main/assets/tests"
for n in mel_orig mel_to_81 fel_orig fel_to_81 profile5 profile8; do
  [ -f "rpu/$n.bin" ] || curl -fsS -o "rpu/$n.bin" "$D/$n.bin"
done
ls -la . rpu
