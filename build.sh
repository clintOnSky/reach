#!/bin/zsh
# Builds build/Reach.app and dist/Reach.dmg, then installs the app to /Applications.
#   ./build.sh                build, notarize and install (quits a running Reach)
#   ./build.sh --no-install   build only (what GitHub's release build does)
#   ./build.sh --no-notarize  skip Apple's check: quicker, for trying a change on this Mac only
set -euo pipefail
cd "$(dirname "$0")"
INSTALL=1 NOTARIZE=1
[[ -n "${CI:-}" ]] && INSTALL=0
for a in "$@"; do
  case "$a" in
    --no-install) INSTALL=0 ;;
    --no-notarize) NOTARIZE=0 ;;
    *) echo "Unknown option: $a" >&2; exit 1 ;;
  esac
done
NOTARY_PROFILE="${REACH_NOTARY_PROFILE:-reach-notary}" # saved once with: xcrun notarytool store-credentials reach-notary

VERSION="$(<VERSION)"
APP_ID="local.reach.companion" # changing it makes macOS forget Reach's permissions
echo "Building Reach $VERSION"

# Universal: Apple silicon and Intel Macs.
swift build -c release --arch arm64 --arch x86_64
APP=build/Reach.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/apple/Products/Release/Reach "$APP/Contents/MacOS/Reach"

# App icon, drawn by Icon/render-icon.swift; the phone app's icons are made from the same drawing.
[[ -f Icon/icon-1024.png ]] || swift Icon/render-icon.swift Icon/icon-1024.png 1024
for s in 512 192 180; do [[ -f web/icon-$s.png ]] || swift Icon/render-icon.swift web/icon-$s.png $s --flat; done
ICONSET=build/Reach.iconset
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size Icon/icon-1024.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Icon/icon-1024.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Reach.icns"

# The phone web app, served by Reach.
cp -R web "$APP/Contents/Resources/web"

# The Reach Microphone driver (the phone as the Mac's microphone), with its own version in Driver/VERSION:
# bump that when the driver changes, so Reach offers to update the installed copy. Reach copies it into
# /Library/Audio/Plug-Ins/HAL when the user clicks Install in its menu.
DRIVER="$APP/Contents/Library/Audio/ReachMicrophone.driver"
mkdir -p "$DRIVER/Contents/MacOS"
clang -bundle -arch arm64 -arch x86_64 -O2 -mmacosx-version-min=14.0 -framework CoreAudio -framework CoreFoundation \
  Driver/ReachMicrophone.c -o "$DRIVER/Contents/MacOS/ReachMicrophone"
sed "s/__VERSION__/$(<Driver/VERSION)/" Driver/Info.plist > "$DRIVER/Contents/Info.plist"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Reach</string>
  <key>CFBundleDisplayName</key><string>Reach</string>
  <key>CFBundleIdentifier</key><string>$APP_ID</string>
  <key>CFBundleExecutable</key><string>Reach</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>Reach</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>ReachSourceID</key><string>$(scripts/source-id.sh)</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>NSAudioCaptureUsageDescription</key><string>Keeps this Mac quiet while its sound plays on your phone. Nothing is recorded or saved.</string>
  <key>NSBonjourServices</key><array><string>_reach._tcp</string></array>
  <key>NSAppleEventsUsageDescription</key><string>Reach uses this to ask for your password when you install Reach Microphone.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Reach lets your phone on the same network see and control this Mac.</string>
</dict></plist>
PLIST

# Signing. macOS ties Screen Recording and Accessibility permission to the certificate, so every build must use
# the same one, or people have to allow Reach again after updating.
#  - Developer ID (the maintainer's Apple Developer certificate), when it's in the keychain: Apple then checks
#    ("notarizes") the installer, so Reach opens on any Mac without a warning.
#  - Otherwise "Reach Signing", a certificate made on the first build (20 years). Fine for your own Mac; other Macs
#    need "Open Anyway". Backed up in ~/Documents/Signing Certificates (password in Keychain Access under
#    "Reach Signing p12 password"). On GitHub it comes from the REACH_SIGNING_P12 (base64) and
#    REACH_SIGNING_PASSWORD secrets.
IDENTITY="Reach Signing"
DEV_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
[[ -n "$DEV_ID" && -z "${REACH_SIGNING_P12:-}" ]] && IDENTITY="$DEV_ID"
BACKUP_DIR="$HOME/Documents/Signing Certificates"
WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
if [[ -n "${REACH_SIGNING_P12:-}" ]]; then
  KEYCHAIN="$WORK/signing.keychain-db"
  KEYCHAIN_PW="$(openssl rand -hex 16)"
  security create-keychain -p "$KEYCHAIN_PW" "$KEYCHAIN"
  security set-keychain-settings -lut 3600 "$KEYCHAIN"
  security unlock-keychain -p "$KEYCHAIN_PW" "$KEYCHAIN"
  base64 --decode <<< "$REACH_SIGNING_P12" > "$WORK/signing.p12"
  security import "$WORK/signing.p12" -k "$KEYCHAIN" -P "${REACH_SIGNING_PASSWORD:-}" -T /usr/bin/codesign >/dev/null
  rm -f "$WORK/signing.p12"
  # Lets codesign use the key without a "codesign wants to use your keychain" prompt, which would hang on GitHub.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PW" "$KEYCHAIN" >/dev/null
  OLD_KEYCHAINS=()
  while IFS= read -r k; do OLD_KEYCHAINS+=("$(xargs <<< "$k")"); done < <(security list-keychains -d user)
  security list-keychains -d user -s "$KEYCHAIN" "${OLD_KEYCHAINS[@]}"
  restore_keychains() { security list-keychains -d user -s "${OLD_KEYCHAINS[@]}"; security delete-keychain "$KEYCHAIN" 2>/dev/null || true; }
  trap 'restore_keychains; cleanup' EXIT
  SIGN_ARGS=(--sign "$IDENTITY" --keychain "$KEYCHAIN")
