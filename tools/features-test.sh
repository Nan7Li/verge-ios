#!/bin/bash
# Failover, scenes, list updates, the network test and Tailscale, with the real core.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d); key='Authorization: Bearer test'; core=http://127.0.0.1:19390
cp build/core/geoip.metadb build/core/geosite.dat "$dir/"
cat > "$dir/config.json" <<'Y'
{"mixed-port":18991,"log-level":"info","proxies":[{"name":"bad","type":"http","server":"127.0.0.1","port":1},{"name":"worse","type":"http","server":"127.0.0.1","port":2},
{"name":"good","type":"http","server":"127.0.0.1","port":18991},{"name":"Verge-Tailscale","type":"tailscale","hostname":"verge-test","state-dir":"./verge-tailscale","udp":true}],
"proxy-groups":[{"name":"Main","type":"select","proxies":["bad","DIRECT","worse","good"]}],
"rules":["DOMAIN-SUFFIX,gstatic.com,DIRECT","DOMAIN-SUFFIX,cloudflare.com,DIRECT","GEOSITE,cn,DIRECT","GEOIP,CN,DIRECT","MATCH,Main"]}
Y
mkfifo "$dir/in"
build/core/verge-core "$dir" 19390 test > "$dir/log" 2>&1 < "$dir/in" & pid=$!
exec 3> "$dir/in"
trap 'code=$?; [ $code = 0 ] || tail -40 "$dir/log"; kill $pid; rm -rf "$dir"' EXIT
api() { curl --fail-with-body -sS -m 30 -H "$key" "$core$1" "${@:2}"; }
now() { api /proxies/Main | node -pe 'JSON.parse(require("fs").readFileSync(0)).now'; }
size() { if command -v footprint >/dev/null; then echo "$1: $(footprint -p $pid | grep -oE "Footprint: [0-9.]+ [KMG]B" | head -1)"; fi; }
for _ in $(seq 30); do curl -fs -H "$key" $core/version >/dev/null && break; sleep 1; done
peak() { if command -v footprint >/dev/null; then echo "$1: $(footprint -p $pid | grep -oE "phys_footprint_peak: .*" || true)"; fi; }
size "before"; peak "peak of the start"
api /verge/automation -X PUT -d '{"failover":{"on":true,"threshold":2,"cooldown":60,"interval":1},"scenes":[{"network":"cellular","mode":"global","group":"Main","node":"DIRECT"}]}'
for _ in $(seq 30); do [ "$(now)" = good ] && break; sleep 1; done
[ "$(now)" = good ] || { echo "no failover"; exit 1; }
id=$(api /verge/automation | node -pe 'const s=JSON.parse(require("fs").readFileSync(0)); if(s.events.length!==1||s.events[0].previous!=="bad")throw 1; s.events[0].id')
api "/verge/automation/$id/revert" -X POST; [ "$(now)" = bad ] || { echo "no revert"; exit 1; }
echo "failover ok"
echo wifi >&3; sleep 1; echo cellular >&3; sleep 1; echo wifi >&3; sleep 4
[ "$(now)" = bad ] || { echo "a short change ran the scene"; exit 1; }
echo cellular >&3; sleep 4
[ "$(now)" = DIRECT ] && api /configs | grep -q '"mode":"global"' || { echo "no scene"; exit 1; }
echo "scene ok"
api /configs -X PATCH -d '{"mode":"rule"}'
for list in geoip.metadb geosite.dat; do api /verge/lists/$list -X PUT --data-binary @build/core/$list; done
echo broken > "$dir/broken"
for list in geoip.metadb geosite.dat; do if api /verge/lists/$list -X PUT --data-binary @"$dir/broken" 2>/dev/null; then echo "took a broken $list"; exit 1; fi; done
size "after new lists"; peak "peak with new lists"
api /version >/dev/null; echo "lists ok"
api "/verge/fetch?via=DIRECT&url=https%3A%2F%2Fwww.cloudflare.com%2Fcdn-cgi%2Ftrace" | grep -q colo= ; echo "fetch ok"
api /verge/tailscale || { grep -i tailscale "$dir/log" | tail; exit 1; }; size "with Tailscale"
for _ in $(seq 15); do api /verge/tailscale | grep -q login.tailscale.com && break; sleep 1; done
api /verge/tailscale | grep -q login.tailscale.com; echo "Tailscale ok"
size "after Tailscale asked for a login"
if command -v footprint >/dev/null; then footprint -p $pid | grep -oE "phys_footprint_peak: .*" || true; fi
