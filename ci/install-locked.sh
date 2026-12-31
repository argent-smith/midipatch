#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
test -s midipatch.opam.locked
if [[ "$(head -1 midipatch.opam.locked)" != "# $(shasum -a 256 midipatch.opam)" ]]; then
  echo "Stale dependency lock. Run bash ci/update-lock.sh and review the diff." >&2
  exit 1
fi
opam install . --switch=. --locked --deps-only --with-test --with-doc -y
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
opam list --switch=. --installed --short --columns=package --color=never | sort > "$tmp/versions"
# The lock generator emits one exact constraint per dependency.
awk -F '"' '/^  "[^"]+" \{= "/ {print $2 "." $4}' midipatch.opam.locked | sort > "$tmp/expected"
test -s "$tmp/expected"
comm -23 "$tmp/expected" "$tmp/versions" > "$tmp/missing"
if [[ -s "$tmp/missing" ]]; then
  echo "Missing locked package versions:" >&2
  cat "$tmp/missing" >&2
  exit 1
fi
cat "$tmp/versions"
digest=$(shasum -a 256 "$tmp/versions" | cut -d ' ' -f1)
echo "versions=$digest" | tee -a "${GITHUB_OUTPUT:-/dev/null}"
