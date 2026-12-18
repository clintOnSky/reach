#!/bin/zsh
# Builds build/Reach.app and installs it to /Applications.
#   ./build.sh               build and install (quits a running Reach)
#   ./build.sh --no-install  build only
set -euo pipefail
cd "$(dirname "$0")"
INSTALL=1
[[ "${1:-}" == --no-install ]] && INSTALL=0

VERSION="$(<VERSION)"
APP_ID="local.reach.companion" # changing it makes macOS forget Reach's permissions
echo "Building Reach $VERSION"

swift build -c release --arch arm64
APP=build/Reach.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/arm64-apple-macosx/release/Reach "$APP/Contents/MacOS/Reach"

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
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>NSAudioCaptureUsageDescription</key><string>Keeps this Mac quiet while its sound plays on your phone. Nothing is recorded or saved.</string>
  <key>NSBonjourServices</key><array><string>_reach._tcp</string></array>
  <key>NSLocalNetworkUsageDescription</key><string>Reach lets your phone on the same network see and control this Mac.</string>
</dict></plist>
PLIST

# Sign with the permanent "Reach Signing" certificate. macOS ties Screen Recording and Accessibility permission
# to it, so rebuilding keeps them. An ad-hoc signature is new on every build and makes macOS forget them.
# First build: the certificate is made here, added to the login keychain, and backed up (with its password in
# Keychain Access under "Reach Signing p12 password").
IDENTITY="Reach Signing"
BACKUP_DIR="$HOME/Documents/Signing Certificates"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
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
  cp "$WORK/signing.p12" "$BACKUP_DIR/$IDENTITY.p12"
  security add-generic-password -U -a "$USER" -s "$IDENTITY p12 password" -w "$P12_PW"
  echo "Backed up to $BACKUP_DIR/$IDENTITY.p12"
fi
codesign --force --sign "$IDENTITY" --identifier "$APP_ID" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP, signed with: $IDENTITY"

if (( INSTALL )); then
  pkill -x Reach 2>/dev/null && sleep 1 || true
  rm -rf /Applications/Reach.app
  cp -R "$APP" /Applications/
  echo "Installed /Applications/Reach.app"
fi
