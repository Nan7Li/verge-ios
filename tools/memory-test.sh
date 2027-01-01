#!/bin/bash
# Measures the core with large rule lists, 300 nodes and traffic. macOS counts memory the way iOS does.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
cp build/core/geoip.metadb build/core/geosite.dat "$dir/"
node -e '
const p=[...Array(300)].map((_,i)=>({name:"n"+i,type:"vless",server:"n"+i+".test",port:443,uuid:"b831381d-6324-4d53-ad4f-8cda48b30811",tls:true,network:"ws"}));
const names=p.map(x=>x.name);
console.log(JSON.stringify({"mixed-port":17990,"log-level":"info",proxies:p,"proxy-groups":[{name:"Main",type:"select",proxies:names}],
rules:[...[...Array(5000)].map((_,i)=>`DOMAIN-SUFFIX,a${i}.test,Main`),"GEOSITE,category-ads-all,REJECT","GEOSITE,geolocation-!cn,Main","GEOSITE,cn,DIRECT","GEOIP,private,DIRECT","GEOIP,CN,DIRECT","MATCH,DIRECT"]}))' > "$dir/config.json"
head -c 200000000 /dev/zero > "$dir/big"
python3 -m http.server 19191 --bind 127.0.0.1 --directory "$dir" >/dev/null 2>&1 & web=$!
build/core/verge-core "$dir" 19190 test > "$dir/log" 2>&1 & core=$!
trap 'kill $web $core; rm -rf "$dir"' EXIT
size() { echo "$1: $(footprint -p $core | grep -oE "Footprint: [0-9.]+ [KMG]B" | head -1)"; }
for _ in $(seq 30); do curl -fs -H 'Authorization: Bearer test' http://127.0.0.1:19190/version >/dev/null && break; sleep 1; done
sleep 3; size "after the start"
curl -sv -m 5 -x http://127.0.0.1:17990 -o /dev/null http://127.0.0.1:19191/config.json 2>&1 | grep -E "^[<>]|curl:" || true
pids=(); for _ in 1 2 3 4 5 6 7 8; do curl -fsS --limit-rate 40M -m 30 -x http://127.0.0.1:17990 -o /dev/null http://127.0.0.1:19191/big & pids+=($!); done
sleep 2; size "during 8 downloads"
for pid in "${pids[@]}"; do wait "$pid" || { tail -20 "$dir/log"; exit 1; }; done
curl -fsS -X PUT -H 'Authorization: Bearer test' --data-binary @"$dir/config.json" http://127.0.0.1:19190/verge/config
size "after a second configuration"
footprint -p $core | grep -oE "phys_footprint_peak: .*" || true
tail -3 "$dir/log"
