#!/usr/bin/env bash
# Compiles PresenceLock directly with swiftc (zero third-party dependencies),
# assembles the .app bundle, and signs it with a stable local certificate if present.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT_DIR/build}"
APP_DIR="$OUT_DIR/PresenceLock.app"
BIN_PATH="$APP_DIR/Contents/MacOS/PresenceLock"
CERT_NAME="${CERT_NAME:-PresenceLock Local Signer}"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

mkdir -p "$APP_DIR/Contents/MacOS"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"

echo "Compiling PresenceLock..."
swiftc -O \
  -framework AppKit \
  -framework AVFoundation \
  -framework Combine \
  -framework CoreBluetooth \
  -framework CoreGraphics \
  -framework CoreLocation \
  -framework CoreMediaIO \
  -framework CoreWLAN \
  -framework IOKit \
  -framework SwiftUI \
  -framework Vision \
  "$ROOT_DIR"/Sources/PresenceLock/*.swift \
  -o "$BIN_PATH"

# Resolve signing identity: explicit CODESIGN_IDENTITY > local cert SHA-1 > ad-hoc (-)
SIGN_ID="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="$(security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null \
    | grep -F "\"$CERT_NAME\"" \
    | head -n 1 \
    | awk '{print $2}' || true)"
fi

if [ -n "$SIGN_ID" ]; then
  echo "Signing with stable local certificate ($SIGN_ID)..."
  codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"
else
  echo "Signing ad-hoc (-). Tip: run ./scripts/setup-signing-cert.sh so TCC permissions persist across rebuilds."
  codesign --force --deep --sign - "$APP_DIR"
fi

codesign --verify --verbose "$APP_DIR"
echo "Built: $APP_DIR"