elif [[ -n "${CI:-}" ]]; then
  echo "The REACH_SIGNING_P12 secret is missing. Without it, everyone who updates would have to allow Reach again." >&2
  exit 1
elif [[ "$IDENTITY" == "Developer ID"* ]]; then
  SIGN_ARGS=(--sign "$IDENTITY")
else
  if ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    echo "Making the '$IDENTITY' certificate (once)"
    P12_PW="$(/usr/bin/openssl rand -hex 16)"
    cat > "$WORK/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$WORK/cert.cnf" \
      -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
    /usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$IDENTITY" \
      -out "$WORK/signing.p12" -passout "pass:$P12_PW"
    security import "$WORK/signing.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$P12_PW" -T /usr/bin/codesign >/dev/null
    mkdir -p "$BACKUP_DIR"
    install -m 600 "$WORK/signing.p12" "$BACKUP_DIR/$IDENTITY.p12"
    security add-generic-password -U -a "$USER" -s "$IDENTITY p12 password" -w "$P12_PW"
    echo "Backed up to $BACKUP_DIR/$IDENTITY.p12"
  fi
  SIGN_ARGS=(--sign "$IDENTITY")
fi
if [[ "$IDENTITY" == "Developer ID"* ]]; then
  # Notarizing needs the hardened runtime and a secure timestamp.
  SIGN_ARGS+=(--options runtime --timestamp)
else
  NOTARIZE=0
fi
codesign --force "${SIGN_ARGS[@]}" --identifier local.reach.microphone "$DRIVER"
codesign --force "${SIGN_ARGS[@]}" --entitlements Reach.entitlements --identifier "$APP_ID" "$APP"
codesign --verify --strict "$APP"

# Apple's check. It takes a few minutes (much longer the first time); the "ticket" it gives is stapled to the
# app and the installer, so macOS can open them even offline. Apple's servers sometimes answer with an error
# page when busy, so sending is tried 3 times and waiting keeps asking, for up to 6 hours.
json() { /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null; }
notarize() {
  echo "Sending $(basename "$1") to Apple to be notarized…"
  local out id="" verdict="" n
  for n in 1 2 3; do
    out="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --output-format json 2>"$WORK/notary.err")" &&
      id="$(json id <<< "$out")" && [[ -n "$id" ]] && break
    id=""; echo "Couldn't send it (try $n of 3): $(tail -1 "$WORK/notary.err")" >&2; sleep 30
  done
  [[ -n "$id" ]] || { echo "Notarizing failed: Apple's server didn't take it. Try again later." >&2; exit 1; }
  echo "  id: $id"
  for n in $(seq 1 720); do
    verdict="$(xcrun notarytool info "$id" --keychain-profile "$NOTARY_PROFILE" --output-format json 2>/dev/null | json status)" || verdict=""
    case "$verdict" in
      Accepted) echo "  status: Accepted"; return 0 ;;
      Invalid|Rejected)
        echo "  status: $verdict" >&2
        xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
        echo "Apple didn't accept it (details above)." >&2; exit 1 ;;
    esac
    (( n % 10 == 0 )) && echo "  still waiting for Apple (${verdict:-no answer}), $((n / 2)) min"
    sleep 30
  done
  echo "Apple hadn't answered after 6 hours. Check later with: xcrun notarytool info $id --keychain-profile $NOTARY_PROFILE" >&2
  exit 1
}
if (( NOTARIZE )); then
  if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "Can't notarize: no '$NOTARY_PROFILE' login saved. Run once:" >&2
    echo "  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <your Apple ID> --team-id <your Team ID>" >&2
    echo "or build with --no-notarize to skip it." >&2
    exit 1
  fi
  ditto -c -k --keepParent "$APP" "$WORK/Reach.zip"
  notarize "$WORK/Reach.zip"
  xcrun stapler staple -q "$APP"
fi

# Installer: the app and a link to Applications.
mkdir -p "$WORK/dmg" dist
cp -R "$APP" "$WORK/dmg/"
ln -s /Applications "$WORK/dmg/Applications"
rm -f dist/Reach.dmg
hdiutil create -quiet -volname Reach -srcfolder "$WORK/dmg" -fs APFS -format UDZO dist/Reach.dmg
if [[ "$IDENTITY" == "Developer ID"* ]]; then
  codesign --force --sign "$IDENTITY" --timestamp dist/Reach.dmg
fi
if (( NOTARIZE )); then
  notarize dist/Reach.dmg
  xcrun stapler staple -q dist/Reach.dmg
  spctl -a -t open --context context:primary-signature dist/Reach.dmg 2>/dev/null && echo "Gatekeeper accepts dist/Reach.dmg"
fi
echo "Built dist/Reach.dmg ($(du -h dist/Reach.dmg | cut -f1 | xargs)), signed with: $IDENTITY$( (( NOTARIZE )) && echo ', notarized')"

if (( INSTALL )); then
  pkill -x Reach 2>/dev/null && sleep 1 || true
  rm -rf /Applications/Reach.app
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Reach.app"
fi
