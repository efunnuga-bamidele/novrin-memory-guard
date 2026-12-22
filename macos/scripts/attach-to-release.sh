#!/bin/bash
# Builds the signed .dmg of this version and adds it to the release GitHub made for its tag. Usage: attach-to-release.sh [--check]
# It builds a fresh copy of exactly what was published, never this folder. The app is signed on the maintainer's Mac, with
# the same identity every time, so an update keeps the permissions people gave it; the key is never on GitHub.
# --check does the same with the last local commit, and uploads nothing.
set -euo pipefail
cd "$(dirname "$0")/../.."
case "$#/${1:-}" in 0/) check=no ;; 1/--check) check=yes ;; *) echo "Usage: attach-to-release.sh [--check]" >&2; exit 2 ;; esac
version="$(tr -d '[:space:]' < VERSION)" tag="v$version" name="Novrin Memory Guard" file="novrin-memory-guard-$version-universal.dmg"
sign="${NOVRIN_SIGN:?Set NOVRIN_SIGN to the signing identity (security find-identity -p codesigning)}"
[ "$sign" != - ] || { echo "The release needs the real signing identity." >&2; exit 1; }

add_sum() {  # SHA-256: puts it into the release's notes, once
  local notes; notes="$(gh release view "$tag" --json body --jq .body)"
  [[ "$notes" != *"$1"* ]] || return 0
  gh release edit "$tag" --notes "$notes

Mac, SHA-256:

\`\`\`
$1  $file
\`\`\`" > /dev/null
}
from="$PWD" at="$(git rev-parse HEAD)"
if [ "$check" = no ]; then
  from="$(git remote get-url origin)"
  at="$(git ls-remote "$from" "refs/tags/$tag" "refs/tags/$tag^{}" | tail -n 1 | cut -f 1)"
  [ -n "$at" ] || { echo "GitHub has no tag $tag." >&2; exit 1; }
  there="$(gh release view "$tag" --json assets --jq ".assets[] | select(.name == \"$file\") | .digest")"
  if [ -n "$there" ]; then add_sum "${there#sha256:}"; echo "$file is in $tag already."; exit 0; fi
fi

work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT
git clone -q "$from" "$work/app"
git -C "$work/app" checkout -q --detach "$at"
[ "$(tr -d '[:space:]' < "$work/app/VERSION")" = "$version" ] || { echo "$tag holds another version than $version." >&2; exit 1; }
cd "$work/app/macos"
scripts/build-app.sh --dmg --sign "$sign"
signed="$(codesign -dvv ".build/app/$name.app" 2>&1)"
[[ "$signed" == *"Authority=Novrin Local Signing"* ]] || { echo "The app is not signed as Novrin Local Signing." >&2; exit 1; }
hdiutil verify -quiet ".build/app/$file"
sum="$(shasum -a 256 < ".build/app/$file")"; sum="${sum%% *}"
echo "$sum  $file ($at)"
[ "$check" = no ] || exit 0
gh release upload "$tag" ".build/app/$file" --repo "$from"
cd "$work/app"; add_sum "$sum"
echo "Added to $tag."
