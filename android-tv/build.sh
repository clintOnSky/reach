#!/bin/zsh
# Builds the Reach TV app (dist/ReachTV.apk) with the Android SDK's own tools: no Gradle, no Android Studio.
# Needs the Android SDK (build-tools 35, platform android-35) and a JDK 17.
#
# The app is signed with a key kept outside the repo. Android only installs an update over an app signed with
# the same key, so keep that file backed up. The first build makes the key if there isn't one yet:
#   ~/Documents/Signing Certificates/Reach TV.keystore, its password in the login keychain ("Reach TV keystore").
# Set REACH_TV_KEYSTORE and REACH_TV_KS_PASS to use another.
set -euo pipefail
cd "$(dirname "$0")"

SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
BT="$SDK/build-tools/35.0.0"
JAR="$SDK/platforms/android-35/android.jar"
[[ -x "$BT/aapt2" && -f "$JAR" ]] || { echo "Needs the Android SDK with build-tools 35.0.0 and platform android-35 (set ANDROID_HOME)." >&2; exit 1; }
if [[ -z "${JAVA_HOME:-}" ]]; then JAVA_HOME="$(/usr/libexec/java_home -v 17 2>/dev/null || true)"; fi
[[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/javac" ]] || { echo "Needs a JDK 17 (set JAVA_HOME)." >&2; exit 1; }
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"

VERSION="$(tr -d '[:space:]' < VERSION)"
parts=("${(@s/./)VERSION}")
CODE=$(( parts[1] * 10000 + parts[2] * 100 + parts[3] ))

# ---- The signing key ----
KS="${REACH_TV_KEYSTORE:-$HOME/Documents/Signing Certificates/Reach TV.keystore}"
PASS="${REACH_TV_KS_PASS:-$(security find-generic-password -s "Reach TV keystore" -w 2>/dev/null || true)}"
if [[ ! -f "$KS" ]]; then
  [[ -z "$PASS" ]] || { echo "The keychain has a Reach TV keystore password but $KS is missing. Restore it from your backup." >&2; exit 1; }
  echo "Making the Reach TV signing key: $KS"
  mkdir -p "$(dirname "$KS")"
  PASS="$(openssl rand -base64 30 | tr -d '/+=\n')"
  security add-generic-password -s "Reach TV keystore" -a "$USER" -w "$PASS" -U
  REACH_TV_KS_PASS="$PASS" keytool -genkeypair -keystore "$KS" -storetype PKCS12 -alias reach-tv -keyalg RSA -keysize 4096 \
    -validity 36500 -dname "CN=Reach TV" -storepass:env REACH_TV_KS_PASS -keypass:env REACH_TV_KS_PASS >/dev/null
  echo "Back up that file. Updates to the app can only be signed with it."
fi
[[ -n "$PASS" ]] || { echo "No password for $KS. Set REACH_TV_KS_PASS." >&2; exit 1; }

# ---- Build ----
OUT=build
rm -rf "$OUT"; mkdir -p "$OUT/classes" "$OUT/gen" ../dist
"$BT/aapt2" compile --dir res -o "$OUT/res.zip"
"$BT/aapt2" link -I "$JAR" --manifest AndroidManifest.xml -R "$OUT/res.zip" --java "$OUT/gen" -o "$OUT/base.apk" \
  --min-sdk-version 24 --target-sdk-version 35 --version-code "$CODE" --version-name "$VERSION"
javac -nowarn -Xlint:-options --release 11 -classpath "$JAR" -encoding UTF-8 -d "$OUT/classes" \
  $(find src "$OUT/gen" -name '*.java')
"$BT/d8" --release --min-api 24 --lib "$JAR" --output "$OUT" $(find "$OUT/classes" -name '*.class')
cp "$OUT/base.apk" "$OUT/unsigned.apk"
(cd "$OUT" && zip -q unsigned.apk classes.dex)
"$BT/zipalign" -p -f 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"
REACH_TV_KS_PASS="$PASS" "$BT/apksigner" sign --ks "$KS" --ks-key-alias reach-tv --ks-pass env:REACH_TV_KS_PASS \
  --out ../dist/ReachTV.apk "$OUT/aligned.apk"
"$BT/apksigner" verify ../dist/ReachTV.apk
rm -f ../dist/ReachTV.apk.idsig
echo "Built dist/ReachTV.apk (Reach TV $VERSION, $(du -h ../dist/ReachTV.apk | cut -f1 | tr -d ' '))"
