#!/bin/zsh
# MP4/M4V/MOV-Testdateien fuer den ISO-BMFF-Leser der Engine (Auftrag Engine 36), in Testdaten/ (nicht eingecheckt).
# Einzeln aufrufbar; werkzeuge/testdateien.sh ruft es am Ende auf. ffmpeg ist nur Werkzeug, keine Abhaengigkeit.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Testdaten
cd Testdaten

cat > mp4_kapitel.txt <<'META'
;FFMETADATA1
title=Testfilm MP4
[CHAPTER]
TIMEBASE=1/1000
START=0
END=4000
title=Anfang
[CHAPTER]
TIMEBASE=1/1000
START=4000
END=10000
title=Schluss
META

cat > mp4_untertitel.srt <<'SRT'
1
00:00:01,000 --> 00:00:03,000
Erster Untertitel

2
00:00:06,000 --> 00:00:08,500
Zweiter Untertitel
SRT

bild=(-f lavfi -i "testsrc2=size=1280x720:rate=24000/1001")
ton=(-f lavfi -i "sine=frequency=440:sample_rate=48000")
x264=(-c:v libx264 -preset veryfast -g 48 -bf 2 -pix_fmt yuv420p)

# 1) H.264 (B-Bilder) + AAC deutsch + tx3g-Untertitel + Kapitel, moov vorn
ffmpeg -hide_banner -loglevel error -y "${bild[@]}" "${ton[@]}" -i mp4_untertitel.srt -i mp4_kapitel.txt -t 10 \
  -map 0:v -map 1:a -map 2:s -map_metadata 3 -map_chapters 3 "${x264[@]}" -c:a aac -b:a 128k -c:s mov_text \
  -metadata:s:a:0 language=deu -metadata:s:s:0 language=deu -movflags +faststart h264_aac.mp4
# 2) dasselbe mit moov hinter mdat (ohne faststart)
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0 -c copy h264_aac_moov_hinten.mp4
# 3) QuickTime (.mov) und M4V
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy h264_aac.mov
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy -f ipod h264_aac.m4v
# 4) HEVC (hvc1) 10 Bit + AC-3 5.1 + E-AC-3 Stereo
ffmpeg -hide_banner -loglevel error -y "${bild[@]}" "${ton[@]}" -t 6 -map 0:v -map 1:a -map 1:a \
  -c:v libx265 -preset ultrafast -x265-params log-level=error:keyint=48 -pix_fmt yuv420p10le -tag:v hvc1 \
  -c:a:0 ac3 -b:a:0 384k -ac:a:0 6 -c:a:1 eac3 -b:a:1 192k -ac:a:1 2 hevc_ac3_eac3.mp4
# 5) fragmentiert: Fragment je Schluesselbild, mfra am Ende (ffmpeg-Standard)
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy \
  -movflags frag_keyframe+empty_moov+default_base_moof h264_aac_frag.mp4
# 6) fragmentiert ohne mfra, mit sidx (DASH-artig)
ffmpeg -hide_banner -loglevel error -y -i h264_aac.mp4 -map 0:v -map 0:a -c copy \
  -movflags frag_keyframe+empty_moov+default_base_moof+global_sidx+skip_trailer h264_aac_frag_sidx.mp4
# 7) 2160p60 H.264 wie Big Buck Bunny (tit-1170), kurz
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=size=3840x2160:rate=60" "${ton[@]}" -t 3 \
  -map 0:v -map 1:a -c:v libx264 -preset ultrafast -g 60 -pix_fmt yuv420p -profile:v high -level 5.2 \
  -c:a aac -b:a 128k -movflags +faststart h264_2160p60.mp4
# 8) Ton wie tit-1170: MP3 zuerst, dann AC-3 5.1 (MP3 spielt die Engine seit Auftrag 37 ueber AudioToolbox)
ffmpeg -hide_banner -loglevel error -y "${bild[@]}" "${ton[@]}" -t 4 -map 0:v -map 1:a -map 1:a "${x264[@]}" \
  -c:a:0 libmp3lame -b:a:0 128k -c:a:1 ac3 -b:a:1 384k -ac:a:1 6 -metadata:s:a:0 language=eng -metadata:s:a:1 language=eng \
  -movflags +faststart h264_mp3_ac3.mp4
# 9) MP3 in MOV (QuickTime-Kennung) und in MKV (A_MPEG/L3), 10) MPEG-2-MP3 (22,05 kHz mono, 576 je Rahmen) in MP4
ffmpeg -hide_banner -loglevel error -y "${bild[@]}" "${ton[@]}" -t 4 -map 0:v -map 1:a "${x264[@]}" \
  -c:a libmp3lame -b:a 128k h264_mp3.mov
ffmpeg -hide_banner -loglevel error -y "${bild[@]}" "${ton[@]}" -t 4 -map 0:v -map 1:a "${x264[@]}" \
  -c:a libmp3lame -b:a 128k h264_mp3.mkv
ffmpeg -hide_banner -loglevel error -y "${bild[@]}" -f lavfi -i "sine=frequency=440:sample_rate=22050" -t 4 -map 0:v -map 1:a \
  "${x264[@]}" -c:a libmp3lame -b:a 48k -ac 1 -movflags +faststart h264_mp3_22k_mono.mp4

ls -la *.mp4 *.mov *.m4v
