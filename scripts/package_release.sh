#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="${APP_VERSION:-1.0.0}"
RELEASE_DIR="$ROOT_DIR/dist/release"
APP_BUNDLE="$ROOT_DIR/dist/Quintfold.app"

echo "==> Building Universal Quintfold.app (v$VERSION, arm64 + x86_64)..."
UNIVERSAL=1 APP_VERSION="$VERSION" NO_INSTALL=1 bash "$ROOT_DIR/scripts/build_app.sh"

rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"

ZIP_NAME="Quintfold-universal.zip"
VERSIONED_ZIP_NAME="Quintfold-${VERSION}-universal.zip"
DMG_NAME="Quintfold-${VERSION}-universal.dmg"

echo "==> Creating ZIP archives..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$RELEASE_DIR/$ZIP_NAME"
cp "$RELEASE_DIR/$ZIP_NAME" "$RELEASE_DIR/$VERSIONED_ZIP_NAME"

echo "==> Creating drag-and-drop DMG ($DMG_NAME)..."
DMG_STAGE="$(mktemp -d)"
trap 'rm -rf "$DMG_STAGE"' EXIT

cp -R "$APP_BUNDLE" "$DMG_STAGE/Quintfold.app"
ln -s /Applications "$DMG_STAGE/Applications"

hdiutil create \
    -volname "Quintfold" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$RELEASE_DIR/$DMG_NAME" >/dev/null

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [ -n "$SIGN_IDENTITY" ]; then
    codesign --force --sign "$SIGN_IDENTITY" "$RELEASE_DIR/$DMG_NAME" 2>/dev/null \
        || codesign --force --timestamp=none --sign "$SIGN_IDENTITY" "$RELEASE_DIR/$DMG_NAME" 2>/dev/null || true
fi

echo "==> Generating SHA256SUMS.txt..."
(
    cd "$RELEASE_DIR"
    shasum -a 256 "$DMG_NAME" "$VERSIONED_ZIP_NAME" "$ZIP_NAME" > SHA256SUMS.txt
)

echo "==> Release artifacts ready in $RELEASE_DIR:"
ls -lh "$RELEASE_DIR"
cat "$RELEASE_DIR/SHA256SUMS.txt"
