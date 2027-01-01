#!/bin/bash
# Runs the tests against a real Mihomo on this machine's loopback. Meant for CI.
set -euo pipefail
version=v1.19.36
dir=$(mktemp -d)
curl -fsSL --retry 3 "https://github.com/MetaCubeX/mihomo/releases/download/$version/mihomo-darwin-arm64-$version.gz" | gunzip > "$dir/mihomo"
chmod +x "$dir/mihomo"
cat > "$dir/p.yaml" <<'Y'
proxies:
  - {name: "P 1/香港", type: http, server: 127.0.0.1, port: 19999}
Y
cat > "$dir/config.yaml" <<'Y'
mixed-port: 17890
external-controller: 127.0.0.1:19090
secret: test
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
mkdir "$dir/www"; echo ok > "$dir/www/index.html"
python3 -m http.server 19091 --bind 127.0.0.1 --directory "$dir/www" >/dev/null 2>&1 & web=$!
"$dir/mihomo" -d "$dir" > "$dir/log" 2>&1 & core=$!
trap 'kill $web $core; rm -rf "$dir"' EXIT
for _ in $(seq 30); do curl -fs -H 'Authorization: Bearer test' http://127.0.0.1:19090/version && break; sleep 1; done
MIHOMO=http://127.0.0.1:19090 swift test || { tail -50 "$dir/log"; exit 1; }
