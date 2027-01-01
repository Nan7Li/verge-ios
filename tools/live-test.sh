#!/bin/bash
# Runs the tests against the app's own core on this machine's loopback, without a tunnel. Meant for CI.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
swift build --build-tests > build-tests.log 2>&1 & tests=$!
bash tools/core.sh host
wait $tests || { grep -E "error:" build-tests.log; exit 1; }
dir=$(mktemp -d)
cat > "$dir/p.yaml" <<'Y'
proxies:
  - {name: "P 1/香港", type: http, server: 127.0.0.1, port: 19999}
Y
# YAML is fine here too: the core reads the saved file with the same parser.
cat > "$dir/config.json" <<'Y'
mixed-port: 17890
external-controller: 0.0.0.0:1
secret: other
mode: rule
log-level: debug
proxies:
  - {name: HK 01, type: http, server: 127.0.0.1, port: 19998}
proxy-providers:
  sub: {type: file, path: ./p.yaml}
proxy-groups:
  - {name: Main, type: select, proxies: [Auto, DIRECT, HK 01], use: [sub]}
  - {name: Auto, type: url-test, proxies: [DIRECT, HK 01], url: "http://127.0.0.1:19091/", interval: 300}
rule-providers:
  ads: {type: inline, behavior: domain, payload: ["+.ads.test"]}
rules:
  - RULE-SET,ads,REJECT
  - DOMAIN-SUFFIX,example.com,Main
  - MATCH,DIRECT
Y
cp "$dir/config.json" "$dir/original"
mkdir "$dir/www" "$dir/new"; echo ok > "$dir/www/index.html"
python3 -m http.server 19091 --bind 127.0.0.1 --directory "$dir/www" >/dev/null 2>&1 & web=$!
build/core/verge-core "$dir" 19090 test > "$dir/log" 2>&1 & core=$!
build/core/verge-core "$dir/new" 19092 test fresh > "$dir/log2" 2>&1 & new=$!
trap 'kill $web $core $new; rm -rf "$dir"' EXIT
for port in 19090 19092; do
  for _ in $(seq 30); do curl -fs -H 'Authorization: Bearer test' http://127.0.0.1:$port/version && break; sleep 1; done
done
MIHOMO=http://127.0.0.1:19090 FRESH=http://127.0.0.1:19092 ORIGINAL="$dir/original" swift test || { tail -50 "$dir/log" "$dir/log2"; exit 1; }
# A start without the app needs a saved configuration.
mkdir "$dir/none"
if build/core/verge-core "$dir/none" 19093 test > "$dir/log3" 2>&1; then exit 1; fi
grep -q "open the app" "$dir/log3"
