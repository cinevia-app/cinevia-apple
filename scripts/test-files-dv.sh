#!/bin/sh
# Dolby Vision test data (spike 4) into TestData/dv. Needs the network and ffmpeg. Not checked in.
#  - Jellyfin test videos (CC BY-SA 4.0, repo.jellyfin.org/test-videos): 1080p60, profile 5 and 8.1 as MP4,
#    10 s of them video only as MKV (ffmpeg writes dvcC/dvvC as BlockAdditionMapping).
#  - RPU test vectors from dovi_tool (MIT, github.com/quietvoid/dovi_tool, assets/tests): profile 7 MEL/FEL in the
#    original and converted to 8.1; they serve as the expected values for the engine's conversion.
# Every download is checked against its SHA-256: the addresses are not versioned.
set -e
cd "$(dirname "$0")/.."
mkdir -p TestData/dv/rpu
cd TestData/dv

# FILE URL SHA256: load once, use only with the right checksum
load() {
  if [ ! -f "$1" ]; then
    curl -fsSL --connect-timeout 20 --max-time 600 -o "$1.part" "$2"
    mv "$1.part" "$1"
  fi
  actual=$(shasum -a 256 "$1" | cut -d' ' -f1)
  [ "$actual" = "$3" ] || { echo "$1: SHA-256 is $actual instead of $3" >&2; rm -f "$1"; exit 1; }
}

J="https://repo.jellyfin.org/test-videos/HDR/Dolby%20Vision"
load jellyfin_1080p_dv_P5.mp4 "$J/Test%20Jellyfin%201080p%20DV%20P5.mp4" c0dedeeef7d11c404955e126f9544318cdeb6eab62423528cfde9b567e8ca1a4
load jellyfin_1080p_dv_P8.1.mp4 "$J/Test%20Jellyfin%201080p%20DV%20P8.1.mp4" 266cda3ffbf46bb73daaf38716ed7dfb2b49e689ca5eb18c585426c1a57957d4
for p in P5 P8.1; do
  # Codec tag dvhe: the Matroska muxer rejects 'dvh1', and Jellyfin's ffmpeg drops the DV configuration of profile 5
  # for any tag that is not Dolby Vision (hvc1)
  ffmpeg -v error -y -i "jellyfin_1080p_dv_$p.mp4" -map 0:v -c copy -tag:v dvhe -t 10 "dv_$p.mkv"
done
D="https://raw.githubusercontent.com/quietvoid/dovi_tool/main/assets/tests"
load rpu/mel_orig.bin "$D/mel_orig.bin" cabda945d36cd4c3eca9c2df05cf387562e648e3250be28632c9b2991f2ec60b
load rpu/mel_to_81.bin "$D/mel_to_81.bin" 2b746d62d5fe9be304a9b598657d4910a403107479df77a54d85d5ebe1e84eba
load rpu/fel_orig.bin "$D/fel_orig.bin" b2b27714b7279c4e24d1a795cb6f95d3ad06745db96d360698ee0932184117a0
load rpu/fel_to_81.bin "$D/fel_to_81.bin" a8789cce21813d4eaefdd6ed726c31b59104465bc5d141bcdaeccd92795cd3ed
load rpu/profile5.bin "$D/profile5.bin" f2e6a33cdcad3bbe2be1baf0af6ff53a41dc63431477d29d138dbe4167dc13f2
load rpu/profile8.bin "$D/profile8.bin" 3a493b711375dc9a20801b3c23ea0c56dce1f1af2b8c2f2c8e602aed82bcf513
ls -la . rpu
