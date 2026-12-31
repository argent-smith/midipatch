#!/usr/bin/env bash
set -euo pipefail
tag=$GITHUB_REF_NAME
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
test "$GITHUB_REF" = "refs/tags/$tag"
test "$(gh api "repos/$GITHUB_REPOSITORY/commits/$tag" --jq .sha)" = "$GITHUB_SHA"

assets=(midipatch-docs.tar.gz midipatch-macos-arm64.tar.gz midipatch-macos-x86_64.tar.gz SHA256SUMS)
verify() (
  cd "$1"
  shasum -a 256 ./"${assets[0]}" ./"${assets[1]}" ./"${assets[2]}" > "$tmp/expected"
  cmp "$tmp/expected" SHA256SUMS
)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
verify dist
gh release create "$tag" --repo "$GITHUB_REPOSITORY" --verify-tag --draft \
  --generate-notes --title "midipatch $tag" "${assets[@]/#/dist/}"
info=$(gh release view "$tag" --repo "$GITHUB_REPOSITORY" --json isDraft,body,tagName,assets)
jq -e --arg tag "$tag" '.isDraft and .tagName == $tag and (.body | length > 0) and (.assets | length == 4)' <<< "$info"
mkdir "$tmp/download"
gh release download "$tag" --repo "$GITHUB_REPOSITORY" --dir "$tmp/download"
verify "$tmp/download"
for file in "${assets[@]}"; do cmp "dist/$file" "$tmp/download/$file"; done
