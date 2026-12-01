#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"

VERSION="$(sed -n 's/.*MARKETING_VERSION: *"\{0,1\}\([0-9][0-9.]*\)"\{0,1\}.*/\1/p' project.yml | head -1)"
BUILD="$(sed -n 's/.*CURRENT_PROJECT_VERSION: *"\{0,1\}\([0-9][0-9]*\)"\{0,1\}.*/\1/p' project.yml | head -1)"
if [ -z "$VERSION" ] || [ -z "$BUILD" ]; then
  echo "error: could not read MARKETING_VERSION / CURRENT_PROJECT_VERSION from project.yml" >&2
  exit 1
fi

# Invocation-owned staging and DerivedData so pre-existing build directories
# (including .derivedData-release) are never deleted or reused.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/opencode-widget-dmg.XXXXXX")"
DERIVED_DATA="$STAGE/DerivedData"
DMG_ROOT="$STAGE/dmg-root"
trap 'rm -rf "$STAGE"' EXIT

xcodegen generate
xcodebuild \
  -project OpencodeWidgetApp.xcodeproj \
  -scheme OpencodeWidgetApp \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  build

APP="$DERIVED_DATA/Build/Products/Release/OpencodeWidgetApp.app"
mkdir -p "$DMG_ROOT"
ditto "$APP" "$DMG_ROOT/OpencodeWidgetApp.app"
STAGED_APP="$DMG_ROOT/OpencodeWidgetApp.app"

# Zipping or syncing the bundle stamps AppleDouble "._*" siblings and folder-sync
# attributes. codesign rejects both ("file added", "detritus not allowed"), and a
# broken seal is what made the build 17 download fail Gatekeeper.
find "$STAGED_APP" -name '._*' -type f -delete
find "$STAGED_APP" -name '.DS_Store' -type f -delete
xattr -cr "$STAGED_APP" 2>/dev/null || true

codesign --force --deep --sign - "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

# Refuse to package a bundle whose embedded version drifted from project.yml.
ACTUAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGED_APP/Contents/Info.plist")"
ACTUAL_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$STAGED_APP/Contents/Info.plist")"
if [ "$ACTUAL_VERSION" != "$VERSION" ] || [ "$ACTUAL_BUILD" != "$BUILD" ]; then
  echo "error: bundle reports $ACTUAL_VERSION ($ACTUAL_BUILD), expected $VERSION ($BUILD)" >&2
  exit 1
fi

ln -s /Applications "$DMG_ROOT/Applications"
STAGED_DMG="$STAGE/OpencodeWidget-$VERSION.dmg"
hdiutil create \
  -volname "OpencodeWidgetApp" \
  -srcfolder "$DMG_ROOT" \
  -ov \
  -format UDZO \
  "$STAGED_DMG" >/dev/null
hdiutil verify "$STAGED_DMG" >/dev/null

# Verify what a user actually receives, not just the staging copy.
MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/opencode-widget-mount.XXXXXX")"
cleanup_mount() { hdiutil detach "$MOUNT" -quiet || true; rm -rf "$MOUNT"; }
trap 'cleanup_mount; rm -rf "$STAGE"' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$STAGED_DMG" >/dev/null
codesign --verify --deep --strict "$MOUNT/OpencodeWidgetApp.app"
cleanup_mount
trap 'rm -rf "$STAGE"' EXIT

# Never overwrite an existing published artifact.
mkdir -p build
OUTPUT="build/OpencodeWidget-$VERSION.dmg"
if [ -e "$OUTPUT" ]; then
  OUTPUT="build/OpencodeWidget-$VERSION-$(date +%Y%m%d%H%M%S).dmg"
fi
cp "$STAGED_DMG" "$OUTPUT"

echo "$OUTPUT"
echo "version: $VERSION ($BUILD)" >&2
echo "sha256: $(shasum -a 256 "$OUTPUT" | awk '{print $1}')" >&2
