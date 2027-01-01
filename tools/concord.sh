#!/bin/bash
# Builds Concord's library: `concord.sh ios` for the phone, `concord.sh host` for tests on this Mac. Meant for CI.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
commit=c6d556a108df6e2127832515b945c9c2cc086fa1 # the one in FlClash v0.9.8-pre.1
mkdir -p "$root/build/core"; cd "$root/build"
for f in geoip.metadb geosite.dat; do
  [ -s core/$f ] || curl -fsSL --retry 3 -o core/$f "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/$f"
done
target=aarch64-apple-ios; [ "$1" = ios ] || target=aarch64-apple-darwin
out=core/libconcord-$1.a
[ ! -f "$out" ] || exit 0
if [ ! -d concord ]; then git init -q concord; git -C concord fetch -q --depth 1 https://github.com/concord-net/concord $commit; git -C concord checkout -q FETCH_HEAD; fi
cd concord
# The tests run with the phone's allocator too.
perl -pi -e 's/all\(target_os = "ios", not\(target_abi = "sim"\)\)/all(target_vendor = "apple", not(target_abi = "sim"))/g' bins/ios/Cargo.toml bins/ios/src/lib.rs
rustup target add $target > /dev/null 2>&1 || true
export IPHONEOS_DEPLOYMENT_TARGET=17.0 MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --release --target $target -p concord-ios
cp target/$target/release/libconcord_ios.a "../$out"
