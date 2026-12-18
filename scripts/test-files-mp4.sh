#!/bin/zsh
# MP4/M4V/MOV test files for the engine's ISO BMFF reader (task Engine 36), in TestData/ (not checked in).
# Can be called alone; scripts/test-files.sh calls it at the end. ffmpeg is only a tool, not a dependency.
# The chapter and subtitle texts inside the files are test content that the engine tests check (MP4DemuxerTests).
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p TestData
cd TestData

cat > mp4_chapter.txt <<'META'
;FFMETADATA1
title=Test movie MP4
[CHAPTER]
TIMEBASE=1/1000
START=0
END=4000
title=Start
[CHAPTER]
TIMEBASE=1/1000
START=4000
END=10000
title=Finish
META

cat > mp4_subtitle.srt <<'SRT'
1
00:00:01,000 --> 00:00:03,000
First subtitle

2
00:00:06,000 --> 00:00:08,500
Second subtitle
SRT

video=(-f lavfi -i "testsrc2=size=1280x720:rate=24000/1001")
audio=(-f lavfi -i "sine=frequency=440:sample_rate=48000")
x264=(-c:v libx264 -preset veryfast -g 48 -bf 2 -pix_fmt yuv420p)

# 1) H.264 (B-frames) + AAC German + tx3g subtitles + chapters, moov at the front
ffmpeg -hide_banner -loglevel error -y "${video[@]}" "${audio[@]}" -i mp4_subtitle.srt -i mp4_chapter.txt -t 10 \
  -map 0:v -map 1:a -map 2:s -map_metadata 3 -map_chapters 3 "${x264[@]}" -c:a aac -b:a 128k -c:s mov_text \
  -metadata:s:a:0 language=deu -metadata:s:s:0 language=deu -movflags +faststart h264_aac.mp4
# 2) the same with moov after mdat (without faststart)
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0 -c copy h264_aac_moov_at_end.mp4
# 3) QuickTime (.mov) and M4V
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy h264_aac.mov
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy -f ipod h264_aac.m4v
# 4) HEVC (hvc1) 10 bit + AC-3 5.1 + E-AC-3 stereo
ffmpeg -hide_banner -loglevel error -y "${video[@]}" "${audio[@]}" -t 6 -map 0:v -map 1:a -map 1:a \
  -c:v libx265 -preset ultrafast -x265-params log-level=error:keyint=48 -pix_fmt yuv420p10le -tag:v hvc1 \
  -c:a:0 ac3 -b:a:0 384k -ac:a:0 6 -c:a:1 eac3 -b:a:1 192k -ac:a:1 2 hevc_ac3_eac3.mp4
# 5) fragmented: one fragment per keyframe, mfra at the end (ffmpeg default)
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy \
  -movflags frag_keyframe+empty_moov+default_base_moof h264_aac_frag.mp4
# 6) fragmented without mfra, with sidx (DASH-like)
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy \
  -movflags frag_keyframe+empty_moov+default_base_moof+global_sidx+skip_trailer h264_aac_frag_sidx.mp4
# 7) 2160p60 H.264 like Big Buck Bunny (tit-1170), short
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=size=3840x2160:rate=60" "${audio[@]}" -t 3 \
  -map 0:v -map 1:a -c:v libx264 -preset ultrafast -g 60 -pix_fmt yuv420p -profile:v high -level 5.2 \
  -c:a aac -b:a 128k -movflags +faststart h264_2160p60.mp4
# 8) audio like tit-1170: MP3 first, then AC-3 5.1 (the engine plays MP3 via AudioToolbox since task 37)
ffmpeg -hide_banner -loglevel error -y "${video[@]}" "${audio[@]}" -t 4 -map 0:v -map 1:a -map 1:a "${x264[@]}" \
  -c:a:0 libmp3lame -b:a:0 128k -c:a:1 ac3 -b:a:1 384k -ac:a:1 6 -metadata:s:a:0 language=eng -metadata:s:a:1 language=eng \
  -movflags +faststart h264_mp3_ac3.mp4
# 9) MP3 in MOV (QuickTime identifier) and in MKV (A_MPEG/L3), 10) MPEG-2 MP3 (22.05 kHz mono, 576 per frame) in MP4
ffmpeg -hide_banner -loglevel error -y "${video[@]}" "${audio[@]}" -t 4 -map 0:v -map 1:a "${x264[@]}" \
  -c:a libmp3lame -b:a 128k h264_mp3.mov
ffmpeg -hide_banner -loglevel error -y "${video[@]}" "${audio[@]}" -t 4 -map 0:v -map 1:a "${x264[@]}" \
  -c:a libmp3lame -b:a 128k h264_mp3.mkv
ffmpeg -hide_banner -loglevel error -y "${video[@]}" -f lavfi -i "sine=frequency=440:sample_rate=22050" -t 4 -map 0:v -map 1:a \
  "${x264[@]}" -c:a libmp3lame -b:a 48k -ac 1 -movflags +faststart h264_mp3_22k_mono.mp4

ls -la *.mp4 *.mov *.m4v
