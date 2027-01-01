#!/bin/bash
# Runs the extension's part of the core without a tunnel, and asks it what the app asks. Meant for CI.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd); cd "$root"
swiftc -O -o build/host -import-objc-header Tunnel/Concord.h Tunnel/CoreSession.swift Tunnel/Gate.swift Tunnel/CoreHost.swift Tunnel/Automation.swift Tests/Host/main.swift \
  build/core/libconcord-host.a -lc++ -lresolv -liconv -framework Security -framework SystemConfiguration -framework Network
dir=$(mktemp -d); cp build/core/geo* "$dir"
build/host "$dir" 19090 test fresh > "$dir/log" 2>&1 & host=$!
trap 'kill $host 2>/dev/null; true' EXIT
for _ in $(seq 40); do grep -q "^ready\|^error" "$dir/log" && break; sleep .25; done
node tools/host-test.mjs || { tail -40 "$dir/log"; exit 1; }
# Without the app only a saved configuration starts.
mkdir "$dir/none"; build/host "$dir/none" 19190 test > "$dir/none/log" & none=$!; sleep 2; kill $none 2>/dev/null || true; grep -q "open the app" "$dir/none/log"
