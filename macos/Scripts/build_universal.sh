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

# Optionally bundle companion browser extensions from sibling workspace repo (../extensions/).
WORKSPACE_EXT_DIR="$(cd "$PWD/../.." && pwd)/extensions"
BUNDLED_EXTS=0
if [[ -d "$WORKSPACE_EXT_DIR" ]]; then
  if [[ -f "$WORKSPACE_EXT_DIR/chrome/manifest.json" ]]; then
    echo "==> Bundling Chrome extension from $WORKSPACE_EXT_DIR/chrome..."
    rm -rf "$APP_BUNDLE/Contents/Resources/ytmusic-bridge"
    mkdir -p "$APP_BUNDLE/Contents/Resources/ytmusic-bridge"
    rsync -a --exclude=".git" --exclude=".git*" --exclude="scripts" --exclude="build" --exclude="dist" --exclude="README.md" --exclude=".DS_Store" \
      "$WORKSPACE_EXT_DIR/chrome/" "$APP_BUNDLE/Contents/Resources/ytmusic-bridge/"
    BUNDLED_EXTS=1
  fi
  if [[ -f "$WORKSPACE_EXT_DIR/firefox/manifest.json" ]]; then
    echo "==> Bundling Firefox/Zen extension from $WORKSPACE_EXT_DIR/firefox..."
    rm -rf "$APP_BUNDLE/Contents/Resources/ytmusic-bridge-firefox"
    mkdir -p "$APP_BUNDLE/Contents/Resources/ytmusic-bridge-firefox"
    rsync -a --exclude=".git" --exclude=".git*" --exclude="scripts" --exclude="build" --exclude="dist" --exclude="web-ext-artifacts" --exclude="README.md" --exclude="AMO_PUBLISHING.md" --exclude=".DS_Store" \
      "$WORKSPACE_EXT_DIR/firefox/" "$APP_BUNDLE/Contents/Resources/ytmusic-bridge-firefox/"
    BUNDLED_EXTS=1
  fi
fi
if [[ "$BUNDLED_EXTS" -eq 1 ]]; then
  codesign --force --sign - "$APP_BUNDLE" >/dev/null
fi

touch "$APP_BUNDLE"
"$LSREGISTER" -f "$APP_BUNDLE" 2>/dev/null || true

echo "==> SUCCESS: Universal binary built cleanly at $APP_BUNDLE"
