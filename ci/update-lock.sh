#!/usr/bin/env bash
set -euo pipefail

# Release builds need the formatter but not the language server.
project=$PWD
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
sed -e '/^  "ocaml-lsp-server" /d' -e '/^  "ocamlformat" /s/with-dev-setup & //' \
  midipatch.opam > "$tmp/midipatch.opam"
cd "$tmp"
opam lock --switch="$project" ./midipatch.opam
opam lint midipatch.opam.locked
for package in alcotest odoc ocsigen-i18n ocamlformat; do
  grep -Fq "\"$package\" {= " midipatch.opam.locked
done
{
  echo "# $(cd "$project" && shasum -a 256 midipatch.opam)"
  cat midipatch.opam.locked
} > release.locked
mv release.locked "$project/midipatch.opam.locked"
