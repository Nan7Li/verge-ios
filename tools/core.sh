#!/bin/bash
# Builds the core: `core.sh ios` for the extension, `core.sh host` for the tests.
set -euo pipefail
version=v1.19.36
commit=d3dadabf36a8bc9b957f3b023e2b41d47cc17cd0
root=$(cd "$(dirname "$0")/.." && pwd)
src=$root/build/mihomo
if [ ! -d "$src" ]; then git clone -q --depth 1 -b $version https://github.com/MetaCubeX/mihomo "$src"; fi
[ "$(git -C "$src" rev-parse HEAD)" = $commit ] || { echo "Mihomo $version is not the expected commit"; exit 1; }
mkdir -p "$src/verge" "$root/build/core"
cp "$root/Tunnel/Go/main.go" "$src/verge/"
cd "$src"
tags=with_gvisor,with_low_memory,no_tailscale,no_zerotier,no_easytier,no_fake_tcp
flags=(-trimpath -tags "$tags" -ldflags "-s -w -X github.com/metacubex/mihomo/constant.Version=$version")
if [ "$1" = ios ]; then
  sdk=$(xcrun --sdk iphoneos --show-sdk-path)
  target="-isysroot $sdk -arch arm64 -miphoneos-version-min=17.0"
  GOOS=ios GOARCH=arm64 CGO_ENABLED=1 CC=$(xcrun --sdk iphoneos -f clang) CGO_CFLAGS="$target" CGO_LDFLAGS="$target" \
    go build "${flags[@]}" -buildmode=c-archive -o "$root/build/core/libverge.a" ./verge & build=$!
  # Country and site lists travel with the app, so the first start needs no download.
  for file in geoip.metadb geosite.dat; do
    curl -fsSL --retry 3 -o "$root/build/core/$file" "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/$file" &
  done
  wait $build; wait
  for file in geoip.metadb geosite.dat; do [ -s "$root/build/core/$file" ]; done
else
  go build "${flags[@]}" -o "$root/build/core/verge-core" ./verge & build=$!
  for file in geoip.metadb geosite.dat; do
    curl -fsSL --retry 3 -o "$root/build/core/$file" "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/$file" &
  done
  wait $build; wait
fi
ls -l "$root/build/core"
