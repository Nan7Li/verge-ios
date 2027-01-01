#!/bin/bash
# Asks the extension's part of the core what the app asks, without a tunnel. Meant for CI.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -x build/host ] || bash tools/host.sh
dir=$(mktemp -d); cp build/core/geo* "$dir"
build/host "$dir" 19090 test fresh > "$dir/log" 2>&1 & host=$!
trap 'kill $host 2>/dev/null; true' EXIT
for _ in $(seq 40); do grep -q "^ready\|^error" "$dir/log" && break; sleep .25; done
node tools/host-test.mjs || { tail -40 "$dir/log"; exit 1; }
# Without the app only a saved configuration starts.
mkdir "$dir/none"
if build/host "$dir/none" 19190 test > "$dir/none/log" 2>&1; then exit 1; fi
grep -q "open the app" "$dir/none/log"
