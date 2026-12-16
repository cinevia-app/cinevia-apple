#!/bin/zsh
# Umgebung der UI-Suiten (iOS, tvOS): Demo-Server, seine Varianten und alle Attrappen, die die Suiten lesen.
# Auftrag Engine 48, Schritt 2: vorher fehlten Spulmedium, lange Datei der Verbindung, Neustart, Demo ohne tesseract,
# Umwandeln ohne verwalten, Merkliste ohne, synthetischer Katalog, Poster-Herkunft und Winkel (14 bis 15 Tests je
# Suite uebersprungen). Uebrig bleiben, was einen echten Server (0.2.0+, zwei lokale) oder ein Geraet braucht.
#
#   werkzeuge/ui-umgebung.sh start     # alles im Hintergrund; Logs und PIDs in build/ui-umgebung/
#   werkzeuge/ui-umgebung.sh stopp     # alles beenden
#   werkzeuge/ui-umgebung.sh neu       # stopp + start (frischer Demo-Server je Suite)
#   . werkzeuge/ui-umgebung.sh env     # TEST_RUNNER_FILMHORT_* in die Shell laden (fuer xcodebuild test)
#
# Ports: 8799 Demo, 8786 Demo ohne tesseract, 8788 Demo Poster-Herkunft, 8781 Demo synthetisch (1600),
# 8790/8791 Verbindung (lange Datei, gedrosselt), 8787 Neustart, 8792 Bilder-Quellen, 8795/8794/8793/8784 Umwandeln
# (normal, ohne pflegen, anamorph, ohne verwalten), 8796 Merkliste ohne, 8651 Winkel (range-server).
# Nur 127.0.0.1, nur Attrappen und der Beispielserver aus dem Submodul; nie der Pi.

# Hintergrundjobs nicht niedriger einstufen (zsh BG_NICE): unter Last kamen die Attrappen sonst minutenlang nicht
# zum Zug und lauschten nicht
setopt NO_BG_NICE
R=${0:A:h:h}
O=$R/build/ui-umgebung
W=$R/werkzeuge

umgebung() {
  export TEST_RUNNER_FILMHORT_SERVER=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_TOKEN=demo
  export TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_DEMO_TOKEN=demo
  export TEST_RUNNER_FILMHORT_DEMO_OHNE_TESSERACT=http://127.0.0.1:8786
  export TEST_RUNNER_FILMHORT_POSTER_SERVER=http://127.0.0.1:8788
  export TEST_RUNNER_FILMHORT_SYNTHETISCH=http://127.0.0.1:8781
  export TEST_RUNNER_FILMHORT_BILDER=http://127.0.0.1:8792
  export TEST_RUNNER_FILMHORT_VERBINDUNG=http://127.0.0.1:8790 TEST_RUNNER_FILMHORT_VERBINDUNG_STEUER=http://127.0.0.1:8791
  export TEST_RUNNER_FILMHORT_NEUSTART=http://127.0.0.1:8787
  export TEST_RUNNER_FILMHORT_UMWANDELN=http://127.0.0.1:8795 TEST_RUNNER_FILMHORT_UMWANDELN_OHNE=http://127.0.0.1:8794
  export TEST_RUNNER_FILMHORT_UMWANDELN_ANAMORPH=http://127.0.0.1:8793
  export TEST_RUNNER_FILMHORT_UMWANDELN_OHNE_VERWALTEN=http://127.0.0.1:8784
  export TEST_RUNNER_FILMHORT_OHNE_MERKLISTE=http://127.0.0.1:8796
  export TEST_RUNNER_FILMHORT_WINKELMEDIUM=http://127.0.0.1:8651/bdmv-winkel/
  export TEST_RUNNER_FILMHORT_SPULMEDIUM=$R/build/spulen/lang.mkv
}

# Ein Prozess im Hintergrund mit Log und PID-Datei
hinter() {
  local name=$1; shift
  nohup "$@" > $O/$name.log 2>&1 &
  echo $! > $O/$name.pid
}

warte_port() {
  local port=$1 n=0
  until nc -z 127.0.0.1 $port 2>/dev/null; do
    (( ++n > 600 )) && { echo "Port $port kommt nicht hoch (siehe $O)"; return 1; }
    sleep 0.5
  done
}

