#!/usr/bin/env bash
# Builds ShadowStudio.app: compiles with SwiftPM, wraps the binary in a bundle
# with Info.plist, and signs it (ad-hoc by default) with the Hardened Runtime
# and the audio-input entitlement so the microphone works.
#
# Signing: uses the "Shadow Studio Local Signing" certificate from the login
# keychain when it's there (a stable signature, so macOS remembers the
# microphone permission across rebuilds); otherwise ad-hoc, which makes macOS
# ask for the microphone again after every build.
#
#   scripts/build-app.sh            # release build → build/ShadowStudio.app
#   CONFIG=debug scripts/build-app.sh
#   SIGN_ID="Developer ID Application: …" scripts/build-app.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
LOCAL_ID="Shadow Studio Local Signing"
if [[ -z "${SIGN_ID:-}" ]]; then
  if security find-certificate -c "$LOCAL_ID" >/dev/null 2>&1; then
    SIGN_ID="$LOCAL_ID"
  else
    SIGN_ID="-"
  fi
fi
APP="$ROOT/build/ShadowStudio.app"

cd "$ROOT"
swift build -c "$CONFIG" --product ShadowStudio
BIN="$(swift build -c "$CONFIG" --show-bin-path)/ShadowStudio"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ShadowStudio"
cp "$ROOT/Support/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Support/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Resources/myvoice"
cp "$ROOT/scripts/myvoice/setup.sh" "$ROOT/scripts/myvoice/server.py" "$APP/Contents/Resources/myvoice/"
mkdir -p "$APP/Contents/Resources/stems"
cp "$ROOT/scripts/stems/setup.sh" "$ROOT/scripts/stems/separate.py" "$APP/Contents/Resources/stems/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --sign "$SIGN_ID" --options runtime \
  --entitlements "$ROOT/Support/ShadowStudio.entitlements" \
  "$APP"
codesign --verify --strict "$APP"
echo "Signed with: $SIGN_ID"

echo "Built $APP"
echo "Run:  open \"$APP\""
