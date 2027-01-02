#!/bin/zsh
# Generates the test files for the engine in TestData/ (not checked in).
# ffmpeg is only a tool here, not a dependency of the app. The CI runs this script and its siblings (-ntsc, -pal, -dv,
# -angles) with the pinned version from scripts/ci-ffmpeg.sh: scripts/ci-test-data.sh.
# The chapter and subtitle texts inside the files are test content that the engine tests check; they stay as they are.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p TestData
cd TestData

DURATION=${DURATION:-30}

# Chapters as ffmetadata
cat > chapter.txt <<'META'
;FFMETADATA1
title=Test movie HDR10
[CHAPTER]
TIMEBASE=1/1000
START=0
END=10000
title=Start
[CHAPTER]
TIMEBASE=1/1000
START=10000
END=20000
title=Middle
[CHAPTER]
TIMEBASE=1/1000
START=20000
END=30000
title=End
META

# Subtitles (produces BlockGroups with BlockDuration)
cat > subtitle.srt <<'SRT'
1
00:00:01,000 --> 00:00:04,000
First subtitle

2
00:00:12,000 --> 00:00:15,000
Second subtitle
SRT

HDR="hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc"
HDR="$HDR:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1)"
HDR="$HDR:max-cll=1000,400:keyint=48:min-keyint=48:scenecut=0"

# 1) HEVC Main10 HDR10 1080p + AC-3 5.1 + AAC 2.0 + E-AC-3 2.0 + SRT + chapters
# First a video stream in which x265 writes the HDR information only into VUI and SEI.
# ffmpeg does not carry it into the container (Colour/MasteringMetadata missing):
# exactly this file is kept as the "only bitstream" case.
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=1920x1080:rate=24000/1001:duration=$DURATION" \
  -vf "format=yuv420p10le" \
  -c:v libx265 -preset fast -crf 20 -profile:v main10 -x265-params "$HDR" \
  intermediate_hdr10.mkv

# Second pass: the decoder reads the SEI, ffmpeg passes it on to encoder and muxer,
# so Colour and MasteringMetadata end up in the MKV header.
audio_and_rest=(
  -f lavfi -i "sine=frequency=440:duration=$DURATION:sample_rate=48000"
  -f lavfi -i "sine=frequency=660:duration=$DURATION:sample_rate=48000"
  -f lavfi -i "sine=frequency=880:duration=$DURATION:sample_rate=48000"
  -i subtitle.srt -i chapter.txt
)
mapping=(
  -map 0:v -map 1:a -map 2:a -map 3:a -map 4:s -map_metadata 5 -map_chapters 5
  -ar 48000 -c:a:0 ac3 -b:a:0 448k -ac:a:0 6
  -c:a:1 aac -b:a:1 192k -ac:a:1 2
  -c:a:2 eac3 -b:a:2 256k -ac:a:2 2
  -c:s srt
  -metadata:s:a:0 language=deu -metadata:s:a:0 title="AC-3 5.1 (440 Hz)"
  -metadata:s:a:1 language=eng -metadata:s:a:1 title="AAC 2.0 (660 Hz)"
  -metadata:s:a:2 language=fra -metadata:s:a:2 title="E-AC-3 2.0 (880 Hz)"
  -metadata:s:s:0 language=deu
)
ffmpeg -hide_banner -y -i intermediate_hdr10.mkv "${audio_and_rest[@]}" "${mapping[@]}" \
  -vf "setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv" \
  -c:v libx265 -preset fast -crf 24 -profile:v main10 -x265-params "$HDR" \
  hevc10_hdr10_ac3_aac_eac3.mkv

# Variant without container color information (only VUI/SEI in the bitstream), video copied unchanged
ffmpeg -hide_banner -y -i intermediate_hdr10.mkv "${audio_and_rest[@]}" "${mapping[@]}" \
  -c:v copy \
  hevc10_hdr10_only_bitstream.mkv
rm -f intermediate_hdr10.mkv

