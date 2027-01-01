#!/bin/bash
# Builds the extension's part of the core as a program for this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
bash tools/concord.sh host
swiftc -O -o build/host -import-objc-header Tunnel/Concord.h Tunnel/CoreSession.swift Tunnel/Gate.swift Tunnel/CoreHost.swift Tunnel/Automation.swift Tests/Host/main.swift \
  build/core/libconcord-host.a -lc++ -lresolv -liconv -framework Security -framework SystemConfiguration -framework Network
