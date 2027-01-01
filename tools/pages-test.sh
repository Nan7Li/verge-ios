#!/bin/bash
# Opens every page in the simulator with demo data and fails when the app is gone afterwards.
set -euo pipefail
cd "$(dirname "$0")/.."
id=$(xcrun simctl list devices available -j | node -pe 'Object.values(JSON.parse(require("fs").readFileSync(0)).devices).flat().filter(d=>d.name.startsWith("iPhone")).at(-1).udid')
xcrun simctl bootstatus "$id" -b > /dev/null & boot=$!
brew install xcodegen > /dev/null
mkdir -p build/core && touch build/core/geoip.metadb build/core/geosite.dat
xcodegen generate > /dev/null
xcodebuild -project Verge.xcodeproj -scheme Verge -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ARCHS=arm64 build | grep -E "error:|BUILD"
wait $boot
xcrun simctl install "$id" build/Build/Products/Debug-iphonesimulator/Verge.app
bad=0
for page in home proxies profiles more $(grep -m1 'case connections, rules' Sources/App/MoreView.swift | sed 's/case//; s/,//g'); do
  case $page in home|proxies|profiles|more) open=(-tab $page);; *) open=(-tab more -page $page);; esac
  pid=$(xcrun simctl launch --terminate-running-process "$id" io.github.nan7li.verge "${open[@]}" -demo | awk '{print $2}')
  sleep 2.5
  if kill -0 "$pid" 2>/dev/null; then echo "$page opens"; else echo "error: $page closed the app"; bad=1; fi
done
exit $bad
