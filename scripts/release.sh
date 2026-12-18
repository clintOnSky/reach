#!/bin/bash
# Publishes the version in VERSION to GitHub Releases.
#   scripts/release.sh local    uploads dist/Reach.dmg, built on this Mac with ./build.sh (no GitHub build time),
#                               and dist/ReachTV.apk, built with android-tv/build.sh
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

# The Reach TV app goes in every release, so its download link (releases/latest/download/ReachTV.apk) always works.
[ -f dist/ReachTV.apk ] || stop "there is no dist/ReachTV.apk. Run android-tv/build.sh first."
cp dist/ReachTV.apk "$WORK/ReachTV.apk"
SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
APKSIGNER="$(ls -d "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)"
[ -n "$APKSIGNER" ] || stop "can't check dist/ReachTV.apk: no Android SDK build-tools (set ANDROID_HOME)."
SIGNER="$("$APKSIGNER" verify --print-certs "$WORK/ReachTV.apk" 2>/dev/null | sed -n 's/.*SHA-256 digest: //p' | head -1)" ||
  stop "dist/ReachTV.apk's signature is broken. Run android-tv/build.sh."
# Signed with any other key, TVs that have Reach TV couldn't update it.
[ "$SIGNER" = "$(<android-tv/signing-cert.sha256)" ] || stop "dist/ReachTV.apk isn't signed with the Reach TV key. Run android-tv/build.sh on the Mac that has it."
TV_VERSION="$(tr -d '[:space:]' < android-tv/VERSION)"
AAPT2="$(dirname "$APKSIGNER")/aapt2"
[ "$("$AAPT2" dump badging "$WORK/ReachTV.apk" | sed -n "s/.*versionName='\([^']*\)'.*/\1/p" | head -1)" = "$TV_VERSION" ] ||
  stop "dist/ReachTV.apk isn't version $TV_VERSION. Run android-tv/build.sh."
[ -z "$(find android-tv/src android-tv/res android-tv/AndroidManifest.xml android-tv/VERSION -newer dist/ReachTV.apk -type f)" ] ||
  stop "android-tv changed after dist/ReachTV.apk was built. Run android-tv/build.sh."

scripts/release-notes.sh "$VERSION" > "$WORK/notes.md"
gh release create "$TAG" "$WORK/Reach.dmg" "$WORK/ReachTV.apk#Reach TV $TV_VERSION (Android TV app)" \
  --target "$COMMIT" --title "Reach $VERSION" --notes-file "$WORK/notes.md"
echo "Released $TAG."
