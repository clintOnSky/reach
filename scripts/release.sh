#!/bin/bash
# Publishes the version in VERSION to GitHub Releases.
#   scripts/release.sh local    uploads dist/Reach.dmg, built on this Mac with ./build.sh (no GitHub build time)
#   scripts/release.sh github   has GitHub build the installer and publish it (off for now: GitHub can't notarize yet)
set -euo pipefail
cd "$(dirname "$0")/.."
stop() { echo "Not released: $*" >&2; exit 1; }

MODE="${1:-}"
[[ "$MODE" == local || "$MODE" == github ]] || stop "use 'scripts/release.sh local' or 'scripts/release.sh github'."
VERSION="$(<VERSION)"
TAG="v$VERSION"

# The release must match the code on GitHub.
[ "$(git branch --show-current)" = main ] || stop "switch to main first."
[ -z "$(git status --porcelain)" ] || stop "commit your changes first."
git fetch -q origin main
COMMIT="$(git rev-parse HEAD)"
[ "$COMMIT" = "$(git rev-parse origin/main)" ] || stop "main doesn't match GitHub. Pull or push first."
FOUND="$(git ls-remote origin "refs/tags/$TAG")"
[ -z "$FOUND" ] || stop "$TAG already exists. Raise the version in VERSION, then commit and push it."
scripts/release-notes.sh "$VERSION" >/dev/null || stop "add a '## $VERSION' section to CHANGELOG.md, then commit and push it."

if [ "$MODE" = github ]; then
  stop "GitHub's build isn't notarized by Apple yet, so other Macs would block it. Use 'scripts/release.sh local'."
  gh workflow run release.yml --ref main
  echo "GitHub is building $TAG. Check it with 'gh run list --workflow release.yml'."
  exit 0
fi

[ -f dist/Reach.dmg ] || stop "there is no dist/Reach.dmg. Run ./build.sh first."
WORK="$(mktemp -d)"
MOUNT="$WORK/mount"
cleanup() { hdiutil detach "$MOUNT" -quiet 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT
# Check and upload the same copy, so neither a new build nor an open Reach disk can get in the way.
cp dist/Reach.dmg "$WORK/Reach.dmg"
mkdir "$MOUNT"
hdiutil attach "$WORK/Reach.dmg" -quiet -nobrowse -readonly -mountpoint "$MOUNT" || stop "dist/Reach.dmg won't open. Run ./build.sh."
codesign --verify --strict "$MOUNT/Reach.app" || stop "the app's signature is broken. Run ./build.sh."
# Signed with anything else, everyone who updates would have to allow Reach again; not notarized, other Macs block it.
[[ "$(codesign -dvv "$MOUNT/Reach.app" 2>&1)" == *"Authority=Developer ID Application: "* ]] ||
  stop "dist/Reach.dmg isn't signed with the Developer ID certificate. Run ./build.sh on the Mac that has it."
xcrun stapler validate -q "$MOUNT/Reach.app" && xcrun stapler validate -q "$WORK/Reach.dmg" ||
  stop "dist/Reach.dmg isn't notarized. Run ./build.sh without --no-notarize."
info() { plutil -extract "$1" raw -o - "$MOUNT/Reach.app/Contents/Info.plist" 2>/dev/null || true; }
BUILT="$(info CFBundleShortVersionString)"
[ "$BUILT" = "$VERSION" ] || stop "dist/Reach.dmg is version ${BUILT:-unknown}, not $VERSION. Run ./build.sh."
[ "$(info ReachSourceID)" = "$(scripts/source-id.sh)" ] || stop "dist/Reach.dmg wasn't built from this code. Run ./build.sh."
hdiutil detach "$MOUNT" -quiet

scripts/release-notes.sh "$VERSION" > "$WORK/notes.md"
gh release create "$TAG" "$WORK/Reach.dmg" --target "$COMMIT" --title "Reach $VERSION" --notes-file "$WORK/notes.md"
echo "Released $TAG."
