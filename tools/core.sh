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
cp "$root"/Tunnel/Go/*.go "$src/verge/"
# The capture engine, with buffers that fit into the extension's memory.
tap=$root/build/tap
tapcommit=2550802462c3e3ac5e94832bff3233a96b0fb4fb
if [ ! -d "$tap" ]; then
  git init -q "$tap"
  git -C "$tap" fetch -q --depth 1 https://github.com/zzzgydi/verge-tap $tapcommit
  git -C "$tap" checkout -q FETCH_HEAD
fi
[ "$(git -C "$tap" rev-parse HEAD)" = $tapcommit ] || { echo "verge-tap is not the expected commit"; exit 1; }
rm -rf "$src/verge/tap"; mkdir "$src/verge/tap"
cp "$tap"/core/internal/tap/*.go "$src/verge/tap/"; rm "$src"/verge/tap/*_test.go
cp "$root"/Tunnel/Go/tap/*.go "$src/verge/tap/"
cp "$root"/Tunnel/Go/outbound/*.go "$src/adapter/outbound/"
cp "$root"/Tunnel/Go/geodata/*.go "$src/component/geodata/"
cp "$root"/Tunnel/Go/router/*.go "$src/component/geodata/router/"
edit() { # file, old, new: fails when the line is not there any more
  grep -qF -- "$2" "$src/$1" || { echo "$1 has no '$2'"; exit 1; }
  perl -pi -e 'BEGIN{$a=shift;$b=shift} s/\Q$a\E/$b/' -- "$2" "$3" "$src/$1"
}
change() { edit "verge/tap/$1" "$2" "$3"; }
change store.go 'chunkSlots = 128' 'chunkSlots = 32'
change proxy.go 'tlsConn := tls.Server(client,' 'if client.plain() { p.servePlain(r, client, target); return }; tlsConn := tls.Server(client,'
change live.go 'streamChunkSlots    = 128' 'streamChunkSlots    = 32'
change proxy.go 'MaxIdleConns: 128, MaxIdleConnsPerHost: 16' 'HTTP2: &http.HTTP2Config{MaxReceiveBufferPerStream: 256 << 10, MaxReceiveBufferPerConnection: 1 << 20}, MaxIdleConns: 16, MaxIdleConnsPerHost: 4'
cd "$src"
git checkout -q go.mod go.sum component/geodata/utils.go
# The original keeps every list a second time, as it was read.
edit component/geodata/utils.go 'singleflight.Group[[]*router.Domain]{StoreResult: true}' 'singleflight.Group[[]*router.Domain]{}'
edit component/geodata/utils.go 'log.Infoln("Load GeoSite rule: %s", matcherName)' 'log.Infoln("Load GeoSite rule: %s", matcherName); if VergeSite != nil && attrs.IsEmpty() && geoSiteMatcher != "mph" { if data, err := VergeSite(listName); err == nil { return router.NewVergeMatcher(data) } }'
go get modernc.org/sqlite@v1.50.0 golang.org/x/net@v0.56.0 golang.org/x/sync@v0.21.0 golang.org/x/sys@v0.46.0 github.com/andybalholm/brotli@v1.1.1 github.com/klauspost/compress@v1.18.0 2>/dev/null
# The database of the capture engine brings a list of all Internet services, which it reads at every start and never asks for.
libc=$(go list -m -f '{{.Dir}}' modernc.org/libc)
rm -rf "$root/build/libc"; cp -R "$libc" "$root/build/libc"; chmod -R u+w "$root/build/libc"
perl -0pi -e 's/\nfunc init\(\) \{/\nfunc unused() {/ or die "netdb loads its lists another way"' "$root/build/libc/honnef.co/go/netdb/netdb.go"
go mod edit -replace "modernc.org/libc=$root/build/libc"
tags=with_gvisor,with_low_memory,no_zerotier,no_easytier,no_fake_tcp${VERGE_TAGS:+,$VERGE_TAGS}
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
