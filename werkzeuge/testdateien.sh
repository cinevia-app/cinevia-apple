#!/bin/zsh
# Erzeugt die Testdateien fuer die Engine in Testdaten/ (nicht eingecheckt).
# ffmpeg (Homebrew) ist hier nur Werkzeug, keine Abhaengigkeit der App.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p Testdaten
cd Testdaten

DAUER=${DAUER:-30}

# Kapitel als ffmetadata
cat > kapitel.txt <<'META'
;FFMETADATA1
title=Testfilm HDR10
[CHAPTER]
TIMEBASE=1/1000
START=0
END=10000
title=Anfang
[CHAPTER]
TIMEBASE=1/1000
START=10000
END=20000
title=Mitte
[CHAPTER]
TIMEBASE=1/1000
START=20000
END=30000
title=Ende
META

# Untertitel (erzeugt BlockGroups mit BlockDuration)
cat > untertitel.srt <<'SRT'
1
00:00:01,000 --> 00:00:04,000
Erster Untertitel

2
00:00:12,000 --> 00:00:15,000
Zweiter Untertitel
SRT

HDR="hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc"
HDR="$HDR:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1)"
HDR="$HDR:max-cll=1000,400:keyint=48:min-keyint=48:scenecut=0"

# 1) HEVC Main10 HDR10 1080p + AC-3 5.1 + AAC 2.0 + E-AC-3 2.0 + SRT + Kapitel
# Erst ein Videostrom, in dem x265 die HDR-Angaben nur in VUI und SEI schreibt.
# ffmpeg uebernimmt sie dabei nicht in den Container (Colour/MasteringMetadata fehlen):
# genau diese Datei behalten wir als Fall "nur Bitstrom".
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=1920x1080:rate=24000/1001:duration=$DAUER" \
  -vf "format=yuv420p10le" \
  -c:v libx265 -preset fast -crf 20 -profile:v main10 -x265-params "$HDR" \
  zwischen_hdr10.mkv

