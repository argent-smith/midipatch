#!/usr/bin/env bash
set -euo pipefail
mkdir -p dist
for arch in arm64 x86_64; do
  dir=parts/midipatch-$arch
  archive=midipatch-macos-$arch.tar.gz
  (cd "$dir" && shasum -a 256 "./$archive" ./midipatch-docs.tar.gz | cmp - SHA256SUMS)
  cp "$dir/$archive" dist/
done
cp parts/midipatch-arm64/midipatch-docs.tar.gz dist/
cd dist
shasum -a 256 ./midipatch-docs.tar.gz ./midipatch-macos-{arm64,x86_64}.tar.gz > SHA256SUMS
shasum -a 256 -c SHA256SUMS
