#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

echo "==> Generating Xcode project from project.yml..."
xcodegen generate --spec project.yml

BUILD_DIR="$PWD/build/Release"
OLD_APP_BUNDLE="$BUILD_DIR/TibaTibaNotch.app"
APP_BUNDLE="$BUILD_DIR/Tiba Tiba Notch.app"
BINARY="$APP_BUNDLE/Contents/MacOS/Tiba Tiba Notch"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [[ -d "$OLD_APP_BUNDLE" ]]; then
  echo "==> Removing stale TibaTibaNotch.app bundle..."
  "$LSREGISTER" -u "$OLD_APP_BUNDLE" 2>/dev/null || true
  rm -rf "$OLD_APP_BUNDLE"
fi

echo "==> Building Release universal binary (arm64 + x86_64)..."
xcodebuild \
  -project TibaTibaNotch.xcodeproj \
  -scheme TibaTibaNotch \
  -configuration Release \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CONFIGURATION_BUILD_DIR="$BUILD_DIR" \
  build

if [[ ! -f "$BINARY" ]]; then
  echo "ERROR: Expected binary not found at $BINARY" >&2
  exit 1
fi

echo "==> Ensuring bundled hook scripts are executable..."
if [[ -d "$APP_BUNDLE/Contents/Resources/Hooks" ]]; then
  chmod +x "$APP_BUNDLE/Contents/Resources/Hooks"/*.sh 2>/dev/null || true
else
  # Fallback in case resources were flattened into Contents/Resources.
  chmod +x "$APP_BUNDLE/Contents/Resources"/*.sh 2>/dev/null || true
fi

echo "==> Verifying architectures with lipo..."
LIPO_OUT="$(lipo -info "$BINARY")"
echo "$LIPO_OUT"

if [[ "$LIPO_OUT" != *"arm64"* ]] || [[ "$LIPO_OUT" != *"x86_64"* ]]; then
  echo "ERROR: Binary is not a universal arm64 + x86_64 binary!" >&2
  exit 1
fi

echo "==> Verifying minimum macOS version (minos 12.0) with vtool..."
for ARCH in arm64 x86_64; do
  if ! VTOOL_OUT="$(vtool -arch "$ARCH" -show-build "$BINARY" 2>/dev/null)"; then
    VTOOL_OUT="$(vtool -arch "$ARCH" -show "$BINARY")"
  fi
  echo "--- vtool ($ARCH) ---"
  echo "$VTOOL_OUT"
  if ! grep -Eq 'minos[[:space:]]+12\.0([[:space:]]|$)' <<< "$VTOOL_OUT"; then
    echo "ERROR: Expected minos 12.0 for architecture $ARCH!" >&2
    exit 1
  fi
done

touch "$APP_BUNDLE"
"$LSREGISTER" -f "$APP_BUNDLE" 2>/dev/null || true

echo "==> SUCCESS: Universal binary built cleanly at $APP_BUNDLE"
