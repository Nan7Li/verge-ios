#!/bin/bash
# Shows what an idle core spends its memory on: the same program with more and more configuration. Meant for CI.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -x build/host ] || bash tools/host.sh
port=21000
try() { # name, configuration (empty: none), what to print besides
  local dir; dir=$(mktemp -d); cp build/core/geo* "$dir"; port=$((port + 10))
  [ -z "$2" ] || echo "$2" > "$dir/config.json"
  build/host "$dir" $port test $([ -n "$2" ] || echo fresh) > "$dir/log" 2>&1 & local id=$!
  for _ in $(seq 40); do grep -q "^ready\|^error" "$dir/log" && break; sleep .25; done
  sleep 4
  grep "^error" "$dir/log" || true
  echo "idle, $1: $(sudo footprint -p $id | grep -oE "Footprint: [0-9.]+ [KMG]B" | head -1), $(sudo footprint -p $id | grep -oE "phys_footprint_peak: .*")"
  [ -z "${3:-}" ] || sudo footprint -p $id | sed -n '/Dirty/,/TOTAL/p' | head -24
  kill $id; wait $id 2>/dev/null || true
}
make() { node -e '
const [n,d,g]=process.argv.slice(1).map(Number);const p=[...Array(n)].map((_,i)=>({name:"n"+i,type:"vless",server:"n"+i+".test",port:443,uuid:"b831381d-6324-4d53-ad4f-8cda48b30811",tls:true,network:"ws"}));
console.log(JSON.stringify({"log-level":"warning",proxies:p,"proxy-groups":[{name:"Main",type:"select",proxies:p.map(x=>x.name)}],rules:[...[...Array(d)].map((_,i)=>`DOMAIN-SUFFIX,a${i}.test,Main`),...(g>0?["GEOSITE,cn,DIRECT"]:[]),...(g>1?["GEOIP,CN,DIRECT"]:[]),...(g>2?["GEOSITE,category-ads-all,REJECT","GEOSITE,geolocation-!cn,Main"]:[]),"MATCH,Main"]}))' "$@"; }
try "no configuration" "" regions
try "1 node, 1 rule" "$(make 1 0 0)"
try "300 nodes" "$(make 300 0 0)"
try "30 nodes, 5000 rules" "$(make 30 5000 0)"
try "30 nodes, GEOSITE cn" "$(make 30 0 1)"
try "30 nodes, GEOSITE cn and GEOIP" "$(make 30 0 2)"
try "30 nodes, four lists" "$(make 30 0 3)"
VERGE_WORKERS=1 try "1 node, one worker thread" "$(make 1 0 0)" regions