# 2) HEVC Main10 HDR10 2160p, short, AC-3 only
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=3840x2160:rate=24000/1001:duration=10" \
  -f lavfi -i "sine=frequency=440:duration=10:sample_rate=48000" \
  -vf "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv" \
  -c:v libx265 -preset ultrafast -crf 26 -profile:v main10 -x265-params "$HDR" \
  -ar 48000 -c:a ac3 -b:a 448k -ac 6 \
  hevc10_hdr10_2160p_ac3.mkv

# 2b) HEVC 8 bit SDR 2160p, 23.976 and 24 frames/s, 30 s each (task Engine 33: 4K with smoothing at working size;
#     measurable with SMOOTHING_MOCK_MS in the engine probe for smoothing, without a frame processor)
for rate in 24000/1001 24; do
  name=$([ "$rate" = 24 ] && echo 24p || echo 23976)
  ffmpeg -hide_banner -y \
    -f lavfi -i "testsrc2=size=3840x2160:rate=$rate:duration=30" \
    -f lavfi -i "sine=frequency=440:duration=30:sample_rate=48000" \
    -c:v libx265 -preset ultrafast -crf 28 -pix_fmt yuv420p -x265-params "keyint=48:min-keyint=48" \
    -color_primaries bt709 -color_trc bt709 -colorspace bt709 \
    -ar 48000 -c:a ac3 -b:a 448k -ac 6 \
    "hevc_sdr_2160p_${name}.mkv"
done

# 3) H.264 SDR + AAC
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=1280x720:rate=25:duration=$DURATION" \
  -f lavfi -i "sine=frequency=550:duration=$DURATION:sample_rate=48000" \
  -c:v libx264 -preset fast -crf 23 -g 50 -pix_fmt yuv420p \
  -ar 48000 -c:a aac -b:a 160k -ac 2 \
  h264_aac.mkv

# 4) MPEG-2 video (DVD-like, 720x576) for spike 3, in MKV and as an elementary stream
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=720x576:rate=25:duration=10" \
  -f lavfi -i "sine=frequency=440:duration=10:sample_rate=48000" \
  -c:v mpeg2video -b:v 5M -g 12 -bf 2 -pix_fmt yuv420p -aspect 16:9 \
  -ar 48000 -c:a ac3 -b:a 192k \
  mpeg2_ac3.mkv
ffmpeg -hide_banner -y -i mpeg2_ac3.mkv -map 0:v -c copy mpeg2.m2v

# 4b) DVD version as from the converter: H.264 720x576 anamorphic (SAR 64:45, Matroska DisplayUnit 3 with 16x9), AC-3 5.1;
#     plus 4:3 (SAR 16:15) and a file that carries the ratio only in the VUI (container 720x576 square)
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=720x576:rate=25:duration=60" \
  -f lavfi -i "sine=frequency=440:duration=60:sample_rate=48000" \
  -c:v libx264 -preset fast -crf 23 -g 50 -pix_fmt yuv420p -aspect 16:9 \
  -ar 48000 -c:a ac3 -b:a 384k -ac 6 \
  dvd_transcoded_169.mkv
ffmpeg -hide_banner -y -i dvd_transcoded_169.mkv -t 10 -map 0 -c:a copy -c:v libx264 -preset fast -crf 23 -g 50 \
  -aspect 4:3 dvd_transcoded_43.mkv
ffmpeg -hide_banner -y -i dvd_transcoded_169.mkv -t 10 -map 0 -c copy -aspect 5:4 dvd_only_vui_169.mkv
# without any information (container square, VUI 1:1): aspect ratio only from the server (display width/height)
ffmpeg -hide_banner -y -i dvd_transcoded_169.mkv -t 10 -map 0 -c copy -bsf:v h264_metadata=sample_aspect_ratio=1/1 -aspect 5:4 \
  dvd_without_aspect_ratio.mkv
# 4c) Broken seam as with the converter (section boundary): an AC-3 frame cut at 20 s, the next one with
#     the same timestamp (scripts/broken-seam.py, sizes stay the same, the rest becomes an EBML Void)
python3 ../scripts/broken-seam.py dvd_transcoded_169.mkv dvd_broken_seam.mkv 20 40

