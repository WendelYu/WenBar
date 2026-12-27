#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-Debug}"
DERIVED_DATA="$ROOT_DIR/build/DerivedData"
APP_OUT_DIR="$ROOT_DIR/build/$CONFIG"

bash "$ROOT_DIR/scripts/setup-deps.sh"

cd "$ROOT_DIR"
xcodegen generate

# Prefer a persistent local Code Signing certificate ("WenBar Code Signing") so macOS TCC
# permissions (Screen Recording, Calendar, Reminders) persist across rebuilds instead of breaking on every ad-hoc hash change.
SIGN_IDENTITY="${SIGNING_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q '"WenBar Code Signing"'; then
    SIGN_IDENTITY="WenBar Code Signing"
  else
    SIGN_IDENTITY="-"
  fi
fi

SIGN_EXTRA=()
if [ "$SIGN_IDENTITY" = "-" ]; then
  echo "Signing with ad-hoc identity (-). Tip: run 'bash scripts/setup-cloud-signing.sh --local' once for persistent TCC permissions."
  SIGN_EXTRA+=(AD_HOC_CODE_SIGNING_ALLOWED=YES ENABLE_HARDENED_RUNTIME=NO)
else
  echo "Signing with persistent certificate: $SIGN_IDENTITY"
  if [[ "$SIGN_IDENTITY" == Developer\ ID\ Application:* ]]; then
    SIGN_EXTRA+=(ENABLE_HARDENED_RUNTIME=YES)
  else
    SIGN_EXTRA+=(ENABLE_HARDENED_RUNTIME=NO)
  fi
fi

xcodebuild \
  -project "$ROOT_DIR/WenBar.xcodeproj" \
  -scheme WenBar \
  -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
  DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}" \
  "${SIGN_EXTRA[@]}" \
  build

BUILT_APP="$DERIVED_DATA/Build/Products/$CONFIG/WenBar.app"
mkdir -p "$APP_OUT_DIR"
rm -rf "$APP_OUT_DIR/WenBar.app"
ditto "$BUILT_APP" "$APP_OUT_DIR/WenBar.app"

if [ "$SIGN_IDENTITY" != "-" ]; then
  CODESIGN_FLAGS=(--force --sign "$SIGN_IDENTITY")
  if [[ "$SIGN_IDENTITY" == Developer\ ID\ Application:* ]]; then
    CODESIGN_FLAGS+=(--options runtime --timestamp)
  else
    CODESIGN_FLAGS+=(--timestamp=none)
  fi
  if [ -f "$APP_OUT_DIR/WenBar.app/Contents/Resources/bin/7zz" ]; then
    codesign "${CODESIGN_FLAGS[@]}" "$APP_OUT_DIR/WenBar.app/Contents/Resources/bin/7zz"
  fi
  if [ -d "$APP_OUT_DIR/WenBar.app/Contents/PlugIns/WenBarFinderSync.appex" ]; then
    codesign "${CODESIGN_FLAGS[@]}" \
      --entitlements "$ROOT_DIR/WenBarFinderSync/WenBarFinderSync.entitlements" \
      "$APP_OUT_DIR/WenBar.app/Contents/PlugIns/WenBarFinderSync.appex"
  fi
  codesign "${CODESIGN_FLAGS[@]}" \
    --entitlements "$ROOT_DIR/WenBar/WenBar.entitlements" \
    "$APP_OUT_DIR/WenBar.app"
fi

echo "Verifying bundle signature..."
codesign --verify --deep --strict "$APP_OUT_DIR/WenBar.app"

APPEX_PATH="$APP_OUT_DIR/WenBar.app/Contents/PlugIns/WenBarFinderSync.appex"
if [ -d "$APPEX_PATH" ]; then
  echo "Registering FinderSync extension via pluginkit..."
  pluginkit -a "$APPEX_PATH" || true
  pluginkit -e use -i com.wenbar.app.FinderSync || true
fi

echo "Build complete: $APP_OUT_DIR/WenBar.app"
