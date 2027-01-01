#!/bin/bash
# Runs the app's own tests against the core on this machine's loopback, without a tunnel. Meant for CI.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -x build/host ] || bash tools/host.sh
swift build --build-tests > build-tests.log 2>&1 || { grep -E "error:" build-tests.log; exit 1; }
dir=$(mktemp -d); mkdir "$dir/new" "$dir/www"; cp build/core/geo* "$dir"; cp build/core/geo* "$dir/new"; echo ok > "$dir/www/index.html"
cat > "$dir/p.yaml" <<'Y'
proxies:
  - {name: "P 1/香港", type: http, server: 127.0.0.1, port: 19999}
Y
printf 'payload:\n  - "+.ads.test"\n' > "$dir/ads.yaml"
cat > "$dir/config.json" <<'J'
{"mixed-port": 17890, "external-controller": "0.0.0.0:1", "secret": "other", "mode": "rule", "log-level": "debug",
 "proxies": [{"name": "HK 01", "type": "http", "server": "127.0.0.1", "port": 19998}],
 "proxy-providers": {"sub": {"type": "file", "path": "./p.yaml"}},
 "proxy-groups": [{"name": "Main", "type": "select", "proxies": ["Auto", "DIRECT", "HK 01"], "use": ["sub"]},
  {"name": "Auto", "type": "url-test", "proxies": ["DIRECT", "HK 01"], "url": "http://127.0.0.1:19081/", "interval": 300}],
 "rule-providers": {"ads": {"type": "file", "behavior": "domain", "path": "./ads.yaml"}},
 "rules": ["RULE-SET,ads,REJECT", "DOMAIN-SUFFIX,example.com,Main", "MATCH,DIRECT"]}
J
python3 -m http.server 19081 --bind 127.0.0.1 --directory "$dir/www" >/dev/null 2>&1 & web=$!
build/host "$dir" 19090 test > "$dir/log" 2>&1 & core=$!
build/host "$dir/new" 19190 test fresh > "$dir/log2" 2>&1 & new=$!
trap 'kill $web $core $new; rm -rf "$dir"' EXIT
for log in log log2; do for _ in $(seq 60); do grep -q "^ready\|^error" "$dir/$log" && break; sleep .25; done; done
CORE=http://127.0.0.1:19090 FRESH=http://127.0.0.1:19190 swift test || { tail -50 "$dir/log" "$dir/log2"; exit 1; }
