#!/usr/bin/env bash
set -euo pipefail
arch=${TARGET_ARCH:-$(uname -m)}
case "$arch" in arm64|x86_64) ;; *) exit 1 ;; esac
test "$(uname -m)" = "$arch"
bin=_build/default/bin/main.exe
test "$(lipo "$bin" -archs)" = "$arch"
otool -L "$bin"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pkg=midipatch-macos-$arch
out=parts/midipatch-$arch
mkdir -p "$tmp/$pkg"/{config,docs} "$tmp/home" "$out"
cp "$bin" "$tmp/$pkg/midipatch"
cp ci/README.md "$tmp/$pkg/README.md"
cp LICENSE config/routes.example.json "$tmp/$pkg/"
cp config/routes.example.json "$tmp/$pkg/config/"
cp docs/quick-start.md docs/routing.md "$tmp/$pkg/docs/"
tar -czf "$out/$pkg.tar.gz" -C "$tmp" "$pkg"
tar -czf "$out/midipatch-docs.tar.gz" -C _build midipatch.html reference
(cd "$out" && shasum -a 256 "./$pkg.tar.gz" ./midipatch-docs.tar.gz > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
mkdir "$tmp/unpacked"
for archive in "$out/$pkg.tar.gz" "$out/midipatch-docs.tar.gz"; do
  tar -xzf "$archive" -C "$tmp/unpacked"
done
env -i HOME="$tmp/home" PATH=/usr/bin:/bin /bin/bash ci/smoke.sh "$tmp/unpacked" "$pkg"
