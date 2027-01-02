#!/bin/bash
# Checks the performance check: servers of its own with test files, faults planted one by one, and every time the check has to
# name exactly that fault; without a fault it has to find nothing. Needs no device and touches no other server.
# Three groups run at the same time, each with its own server (a server allows one check at a time).
#
#   scripts/performance/acceptance.sh [SERVER_BINARY]
set -euo pipefail
cd "$(dirname "$0")/../.."
SERVER=${1:-Dependencies/cinevia/.build/debug/cinevia-server}
TOOL=CineviaControl/.build/debug/control-tool
W=$(mktemp -d "${TMPDIR:-/tmp}/performance.XXXXXX")
trap 'wait 2>/dev/null || true; rm -rf "$W"' EXIT
mkdir -p "$W/films"
for i in 1 2 3; do head -c 300000000 /dev/urandom > "$W/films/Film $i (2000).mkv"; done
BASE=$((20000 + RANDOM % 20000))

# group NUMBER: starts a server, then the function group_NUMBER
group() {
    D=$W/$1; PORT=$((BASE + $1 * 10)); PIDS=(); FAILED=0
    trap 'for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null || true; done' EXIT
    mkdir -p "$D"
    TOKEN=$("$SERVER" token create --data "$D/data" --name acceptance --permissions read,play,manage | tail -1)
    "$SERVER" start --source "$W/films" --data "$D/data" --address 127.0.0.1 --port $PORT --without-bonjour > "$D/server.log" 2>&1 & PIDS+=($!)
    local up=""
    for _ in $(seq 30); do curl -skf "https://127.0.0.1:$PORT/api/v2/health" > /dev/null && up=1 && break; sleep 0.5; done
    [ -n "$up" ] || { echo "FAIL the server did not start:"; tail -5 "$D/server.log"; return 1; }
    "group_$1"
    return $FAILED
}

# expect NAME EXPRESSION PORT [control-tool options]; r is the result, m the measurement
expect() {
    local name=$1 expression=$2 port=$3; shift 3
    "$TOOL" performance --address "https://127.0.0.1:$port" --token "$TOKEN" --seconds 6 "$@" > "$D/out" 2> "$D/err" || true
    sed -n '/^{/,$p' "$D/out" > "$D/result.json"
    if [ -s "$D/result.json" ] && python3 -I - "$D/result.json" "$expression" "$name" <<'P'
import json, sys
d = json.load(open(sys.argv[1])); r = d["result"]; m = d["check"]
codes = [f["code"] for f in r["findings"]]; b = (r.get("bottleneck") or {}).get("code")
g = {p["kind"]: p["grade"] for p in r["playable"]}
good = bool(eval(sys.argv[2]))
print("ok  " if good else "FAIL", sys.argv[3], "| bottleneck", b, "| findings", codes, "|", g, "| network", m["network"]["average_mbit"],
      m["network"]["worst_second_mbit"], "film", m.get("film", {}).get("average_mbit"), "ping", m["network"].get("idle_ms"), m["network"].get("loaded_ms"))
sys.exit(0 if good else 1)
P
    then :; else echo "FAIL $name: expected $expression"; tail -2 "$D/err"; FAILED=1; fi
}
proxy() { python3 scripts/performance/throttle.py "$@" & PIDS+=($!); sleep 0.6; }

group_1() {
    expect "nothing planted, nothing found" 'b is None and codes == [] and g["uhd"] == "good" and not r["incomplete"] and not m["film"]["interrupted"]' $PORT --link wired
    expect "frame rate not matched" 'b is None and codes == ["frame_rate_not_matched"]' $PORT --link wired --no-match
}
group_2() {
    proxy $((PORT + 1)) $PORT --mbit 20
    expect "slow Wi-Fi" 'b == "wifi_slow" and g["uhd"] == "poor" and g["dvd"] == "good"' $((PORT + 1)) --link wifi
    expect "slow network by cable" 'b == "network_slow"' $((PORT + 1)) --link wired
    expect "slow line from outside" 'b == "away_slow"' $((PORT + 1)) --link wifi --away
}
group_3() {
    proxy $((PORT + 1)) $PORT --gap 1.2 --every 3
    expect "Wi-Fi with breakdowns" 'b == "wifi_unsteady"' $((PORT + 1)) --link wifi
    proxy $((PORT + 2)) $PORT --delay 60
    expect "slow answers" '"network_delay" in codes' $((PORT + 2)) --link wired
}
JOBS=()
for n in 1 2 3; do (group $n) & JOBS+=($!); done
FAILED=0
for j in "${JOBS[@]}"; do wait "$j" || FAILED=1; done
exit $FAILED
