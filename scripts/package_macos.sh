#!/usr/bin/env bash
set -euo pipefail

# Quick-zip macOS Release Packager
# Builds Release Quick-zip.app, signs with App Sandbox entitlements,
# verifies signature / entitlements / zero Homebrew dylib linkage / architectures,
# creates a verified UDZO DMG (and optional portable ZIP), and cleans temp dirs.
#
# Usage:
#   ./scripts/package_macos.sh [--arch arm64|x86_64|universal] [--output-dir <dir>]
#                              [--version <X.Y.Z>] [--build-number <N>] [--with-zip]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

ARCH_MODE="universal"
OUTPUT_DIR="$ROOT_DIR/Release/dist"
VERSION_OVERRIDE=""
BUILD_NUMBER_OVERRIDE=""
WITH_ZIP="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch)
      ARCH_MODE="$2"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --version)
      VERSION_OVERRIDE="$2"
      shift 2
      ;;
    --build-number)
      BUILD_NUMBER_OVERRIDE="$2"
      shift 2
      ;;
    --with-zip)
      WITH_ZIP="1"
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

case "$ARCH_MODE" in
  arm64)
    XCODE_ARCHS="arm64"
    EXPECTED_LIPO_ARCHS=("arm64")
    ;;
  x86_64)
    XCODE_ARCHS="x86_64"
    EXPECTED_LIPO_ARCHS=("x86_64")
    ;;
  universal)
    XCODE_ARCHS="arm64 x86_64"
    EXPECTED_LIPO_ARCHS=("arm64" "x86_64")
    ;;
  *)
    echo "Unsupported --arch: $ARCH_MODE (expected arm64, x86_64, or universal)" >&2
    exit 1
    ;;
esac

VENDOR_LIB_DIR="$ROOT_DIR/Vendor/prebuilt/$ARCH_MODE/lib"
if [[ ! -f "$VENDOR_LIB_DIR/libarchive.a" || ! -f "$VENDOR_LIB_DIR/liblzma.a" ]]; then
  echo "ERROR: Missing prebuilt static libraries in $VENDOR_LIB_DIR" >&2
  echo "Run: ./Vendor/scripts/build_deps.sh --arch $ARCH_MODE" >&2
  exit 1
fi

INFO_PLIST="$ROOT_DIR/QuickZipApp/Resources/Info.plist"
ENTITLEMENTS="$ROOT_DIR/QuickZipApp/Resources/QuickZip.entitlements"
VERSION="${VERSION_OVERRIDE:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")}"

WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/quickzip-package-${ARCH_MODE}.XXXXXX")"
MNT_DIR="$WORK_TMP/dmg-mnt"
DERIVED_DATA="$WORK_TMP/DerivedData"
STAGE_DIR="$WORK_TMP/dmg-stage"

cleanup() {
  if mount | grep -Fq "$MNT_DIR"; then
    hdiutil detach "$MNT_DIR" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK_TMP"
}
trap cleanup EXIT

mkdir -p "$OUTPUT_DIR" "$STAGE_DIR" "$MNT_DIR"

echo "[package:$ARCH_MODE] Building Quick-zip.app (v${VERSION}, archs: ${XCODE_ARCHS})..."
if ! xcodebuild \
  -project "$ROOT_DIR/Quick-zip.xcodeproj" \
  -scheme Quick-zip \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  VENDOR_ARCH="$ARCH_MODE" \
  ARCHS="$XCODE_ARCHS" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" \
  build >"$WORK_TMP/xcodebuild.log" 2>&1; then
  echo "ERROR: xcodebuild failed! Tail of build log:" >&2
  tail -n 80 "$WORK_TMP/xcodebuild.log" >&2
  exit 1
fi
tail -n 5 "$WORK_TMP/xcodebuild.log"

APP_PATH="$DERIVED_DATA/Build/Products/Release/Quick-zip.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app bundle not found at $APP_PATH" >&2
  exit 1
fi

APP_PLIST="$APP_PATH/Contents/Info.plist"
if [[ -n "$VERSION_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION_OVERRIDE" "$APP_PLIST"
fi
if [[ -n "$BUILD_NUMBER_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER_OVERRIDE" "$APP_PLIST"
fi

echo "[package:$ARCH_MODE] Cleaning extended attributes and signing with App Sandbox entitlements..."
xattr -cr "$APP_PATH"
codesign --force --deep --sign - --entitlements "$ENTITLEMENTS" "$APP_PATH"

echo "[package:$ARCH_MODE] Verifying code signature, entitlements, architectures, and dynamic libraries..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

ENT_DUMP="$(codesign -d --entitlements - --xml "$APP_PATH" 2>&1)"
if ! grep -q "com.apple.security.app-sandbox" <<<"$ENT_DUMP"; then
  echo "ERROR: App Sandbox entitlement missing after codesign!" >&2
  exit 1
fi

BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_PLIST")"
if [[ "$BUNDLE_ID" != "com.altair.quickzip" ]]; then
  echo "ERROR: Unexpected CFBundleIdentifier: $BUNDLE_ID" >&2
  exit 1
fi

BIN_PATH="$APP_PATH/Contents/MacOS/Quick-zip"
LIPO_OUT="$(lipo -info "$BIN_PATH")"
echo "[package:$ARCH_MODE] $LIPO_OUT"
for expected_arch in "${EXPECTED_LIPO_ARCHS[@]}"; do
  if ! grep -qw "$expected_arch" <<<"$LIPO_OUT"; then
    echo "ERROR: Expected architecture '$expected_arch' missing in $BIN_PATH" >&2
    exit 1
  fi
done

OTOOL_OUT="$(otool -L "$BIN_PATH")"
if grep -E "/opt/homebrew|/usr/local" <<<"$OTOOL_OUT"; then
  echo "ERROR: Found forbidden Homebrew or /usr/local dynamic library linkage!" >&2
  exit 1
fi
echo "[package:$ARCH_MODE] Dynamic libraries OK (zero Homebrew refs)."

DMG_PATH="$OUTPUT_DIR/Quick-zip_${VERSION}_${ARCH_MODE}.dmg"
rm -f "$DMG_PATH"

echo "[package:$ARCH_MODE] Creating verified DMG: $(basename "$DMG_PATH")..."
ditto "$APP_PATH" "$STAGE_DIR/Quick-zip.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
  -volname "Quick-zip ${VERSION} (${ARCH_MODE})" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

hdiutil verify "$DMG_PATH"

hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MNT_DIR" >/dev/null
codesign --verify --deep --strict --verbose=2 "$MNT_DIR/Quick-zip.app"
if ! codesign -d --entitlements - --xml "$MNT_DIR/Quick-zip.app" 2>&1 | grep -q "com.apple.security.app-sandbox"; then
  echo "ERROR: Mounted DMG app missing App Sandbox entitlement!" >&2
  exit 1
fi
hdiutil detach "$MNT_DIR" -force >/dev/null

if [[ "$WITH_ZIP" == "1" ]]; then
  ZIP_PATH="$OUTPUT_DIR/Quick-zip_${VERSION}_${ARCH_MODE}.zip"
  rm -f "$ZIP_PATH"
  echo "[package:$ARCH_MODE] Creating portable ZIP: $(basename "$ZIP_PATH")..."
  ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"
fi

echo "[package:$ARCH_MODE] Packaged artifacts:"
ls -lh "$OUTPUT_DIR"/Quick-zip_"${VERSION}"_"${ARCH_MODE}".*
