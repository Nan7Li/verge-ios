#!/bin/bash
# Captures real HTTPS requests with the core and measures it while large files pass the capture.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=$(mktemp -d); key='Authorization: Bearer test'; core=http://127.0.0.1:19290
cp build/core/geoip.metadb build/core/geosite.dat "$dir/"
ip=$(ipconfig getifaddr en0 2>/dev/null || hostname -I | cut -d' ' -f1)
cat > "$dir/config.json" <<Y
{"mixed-port":17991,"log-level":"info","hosts":{"big.test":"$ip"},"proxies":[{"name":"n","type":"http","server":"127.0.0.1","port":1}],
"proxy-groups":[{"name":"Main","type":"select","include-all":true,"proxies":["DIRECT"]}],"rules":["GEOSITE,cn,DIRECT","GEOIP,CN,DIRECT","MATCH,DIRECT"]}
Y
head -c 100000000 /dev/zero > "$dir/big"
node -e 'require("http").createServer((q,r)=>require("fs").createReadStream(process.argv[1]+"/big").pipe(r)).listen(19292,"0.0.0.0")' "$dir" & web=$!
build/core/verge-core "$dir" 19290 test > "$dir/log" 2>&1 < /dev/null & pid=$!
trap 'code=$?; [ $code = 0 ] || tail -30 "$dir/log"; kill $web $pid; rm -rf "$dir"' EXIT
size() { if command -v footprint >/dev/null; then echo "$1: $(footprint -p $pid | grep -oE "Footprint: [0-9.]+ [KMG]B" | head -1)"; fi; }
for _ in $(seq 30); do curl -fs -H "$key" $core/version >/dev/null && break; sleep 1; done
size "before the capture"
curl -fsS -X PUT -H "$key" -d '{"hosts":["example.com","*.github.com","big.test"],"blockQUIC":true}' $core/verge/capture
state=$(curl -fsS -H "$key" $core/verge/capture)
get() { node -pe 'JSON.parse(process.argv[1])[process.argv[2]]' "$state" "$1"; }
curl -fsS "$(get certificate)" > "$dir/ca.pem"
size "with the capture"
for site in https://example.com/ https://api.github.com/zen; do
  curl -fsS -m 20 --cacert "$dir/ca.pem" -x http://127.0.0.1:17991 -o /dev/null -w "%{http_code} %{http_version} $site\n" $site
done
pids=(); for _ in 1 2 3 4 5 6; do curl -fsS --limit-rate 30M -m 40 -x http://127.0.0.1:17991 -o /dev/null http://big.test:19292/big & pids+=($!); done
sleep 2; size "during 6 captured downloads"
for p in "${pids[@]}"; do wait "$p"; done
size "after them"
curl -fsS -H "X-Tap-Token: $(get token)" "http://$(get api)/api/flows" | node -e '
const f=JSON.parse(require("fs").readFileSync(0)).flows;for(const x of f)console.log(x.method,x.scheme,x.host,x.path,x.status,x.res_size);
if(!f.some(x=>x.host.startsWith("example.com")&&x.scheme==="https"&&x.status===200)||f.length<8)process.exit(1)'
curl -fsS -X DELETE -H "$key" $core/verge/capture
curl -fsS -m 20 -x http://127.0.0.1:17991 -o /dev/null https://example.com/
size "after the capture"
if command -v footprint >/dev/null; then footprint -p $pid | grep -oE "phys_footprint_peak: .*" || true; fi
