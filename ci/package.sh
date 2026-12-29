#!/usr/bin/env bash
set -euo pipefail
test "$(uname -m)" = arm64
bin=_build/default/bin/main.exe
lipo -verify_arch arm64 "$bin"
otool -L "$bin"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pkg=midipatch-macos-arm64
mkdir -p "$tmp/$pkg"/{config,docs} "$tmp/home" dist
cp "$bin" "$tmp/$pkg/midipatch"
cp ci/README.md "$tmp/$pkg/README.md"
cp LICENSE config/routes.example.json "$tmp/$pkg/"
cp config/routes.example.json "$tmp/$pkg/config/"
cp docs/quick-start.md docs/routing.md "$tmp/$pkg/docs/"
tar -czf "dist/$pkg.tar.gz" -C "$tmp" "$pkg"
tar -czf dist/midipatch-docs.tar.gz -C _build midipatch.html reference
(cd dist && shasum -a 256 ./midipatch-docs.tar.gz ./midipatch-macos-arm64.tar.gz > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
mkdir "$tmp/unpacked"
for archive in dist/*.tar.gz; do
  tar -xzf "$archive" -C "$tmp/unpacked"
done
env -i HOME="$tmp/home" PATH=/usr/bin:/bin /bin/bash ci/smoke.sh "$tmp/unpacked"
