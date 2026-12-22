#!/bin/bash
# Builds the signed .dmg of this version and adds it to the release GitHub made for its tag. Usage: attach-to-release.sh [--check]
# The Mac app is signed on the maintainer's Mac, with the same identity every time, so an update keeps the permissions
# people gave it; the key is never on GitHub. --check does everything but the upload.
set -euo pipefail
cd "$(dirname "$0")/.."
check=no; [ "${1:-}" != --check ] || check=yes
version="$(tr -d '[:space:]' < ../VERSION)" tag="v$version"
sign="${NOVRIN_SIGN:?Set NOVRIN_SIGN to the signing identity (security find-identity -p codesigning)}"
[ "$sign" != - ] || { echo "The release needs the real signing identity." >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "There are changes that are not committed." >&2; exit 1; }
if [ "$check" = no ]; then
  [ "$(git rev-parse HEAD)" = "$(git rev-parse "refs/tags/$tag^{commit}")" ] || { echo "HEAD is not $tag." >&2; exit 1; }
  gh release view "$tag" > /dev/null || { echo "GitHub has no release $tag yet." >&2; exit 1; }
fi
scripts/build-app.sh --dmg --sign "$sign"
dmg=".build/app/novrin-memory-guard-$version-universal.dmg"
signed="$(codesign -dvv ".build/app/Novrin Memory Guard.app" 2>&1)"
[[ "$signed" == *"Authority=Novrin Local Signing"* ]] || { echo "The app is not signed as Novrin Local Signing." >&2; exit 1; }
hdiutil verify -quiet "$dmg"
sum="$(shasum -a 256 "$dmg")"
echo "${sum%% *}  ${dmg##*/}"
[ "$check" = no ] || exit 0
gh release upload "$tag" "$dmg"
notes="$(gh release view "$tag" --json body --jq .body)"
gh release edit "$tag" --notes "$notes

Mac, SHA-256:

\`\`\`
${sum%% *}  ${dmg##*/}
\`\`\`" > /dev/null
echo "Added to $tag."
