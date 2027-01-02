#!/bin/bash
# Faults only Linux can plant, against a server in Docker on another machine: a slowed disk and a busy processor.
#
#   scripts/performance/linux.sh SSH_HOST SERVER_SOURCES_WITH_LINUX_BUILD DISK    (for example linuxbox cinevia-src /dev/nvme0n1)
set -euo pipefail
cd "$(dirname "$0")/../.."
H=$1 SRC=$2 DISK=$3; TOOL=CineviaControl/.build/debug/control-tool; W=$(mktemp -d "${TMPDIR:-/tmp}/performance-linux.XXXXXX")
RUN="docker run -d --rm --cpus 2 --memory 1g -v ~/$SRC:/src:ro -v ~/$SRC-films:/films"
finish() { ssh "$H" "docker rm -f performance-fast performance-slow performance-load >/dev/null 2>&1; docker run --rm -v ~/$SRC-films:/films swift:6.4.2-noble sh -c 'rm -rf /films/*' ; rmdir ~/$SRC-films" || true; kill "${TUNNEL:-0}" 2>/dev/null || true; rm -rf "$W"; }
trap finish EXIT
START='B=/src/.build/debug/cinevia-server; mkdir -p /tmp/d; $B token create --data /tmp/d --name x --permissions read,play,manage | tail -1 > /tmp/token; exec $B start --source /films --data /tmp/d --address 0.0.0.0 --port 18443 --without-bonjour'
ssh "$H" "mkdir ~/$SRC-films && for i in 1 2; do head -c 600000000 /dev/urandom > ~/$SRC-films/Film\ \$i\ \(2000\).mkv; done
  $RUN --name performance-fast -p 127.0.0.1:18443:18443 swift:6.4.2-noble sh -c '$START' >/dev/null
  $RUN --name performance-slow -p 127.0.0.1:18444:18443 --device-read-bps $DISK:4mb swift:6.4.2-noble sh -c '$START' >/dev/null; sleep 6"
ssh -N -L 18443:127.0.0.1:18443 -L 18444:127.0.0.1:18444 "$H" & TUNNEL=$!
sleep 2
FAILED=0
check() {  # NAME CONTAINER PORT EXPRESSION
    local t; t=$(ssh "$H" "docker exec $2 cat /tmp/token")
    "$TOOL" performance --address "https://127.0.0.1:$3" --token "$t" --seconds 6 --link wired 2>"$W/err" | sed -n '/^{/,$p' > "$W/r.json" || true
    python3 -I - "$W/r.json" "$4" "$1" <<'P' || { FAILED=1; tail -2 "$W/err"; }
import json, sys
t = open(sys.argv[1]).read()
if not t: sys.exit("FAIL " + sys.argv[3] + ": no result")
d = json.loads(t); r = d["result"]; m = d["check"]
b = (r.get("bottleneck") or {}).get("code"); codes = [f["code"] for f in r["findings"]]
good = bool(eval(sys.argv[2])); s = m.get("machine", {})
print("ok  " if good else "FAIL", sys.argv[3], "| bottleneck", b, "|", codes, "| disk", m["disks"][0].get("sequential_mbit"), "network", m["network"]["average_mbit"],
      "film", m.get("film", {}).get("average_mbit"), "| processor own/others", s.get("own_cpu_percent"), s.get("foreign_cpu_percent"), "| cores", s.get("cores"))
sys.exit(0 if good else 1)
P
}
check "fast disk" performance-fast 18443 'b is None'
check "slowed disk" performance-slow 18444 'b == "disk_slow"'
# Lowest priority: takes only what nobody else wants
ssh "$H" "docker run -d --rm --name performance-load --cpu-shares 2 swift:6.4.2-noble sh -c 'for i in \$(seq \$(nproc)); do nice -n 19 timeout 50 sh -c \"while :; do :; done\" & done; wait' >/dev/null; sleep 2"
check "busy processor" performance-fast 18443 '"server_busy_foreign" in codes + [b]'
exit $FAILED