# Zweiter Durchgang: der Decoder liest die SEI, ffmpeg reicht sie an Encoder und Muxer weiter,
# damit landen Colour und MasteringMetadata im MKV-Kopf.
audio_und_rest=(
  -f lavfi -i "sine=frequency=440:duration=$DAUER:sample_rate=48000"
  -f lavfi -i "sine=frequency=660:duration=$DAUER:sample_rate=48000"
  -f lavfi -i "sine=frequency=880:duration=$DAUER:sample_rate=48000"
  -i untertitel.srt -i kapitel.txt
)
abbildung=(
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
ffmpeg -hide_banner -y -i zwischen_hdr10.mkv "${audio_und_rest[@]}" "${abbildung[@]}" \
  -vf "setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv" \
  -c:v libx265 -preset fast -crf 24 -profile:v main10 -x265-params "$HDR" \
  hevc10_hdr10_ac3_aac_eac3.mkv

# Variante ohne Container-Farbangaben (nur VUI/SEI im Bitstrom), Video unveraendert kopiert
ffmpeg -hide_banner -y -i zwischen_hdr10.mkv "${audio_und_rest[@]}" "${abbildung[@]}" \
  -c:v copy \
  hevc10_hdr10_nur_bitstrom.mkv
rm -f zwischen_hdr10.mkv

# 2) HEVC Main10 HDR10 2160p, kurz, nur AC-3
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=3840x2160:rate=24000/1001:duration=10" \
  -f lavfi -i "sine=frequency=440:duration=10:sample_rate=48000" \
  -vf "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv" \
  -c:v libx265 -preset ultrafast -crf 26 -profile:v main10 -x265-params "$HDR" \
  -ar 48000 -c:a ac3 -b:a 448k -ac 6 \
  hevc10_hdr10_2160p_ac3.mkv

# 2b) HEVC 8 Bit SDR 2160p, 23,976 und 24 Bilder/s, je 30 s (Auftrag Engine 33: 4K mit Glaettung in Arbeitsgroesse;
#     mit GLAETTUNG_ATTRAPPE_MS in engine-probe glaettung ohne Frame-Prozessor messbar)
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
  -f lavfi -i "testsrc2=size=1280x720:rate=25:duration=$DAUER" \
  -f lavfi -i "sine=frequency=550:duration=$DAUER:sample_rate=48000" \
  -c:v libx264 -preset fast -crf 23 -g 50 -pix_fmt yuv420p \
  -ar 48000 -c:a aac -b:a 160k -ac 2 \
  h264_aac.mkv

# 4) MPEG-2 Video (DVD-aehnlich, 720x576) fuer Spike 3, in MKV und als Elementarstrom
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=720x576:rate=25:duration=10" \
  -f lavfi -i "sine=frequency=440:duration=10:sample_rate=48000" \
  -c:v mpeg2video -b:v 5M -g 12 -bf 2 -pix_fmt yuv420p -aspect 16:9 \
  -ar 48000 -c:a ac3 -b:a 192k \
  mpeg2_ac3.mkv
ffmpeg -hide_banner -y -i mpeg2_ac3.mkv -map 0:v -c copy mpeg2.m2v

# 4b) DVD-Fassung wie vom Umwandler: H.264 720x576 anamorph (SAR 64:45, Matroska DisplayUnit 3 mit 16x9), AC-3 5.1;
#     dazu 4:3 (SAR 16:15) und eine Datei, die das Verhaeltnis nur in der VUI traegt (Container 720x576 quadratisch)
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=720x576:rate=25:duration=60" \
  -f lavfi -i "sine=frequency=440:duration=60:sample_rate=48000" \
  -c:v libx264 -preset fast -crf 23 -g 50 -pix_fmt yuv420p -aspect 16:9 \
  -ar 48000 -c:a ac3 -b:a 384k -ac 6 \
  dvd_umgewandelt_169.mkv
ffmpeg -hide_banner -y -i dvd_umgewandelt_169.mkv -t 10 -map 0 -c:a copy -c:v libx264 -preset fast -crf 23 -g 50 \
  -aspect 4:3 dvd_umgewandelt_43.mkv
ffmpeg -hide_banner -y -i dvd_umgewandelt_169.mkv -t 10 -map 0 -c copy -aspect 5:4 dvd_nur_vui_169.mkv
# ohne jede Angabe (Container quadratisch, VUI 1:1): Seitenverhaeltnis nur vom Server (anzeige_breite/anzeige_hoehe)
ffmpeg -hide_banner -y -i dvd_umgewandelt_169.mkv -t 10 -map 0 -c copy -bsf:v h264_metadata=sample_aspect_ratio=1/1 -aspect 5:4 \
  dvd_ohne_seitenverhaeltnis.mkv
# 4c) Kaputte Fuge wie beim Umwandler (Abschnittsgrenze): ein AC-3-Rahmen bei 20 s abgeschnitten, der naechste mit
#     demselben Zeitstempel (werkzeuge/kaputte-fuge.py, Groessen bleiben gleich, der Rest wird EBML-Void)
python3 ../werkzeuge/kaputte-fuge.py dvd_umgewandelt_169.mkv dvd_kaputte_fuge.mkv 20 40

# 4d) Ton mit gerundeten Zeitstempeln (Auftrag Engine 9, Punkt 0): Matroska rundet auf 1 ms; DTS 5.1 (10,667 ms je
#     Rahmen, die App dekodiert den Kern) als erste und AAC (21,333 ms) als zweite Tonspur, 30 s. Ohne Anschluss der
#     Zeitstempel lag zwischen jedem Paket eine Luecke oder Ueberlappung (Knistern); UI-Test TonZeitstempelTests
ffmpeg -hide_banner -y \
  -f lavfi -i "testsrc2=size=640x360:rate=24:duration=30" \
  -f lavfi -i "sine=frequency=1000:duration=30:sample_rate=48000" \
  -filter_complex "[1:a]pan=5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0[a6]" \
  -map 0:v -map "[a6]" -map 1:a \
  -c:v libx264 -preset fast -crf 28 -g 48 -pix_fmt yuv420p \
  -c:a:0 dca -strict -2 -b:a:0 1536k -c:a:1 aac -b:a:1 128k \
  -metadata:s:a:0 language=ger -metadata:s:a:1 language=eng \
  ton_gerundet.mkv

# 5) MPEG-TS/M2TS (Spike 2): Video unveraendert aus den MKV, 192-Byte-Pakete wie auf der Blu-ray
ffmpeg -hide_banner -y -i hevc10_hdr10_ac3_aac_eac3.mkv -map 0:v -map 0:a:0 -map 0:a:2 -c copy \
  -f mpegts -mpegts_m2ts_mode 1 hevc10_hdr10_ac3_eac3.m2ts
ffmpeg -hide_banner -y -i h264_aac.mkv -map 0:v -map 0:a -c:v copy -ar 48000 -c:a ac3 -b:a 384k -ac 6 \
  -f mpegts -mpegts_m2ts_mode 1 h264_ac3.m2ts
# 188-Byte-TS im DVB-Stil (AC-3 als Stream-Typ 0x06 mit AC-3-Deskriptor)
ffmpeg -hide_banner -y -i h264_aac.mkv -map 0:v -map 0:a -c:v copy -ar 48000 -c:a ac3 -b:a 192k \
  -f mpegts -mpegts_flags system_b h264_ac3_dvb.ts
# Blu-ray-LPCM (Stream-Typ 0x80, 4-Byte-Kopf, big-endian): 16 Bit Stereo und 24 Bit Stereo
ffmpeg -hide_banner -y -i h264_aac.mkv -t 10 -map 0:v -map 0:a -map 0:a -c:v copy -ar 48000 \
  -c:a:0 pcm_bluray -sample_fmt:a:0 s16 -c:a:1 pcm_bluray -sample_fmt:a:1 s32 \
  -f mpegts -mpegts_m2ts_mode 1 h264_lpcm.m2ts
# Server weg und wieder da (Engine 12): 4 Minuten H.264 mit 8 Mbit/s und AAC, laenger als Frist und Vorauslesen
# (werkzeuge/verbindung-attrappe.py --lange-datei)
ffmpeg -hide_banner -y -f lavfi -i testsrc2=size=1920x1080:rate=24000/1001 -f lavfi -i sine=frequency=440:sample_rate=48000 \
  -t 240 -map 0:v -map 1:a -c:v libx264 -preset veryfast -b:v 8M -maxrate 8M -bufsize 16M -g 48 -pix_fmt yuv420p \
  -c:a aac -b:a 128k lang_h264_aac.mkv

# 6) MP4/M4V/MOV fuer den ISO-BMFF-Leser (Engine 36)
../werkzeuge/testdateien-mp4.sh

ls -la
