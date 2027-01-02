#!/bin/zsh
# Environment of the UI suites (iOS, tvOS): demo server, its variants and all mocks the suites read.
# Task Engine 48, step 2: before, the seek medium, the connection's long file, restart, demo without tesseract,
# transcode without manage, without watchlist, synthetic catalog, poster origin and angles were missing (14 to 15 tests
# per suite skipped). What remains needs a real server (0.2.0+, two local ones) or a device.
#
#   scripts/ui-environment.sh start       # everything in the background; logs and PIDs in build/ui-environment/
#   scripts/ui-environment.sh stop        # stop everything
#   scripts/ui-environment.sh restart     # stop + start (fresh demo server per suite)
#   . scripts/ui-environment.sh env       # load TEST_RUNNER_CINEVIA_* into the shell (for xcodebuild test)
#
# Ports: 8799 demo, 8786 demo without tesseract, 8788 demo poster origin, 8781 demo synthetic (1600),
# 8790/8791 connection (long file, throttled), 8787 restart, 8792 image sources, 8795/8794/8793/8784 transcode
# (normal, without maintain, anamorphic, without manage), 8796 without watchlist, 8651 angles (range-server).
# Only 127.0.0.1, only mocks and the example server from the submodule; never the Pi.

# Do not lower the priority of background jobs (zsh BG_NICE): under load the mocks otherwise did not get their turn
# for minutes and did not listen
setopt NO_BG_NICE
R=${0:A:h:h}
O=$R/build/ui-environment
W=$R/scripts
SEEK_MEDIUM=$R/build/seek/long.mkv

environment() {
  export TEST_RUNNER_CINEVIA_SERVER=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_TOKEN=demo
  export TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_DEMO_TOKEN=demo
  export TEST_RUNNER_CINEVIA_DEMO_WITHOUT_TESSERACT=http://127.0.0.1:8786
  export TEST_RUNNER_CINEVIA_POSTER_SERVER=http://127.0.0.1:8788
  export TEST_RUNNER_CINEVIA_SYNTHETIC=http://127.0.0.1:8781
  export TEST_RUNNER_CINEVIA_FRAMES=http://127.0.0.1:8792
  export TEST_RUNNER_CINEVIA_CONNECTION=http://127.0.0.1:8790 TEST_RUNNER_CINEVIA_CONNECTION_CONTROL=http://127.0.0.1:8791
  export TEST_RUNNER_CINEVIA_RESTART=http://127.0.0.1:8787
  export TEST_RUNNER_CINEVIA_TRANSCODE=http://127.0.0.1:8795 TEST_RUNNER_CINEVIA_TRANSCODE_WITHOUT=http://127.0.0.1:8794
  export TEST_RUNNER_CINEVIA_TRANSCODE_ANAMORPHIC=http://127.0.0.1:8793
  export TEST_RUNNER_CINEVIA_TRANSCODE_WITHOUT_MANAGE=http://127.0.0.1:8784
  export TEST_RUNNER_CINEVIA_WITHOUT_WATCHLIST=http://127.0.0.1:8796
  export TEST_RUNNER_CINEVIA_ANGLE_MEDIA=http://127.0.0.1:8651/bdmv-angles/
  export TEST_RUNNER_CINEVIA_SEEK_MEDIA=$SEEK_MEDIUM
}

# One process in the background with log and PID file
background() {
  local name=$1; shift
  nohup "$@" > $O/$name.log 2>&1 &
  echo $! > $O/$name.pid
}

wait_port() {
  local port=$1 n=0
  until nc -z 127.0.0.1 $port 2>/dev/null; do
    (( ++n > 600 )) && { echo "Port $port does not come up (see $O)"; return 1; }
    sleep 0.5
  done
}

seek_medium() {
  # docs/device-test.md, run X: 300 s, five chapters of 60 s; 4:2:0 (the command there gives 4:4:4, which the
  # simulator rejects, offen.md "Simulator")
  [[ -s $SEEK_MEDIUM ]] && return
  mkdir -p ${SEEK_MEDIUM:h}
  { echo ";FFMETADATA1"; for i in 0 1 2 3 4; do
      echo "[CHAPTER]"; echo "TIMEBASE=1/1000"; echo "START=$((i * 60000))"; echo "END=$(((i + 1) * 60000))"; echo "title=Chapter $((i + 1))"
    done; } > ${SEEK_MEDIUM:h}/chapters.txt
  timeout 600 ffmpeg -v error -y -f lavfi -i testsrc=size=640x360:rate=25:duration=300 -f lavfi -i sine=frequency=440:duration=300 \
    -i ${SEEK_MEDIUM:h}/chapters.txt -map_metadata 2 -map 0 -map 1 -c:v libx264 -pix_fmt yuv420p -preset ultrafast -crf 35 -g 50 -c:a aac -b:a 64k \
    $SEEK_MEDIUM
}

start() {
  mkdir -p $O
  seek_medium || { echo "Seek medium not generated"; return 1; }
  $W/demo-server.sh --background > $O/demo.log 2>&1
  DEMO_WITHOUT_TESSERACT=1 DEMO_PORT=8786 $W/demo-server.sh --background > $O/demo-without-tesseract.log 2>&1
  DEMO_POSTER_ORIGIN=1 DEMO_PORT=8788 $W/demo-server.sh --background > $O/demo-origin.log 2>&1
  DEMO_SYNTHETIC=1600 DEMO_PORT=8781 $W/demo-server.sh --background > $O/demo-synthetic.log 2>&1
  wait_port 8799 || return 1
  background connection python3 $W/connection-mock.py --long-file $R/TestData/long_h264_aac.mkv --throttle 16000
  background restart python3 $W/update-mock.py --port 8787 --step 1 --restart 5 --announce 6 --wait 3
  background image-sources python3 $W/image-sources-mock.py
  background transcode python3 $W/convert-mock.py --step 3
  background transcode-without python3 $W/convert-mock.py --port 8794 --without-maintain
  background transcode-anamorphic python3 $W/convert-mock.py --port 8793 --converted --converted-file $R/TestData/dvd_transcoded_169.mkv
  background transcode-without-manage python3 $W/convert-mock.py --port 8784 --without-manage
  background without-watchlist python3 $W/watchlist-mock.py --port 8796 --without-watchlist
  background angle python3 $W/range-server.py $R/TestData/angle 8651
  for p in 8786 8788 8781 8790 8787 8792 8795 8794 8793 8784 8796 8651; do wait_port $p || return 1; done
  echo "UI environment ready (logs in $O)"
}

stop() {
  for f in $O/*.pid(N); do kill $(cat $f) 2>/dev/null; rm -f $f; done
  $W/demo-server.sh --stop > /dev/null 2>&1
  DEMO_WITHOUT_TESSERACT=1 DEMO_PORT=8786 $W/demo-server.sh --stop > /dev/null 2>&1
  DEMO_POSTER_ORIGIN=1 DEMO_PORT=8788 $W/demo-server.sh --stop > /dev/null 2>&1
  DEMO_SYNTHETIC=1600 DEMO_PORT=8781 $W/demo-server.sh --stop > /dev/null 2>&1
  sleep 1
}

case ${1:-} in
  start) start ;;
  stop) stop ;;
  restart) stop; start ;;
  env) environment ;;
  *) echo "Usage: $0 start|stop|restart|env"; return 2 2>/dev/null || exit 2 ;;
esac
