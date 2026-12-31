#!/usr/bin/env bash
set -euo pipefail
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
cp -R dist ci/release.sh "$root/"
cd "$root"
git init -q
git -c user.name=CI -c user.email=ci@example.invalid commit --allow-empty -qm 'Offline rehearsal'
export GITHUB_REPOSITORY=local/rehearsal GITHUB_REF_NAME=v0.0.0 GITHUB_REF=refs/tags/v0.0.0
git tag "$GITHUB_REF_NAME"
GITHUB_SHA=$(git rev-parse HEAD)
export GITHUB_SHA

# Only this temporary repository is visible to the simulated release service.
gh() {
  case "$1 $2" in
    "api repos/local/rehearsal/commits/v0.0.0") git rev-parse 'v0.0.0^{commit}' ;;
    "release create")
      [[ "$*" == *" --verify-tag --draft --generate-notes "* ]] || return 1
      mkdir draft || return 1
      cp "${@:11}" draft/
      git log -1 --format=%s > notes
      if [[ ${fault:-} == empty_notes ]]; then : > notes; fi ;;
    "release view")
      jq -n --rawfile body notes '{isDraft:true, tagName:"v0.0.0", body:$body, assets:[1,2,3,4]}' ;;
    "release download")
      cp draft/* "${!#}/"
      if [[ ${fault:-} == replaced_archive ]]; then
        (
          cd "${!#}" || return 1
          printf 'changed' >> midipatch-docs.tar.gz
          shasum -a 256 ./midipatch-docs.tar.gz ./midipatch-macos-{arm64,x86_64}.tar.gz > SHA256SUMS
        )
      fi ;;
    *) return 1 ;;
  esac
}
export -f gh
reject() {
  if bash release.sh; then echo "Unexpected success: $1" >&2; exit 1; fi
  echo "Rejected $1"
}
GITHUB_SHA=invalid reject "wrong commit"
test ! -e draft
mv dist/SHA256SUMS saved
echo invalid > dist/SHA256SUMS
reject "bad checksums"
test ! -e draft
mv saved dist/SHA256SUMS
fault=empty_notes reject "empty notes"
test ! -s notes
mv draft empty-notes-draft
fault=replaced_archive reject "different download with valid checksums"
mv draft replaced-archive-draft
bash release.sh
reject "duplicate draft"
cmp draft/SHA256SUMS dist/SHA256SUMS