spulmedium() {
  # docs/geraetetest.md, Lauf X: 300 s, fuenf Kapitel zu 60 s; 4:2:0 (das Kommando dort ergibt 4:4:4, das der
  # Simulator verwirft, offen.md "Simulator")
  [[ -s $R/build/spulen/lang.mkv ]] && return
  mkdir -p $R/build/spulen
  { echo ";FFMETADATA1"; for i in 0 1 2 3 4; do
      echo "[CHAPTER]"; echo "TIMEBASE=1/1000"; echo "START=$((i * 60000))"; echo "END=$(((i + 1) * 60000))"; echo "title=Kapitel $((i + 1))"
    done; } > $R/build/spulen/kap.txt
  timeout 600 ffmpeg -v error -y -f lavfi -i testsrc=size=640x360:rate=25:duration=300 -f lavfi -i sine=frequency=440:duration=300 \
    -i $R/build/spulen/kap.txt -map_metadata 2 -map 0 -map 1 -c:v libx264 -pix_fmt yuv420p -preset ultrafast -crf 35 -g 50 -c:a aac -b:a 64k \
    $R/build/spulen/lang.mkv
}

start() {
  mkdir -p $O
  spulmedium || { echo "Spulmedium nicht erzeugt"; return 1; }
  $W/demo-server.sh --hintergrund > $O/demo.log 2>&1
  DEMO_OHNE_TESSERACT=1 DEMO_PORT=8786 $W/demo-server.sh --hintergrund > $O/demo-ohne-tesseract.log 2>&1
  DEMO_POSTER_HERKUNFT=1 DEMO_PORT=8788 $W/demo-server.sh --hintergrund > $O/demo-herkunft.log 2>&1
  DEMO_SYNTHETISCH=1600 DEMO_PORT=8781 $W/demo-server.sh --hintergrund > $O/demo-synthetisch.log 2>&1
  warte_port 8799 || return 1
  hinter verbindung python3 $W/verbindung-attrappe.py --lange-datei $R/Testdaten/lang_h264_aac.mkv --drossel 16000
  hinter neustart python3 $W/aktualisierung-attrappe.py --port 8787 --schritt 1 --neustart 5 --ansage 6 --warten 3
  hinter bilder python3 $W/bilder-quellen-attrappe.py
  hinter umwandeln python3 $W/umwandeln-attrappe.py --schritt 3
  hinter umwandeln-ohne python3 $W/umwandeln-attrappe.py --port 8794 --ohne-pflegen
  hinter umwandeln-anamorph python3 $W/umwandeln-attrappe.py --port 8793 --umgewandelt --umgewandelt-datei $R/Testdaten/dvd_umgewandelt_169.mkv
  hinter umwandeln-ohne-verwalten python3 $W/umwandeln-attrappe.py --port 8784 --ohne-verwalten
  hinter merkliste-ohne python3 $W/merkliste-attrappe.py --port 8796 --ohne-merkliste
  hinter winkel python3 $W/range-server.py $R/Testdaten/winkel 8651
  for p in 8786 8788 8781 8790 8787 8792 8795 8794 8793 8784 8796 8651; do warte_port $p || return 1; done
  echo "UI-Umgebung bereit (Logs in $O)"
}

stopp() {
  for f in $O/*.pid(N); do kill $(cat $f) 2>/dev/null; rm -f $f; done
  $W/demo-server.sh --stopp > /dev/null 2>&1
  DEMO_OHNE_TESSERACT=1 DEMO_PORT=8786 $W/demo-server.sh --stopp > /dev/null 2>&1
  DEMO_POSTER_HERKUNFT=1 DEMO_PORT=8788 $W/demo-server.sh --stopp > /dev/null 2>&1
  DEMO_SYNTHETISCH=1600 DEMO_PORT=8781 $W/demo-server.sh --stopp > /dev/null 2>&1
  sleep 1
}

case ${1:-} in
  start) start ;;
  stopp) stopp ;;
  neu) stopp; start ;;
  env) umgebung ;;
  *) echo "Aufruf: $0 start|stopp|neu|env"; return 2 2>/dev/null || exit 2 ;;
esac