# 4d) Audio with rounded timestamps (task Engine 9, item 0): Matroska rounds to 1 ms; DTS 5.1 (10.667 ms per
#     frame, the app decodes the core) as the first and AAC (21.333 ms) as the second audio track, 30 s. Without
#     joining the timestamps there was a gap or an overlap between every packet (crackling); UI test for audio timestamps
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=640x360:rate=24:duration=30" \
  -f lavfi -i "sine=frequency=1000:duration=30:sample_rate=48000" \
  -filter_complex "[1:a]pan=5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0[a6]" \
  -map 0:v -map "[a6]" -map 1:a \
  -c:v libx264 -preset fast -crf 28 -g 48 -pix_fmt yuv420p \
  -c:a:0 dca -strict -2 -b:a:0 1536k -c:a:1 aac -b:a:1 128k \
  -metadata:s:a:0 language=ger -metadata:s:a:1 language=eng \
  audio_rounded.mkv

# 4e) 25 and 30 frames/s for the cadence (720p60 output) and the converter setup: H.264 1280x720 with B-frames, AC-3 2.0
for rate in 25 30; do
  ffmpeg -hide_banner -y \
    -f lavfi -i "testsrc2=size=1280x720:rate=$rate:duration=20" \
    -f lavfi -i "sine=frequency=440:duration=20:sample_rate=48000" \
    -c:v libx264 -preset veryfast -crf 23 -g 50 -pix_fmt yuv420p \
    -c:a ac3 -b:a 192k -ac 2 \
    "cadence_${rate}p.mkv"
done

# 5) MPEG-TS/M2TS (spike 2): video unchanged from the MKVs, 192-byte packets as on the Blu-ray
ffmpeg -hide_banner -y -i hevc10_hdr10_ac3_aac_eac3.mkv -map 0:v -map 0:a:0 -map 0:a:2 -c copy \
  -f mpegts -mpegts_m2ts_mode 1 hevc10_hdr10_ac3_eac3.m2ts
ffmpeg -hide_banner -y -i h264_aac.mkv -map 0:v -map 0:a -c:v copy -ar 48000 -c:a ac3 -b:a 384k -ac 6 \
  -f mpegts -mpegts_m2ts_mode 1 h264_ac3.m2ts
# 188-byte TS in DVB style (AC-3 as stream type 0x06 with AC-3 descriptor)
ffmpeg -hide_banner -y -i h264_aac.mkv -map 0:v -map 0:a -c:v copy -ar 48000 -c:a ac3 -b:a 192k \
  -f mpegts -mpegts_flags system_b h264_ac3_dvb.ts
# Blu-ray LPCM (stream type 0x80, 4-byte header, big-endian): 16 bit stereo and 24 bit stereo
ffmpeg -hide_banner -y -i h264_aac.mkv -t 10 -map 0:v -map 0:a -map 0:a -c:v copy -ar 48000 \
  -c:a:0 pcm_bluray -sample_fmt:a:0 s16 -c:a:1 pcm_bluray -sample_fmt:a:1 s32 \
  -f mpegts -mpegts_m2ts_mode 1 h264_lpcm.m2ts
# Server gone and back (Engine 12): 4 minutes of H.264 at 8 Mbit/s and AAC, longer than deadline and prefetch
# (scripts/connection-mock.py --long-file)
ffmpeg -hide_banner -y -f lavfi -i testsrc2=size=1920x1080:rate=24000/1001 -f lavfi -i sine=frequency=440:sample_rate=48000 \
  -t 240 -map 0:v -map 1:a -c:v libx264 -preset veryfast -b:v 8M -maxrate 8M -bufsize 16M -g 48 -pix_fmt yuv420p \
  -c:a aac -b:a 128k long_h264_aac.mkv

# 6) MP4/M4V/MOV for the ISO BMFF reader (Engine 36)
../scripts/test-files-mp4.sh

ls -la
