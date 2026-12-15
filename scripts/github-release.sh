#!/bin/bash
# Adds dist/release/ (from scripts/release.sh) to this repository's GitHub Releases: the signed,
# notarized app, the code it was built from, and what changed since the last one.
# Needs the GitHub command line tool, signed in (gh auth login). Safe to run twice.
#   DRY_RUN=1 scripts/github-release.sh   shows what it would do
set -euo pipefail
cd "$(dirname "$0")/.."

SRC=dist/release
[ -f "$SRC/version.json" ] && [ -f "$SRC/Spotter.zip" ] \
  || { echo "No release in $SRC; run scripts/release.sh first."; exit 1; }
field() { sed -n "s/.*\"$1\": \"\{0,1\}\([^\",}]*\).*/\1/p" "$SRC/version.json"; }
VERSION=$(field version); BUILD=$(field build); COMMIT=$(field commit)
[ -n "$VERSION" ] && [ -n "$BUILD" ] && [ -n "$COMMIT" ] || { echo "Can't read $SRC/version.json"; exit 1; }
REPO="${SPOTTER_GITHUB_REPO:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}"

# v1.2.3, or v1.2.3-<build> when that version already went out from different code.
released_from() { gh api "repos/$REPO/commits/$1" --jq .sha 2>/dev/null || true; }
TAG=""
for t in "v$VERSION" "v$VERSION-$BUILD"; do
  if ! gh release view "$t" -R "$REPO" >/dev/null 2>&1; then TAG=$t; break; fi
  if [ "$(released_from "$t")" = "$COMMIT" ]; then echo "$t is already on GitHub."; exit 0; fi
done
[ -n "$TAG" ] || { echo "v$VERSION-$BUILD is already on GitHub, from different code."; exit 1; }

NOTES="Download **Spotter.zip**, open it, and drag Spotter into Applications. Needs a Mac with Apple silicon and macOS 14 or newer. Already have Spotter? It updates itself.

More about Spotter: https://surface-collective.co/spotter"
if [ -n "${DRY_RUN:-}" ]; then
  echo "Would publish $TAG (build $BUILD, code ${COMMIT:0:7}) with $SRC/Spotter.zip to $REPO"
  exit 0
fi
gh release create "$TAG" "$SRC/Spotter.zip" -R "$REPO" --target "$COMMIT" \
  --title "Spotter ${TAG#v}" --notes "$NOTES" --generate-notes --latest
