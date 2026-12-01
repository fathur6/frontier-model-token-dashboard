#!/bin/bash
set -euo pipefail

# Builds a distributable ZIP of the widget.
#
# A plain `zip -r` of the bundle drags AppleDouble "._*" siblings and folder-sync
# attributes into the archive. Those break the code signature: `codesign
# --verify` reports "file added: .../_Info.plist" and Gatekeeper rejects the
# download. The build 17 asset shipped exactly that way. This script signs only
# after stripping them, archives with ditto's resource-fork-free mode, and
# re-verifies the extracted copy before it reports success.

cd "$(dirname "$0")"

VERSION="$(sed -n 's/.*MARKETING_VERSION: *"\{0,1\}\([0-9][0-9.]*\)"\{0,1\}.*/\1/p' project.yml | head -1)"
BUILD="$(sed -n 's/.*CURRENT_PROJECT_VERSION: *"\{0,1\}\([0-9][0-9]*\)"\{0,1\}.*/\1/p' project.yml | head -1)"
if [ -z "$VERSION" ] || [ -z "$BUILD" ]; then
  echo "error: could not read MARKETING_VERSION / CURRENT_PROJECT_VERSION from project.yml" >&2
  exit 1
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/opencode-widget-zip.XXXXXX")"
DERIVED_DATA="$STAGE/DerivedData"
PAYLOAD="$STAGE/payload"
trap 'rm -rf "$STAGE"' EXIT

xcodegen generate
xcodebuild \
  -project OpencodeWidgetApp.xcodeproj \
  -scheme OpencodeWidgetApp \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  build >/dev/null

mkdir -p "$PAYLOAD"
ditto "$DERIVED_DATA/Build/Products/Release/OpencodeWidgetApp.app" "$PAYLOAD/OpencodeWidgetApp.app"
APP="$PAYLOAD/OpencodeWidgetApp.app"

find "$APP" -name '._*' -type f -delete
find "$APP" -name '.DS_Store' -type f -delete
xattr -cr "$APP" 2>/dev/null || true

codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

ACTUAL_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ACTUAL_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
if [ "$ACTUAL_VERSION" != "$VERSION" ] || [ "$ACTUAL_BUILD" != "$BUILD" ]; then
  echo "error: bundle reports $ACTUAL_VERSION ($ACTUAL_BUILD), expected $VERSION ($BUILD)" >&2
  exit 1
fi

STAGED_ZIP="$STAGE/OpencodeWidget-$VERSION.zip"
# --norsrc / --noextattr keep the archive free of resource forks and xattrs.
ditto -c -k --keepParent --norsrc --noextattr "$APP" "$STAGED_ZIP"

# An AppleDouble entry anywhere in the archive invalidates the signature on the
# receiving machine, so treat it as a packaging failure here.
if unzip -Z1 "$STAGED_ZIP" | grep -q '/\._\|^\._'; then
  echo "error: archive contains AppleDouble entries" >&2
  exit 1
fi

# Verify the archive by extracting exactly what a user would download.
VERIFY_DIR="$STAGE/verify"
mkdir -p "$VERIFY_DIR"
ditto -x -k "$STAGED_ZIP" "$VERIFY_DIR"
codesign --verify --deep --strict "$VERIFY_DIR/OpencodeWidgetApp.app"
/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$VERIFY_DIR/OpencodeWidgetApp.app/Contents/Info.plist" | grep -Fx "$BUILD" >/dev/null

mkdir -p build
OUTPUT="build/OpencodeWidget-$VERSION.zip"
if [ -e "$OUTPUT" ]; then
  OUTPUT="build/OpencodeWidget-$VERSION-$(date +%Y%m%d%H%M%S).zip"
fi
cp "$STAGED_ZIP" "$OUTPUT"

echo "$OUTPUT"
echo "version: $VERSION ($BUILD)" >&2
echo "sha256: $(shasum -a 256 "$OUTPUT" | awk '{print $1}')" >&2
