#!/usr/bin/env bash
set -euo pipefail

# QuickZip macOS Universal Release Packager (arm64 + x86_64)
# Builds Release QuickZip.app + embedded QuickZipFinder.appex as a single Universal binary,
# signs sandboxed Finder extension + unsandboxed host app,
# verifies bundle identity / bilingual InfoPlist.strings / signature / entitlements /
# zero Homebrew dylib linkage / recursive Mach-O dual-architecture (`lipo -archs`),
# creates a verified UDZO DMG (`QuickZip-<version>-universal.dmg`), and cleans temporary build dirs.
#
# Usage:
#   ./scripts/package_macos.sh [--output-dir <dir>] [--version <X.Y.Z>]
#                              [--build-number <N>] [--repo <owner/repo>]
#                              [--notes <text>] [--keep-app]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

OUTPUT_DIR="$ROOT_DIR/Release"
VERSION_OVERRIDE=""
BUILD_NUMBER_OVERRIDE=""
REPO_SLUG="Altair-Codes/Quick-Zip"
RELEASE_NOTES="QuickZip（快捷压缩）macOS Universal 通用发行版更新"
KEEP_APP="0"

while [[ $# -gt 0 ]]; do
  case "$1" in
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
    --repo)
      REPO_SLUG="$2"
      shift 2
      ;;
    --notes)
      RELEASE_NOTES="$2"
      shift 2
      ;;
    --keep-app)
      KEEP_APP="1"
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

VENDOR_LIB_DIR="$ROOT_DIR/Vendor/prebuilt/universal/lib"
if [[ ! -f "$VENDOR_LIB_DIR/libarchive.a" || ! -f "$VENDOR_LIB_DIR/liblzma.a" ]]; then
  echo "ERROR: Missing universal static libraries in $VENDOR_LIB_DIR" >&2
  echo "Run: ./Vendor/scripts/build_deps.sh --arch universal" >&2
  exit 1
fi

for static_lib in "$VENDOR_LIB_DIR/libarchive.a" "$VENDOR_LIB_DIR/liblzma.a"; do
  STATIC_ARCHS="$(lipo -archs "$static_lib")"
  if [[ "$STATIC_ARCHS" != *"arm64"* || "$STATIC_ARCHS" != *"x86_64"* ]]; then
    echo "ERROR: Static library $static_lib is not universal (got: $STATIC_ARCHS)" >&2
    exit 1
  fi
done

INFO_PLIST="$ROOT_DIR/QuickZipApp/Resources/Info.plist"
ENTITLEMENTS="$ROOT_DIR/QuickZipApp/Resources/QuickZip.entitlements"
FINDER_ENTITLEMENTS="$ROOT_DIR/QuickZipFinder/QuickZipFinder.entitlements"
VERSION="${VERSION_OVERRIDE:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")}"
BUILD_NUM="${BUILD_NUMBER_OVERRIDE:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST")}"

WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/quickzip-package-universal.XXXXXX")"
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

echo "[package] Building Universal QuickZip.app (v${VERSION}, archs: arm64 x86_64)..."
if ! xcodebuild \
  -project "$ROOT_DIR/QuickZip.xcodeproj" \
  -scheme QuickZip \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  VENDOR_ARCH=universal \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" \
  build >"$WORK_TMP/xcodebuild.log" 2>&1; then
  echo "ERROR: xcodebuild failed! Tail of build log:" >&2
  tail -n 80 "$WORK_TMP/xcodebuild.log" >&2
  exit 1
fi
tail -n 5 "$WORK_TMP/xcodebuild.log"

APP_PATH="$DERIVED_DATA/Build/Products/Release/QuickZip.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Built app bundle not found at $APP_PATH" >&2
  exit 1
fi

APP_PLIST="$APP_PATH/Contents/Info.plist"
FINDER_APPEX="$APP_PATH/Contents/PlugIns/QuickZipFinder.appex"
if [[ ! -d "$FINDER_APPEX" ]]; then
  echo "ERROR: Embedded QuickZipFinder.appex not found at $FINDER_APPEX" >&2
  exit 1
fi
FINDER_PLIST="$FINDER_APPEX/Contents/Info.plist"

if [[ -n "$VERSION_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION_OVERRIDE" "$APP_PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION_OVERRIDE" "$FINDER_PLIST"
fi
if [[ -n "$BUILD_NUMBER_OVERRIDE" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER_OVERRIDE" "$APP_PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER_OVERRIDE" "$FINDER_PLIST"
fi

echo "[package] Cleaning extended attributes and signing nested Finder extension + host app..."
xattr -cr "$APP_PATH"
codesign --force --sign - --entitlements "$FINDER_ENTITLEMENTS" "$FINDER_APPEX"
codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP_PATH"

echo "[package] Verifying code signature, entitlements, bundle metadata, and bilingual display names..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

FINDER_ENT_DUMP="$(codesign -d --entitlements - --xml "$FINDER_APPEX" 2>&1)"
if ! grep -q "com.apple.security.app-sandbox" <<<"$FINDER_ENT_DUMP"; then
  echo "ERROR: Finder extension App Sandbox entitlement missing after codesign!" >&2
  exit 1
fi

FINDER_BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$FINDER_PLIST")"
if [[ "$FINDER_BUNDLE_ID" != "com.altair.quickzip.finder" ]]; then
  echo "ERROR: Unexpected Finder extension CFBundleIdentifier: $FINDER_BUNDLE_ID" >&2
  exit 1
fi

BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$APP_PLIST")"
BUNDLE_NAME="$(plutil -extract CFBundleName raw "$APP_PLIST")"
HAS_LOC_NAME="$(plutil -extract LSHasLocalizedDisplayName raw "$APP_PLIST")"
if [[ "$BUNDLE_ID" != "com.altair.quickzip" ]]; then
  echo "ERROR: Unexpected CFBundleIdentifier: $BUNDLE_ID" >&2
  exit 1
fi
if [[ "$BUNDLE_NAME" != "QuickZip" ]]; then
  echo "ERROR: Unexpected CFBundleName: $BUNDLE_NAME" >&2
  exit 1
fi
if [[ "$HAS_LOC_NAME" != "true" ]]; then
  echo "ERROR: LSHasLocalizedDisplayName must be true (got: $HAS_LOC_NAME)" >&2
  exit 1
fi

ZH_STRINGS="$APP_PATH/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
EN_STRINGS="$APP_PATH/Contents/Resources/en.lproj/InfoPlist.strings"
if [[ ! -f "$ZH_STRINGS" || ! -f "$EN_STRINGS" ]]; then
  echo "ERROR: Missing localized InfoPlist.strings inside QuickZip.app" >&2
  exit 1
fi
ZH_DISPLAY="$(plutil -extract CFBundleDisplayName raw "$ZH_STRINGS")"
EN_DISPLAY="$(plutil -extract CFBundleDisplayName raw "$EN_STRINGS")"
if [[ "$ZH_DISPLAY" != "快捷压缩" || "$EN_DISPLAY" != "QuickZip" ]]; then
  echo "ERROR: Unexpected localized display names (zh-Hans='$ZH_DISPLAY', en='$EN_DISPLAY')" >&2
  exit 1
fi
for ext_strings in \
  "$FINDER_APPEX/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" \
  "$FINDER_APPEX/Contents/Resources/en.lproj/InfoPlist.strings"; do
  if [[ ! -f "$ext_strings" ]]; then
    echo "ERROR: Missing Finder extension localization file: $ext_strings" >&2
    exit 1
  fi
  plutil -lint "$ext_strings" >/dev/null
done
echo "[package] Bundle metadata OK: id=${BUNDLE_ID}, finder=${FINDER_BUNDLE_ID}, name=${BUNDLE_NAME}, zh-Hans=${ZH_DISPLAY}, en=${EN_DISPLAY}"

echo "[package] Recursively verifying Mach-O architectures (x86_64 + arm64) and dynamic libraries..."
MACHO_COUNT=0
while IFS= read -r -d '' candidate; do
  if file -b "$candidate" | grep -q "Mach-O"; then
    MACHO_COUNT=$((MACHO_COUNT + 1))
    ARCHS_OUT="$(lipo -archs "$candidate")"
    REL_PATH="${candidate#$APP_PATH/}"
    echo "[package] Mach-O: QuickZip.app/${REL_PATH} -> ${ARCHS_OUT}"
    if [[ "$ARCHS_OUT" != *"x86_64"* || "$ARCHS_OUT" != *"arm64"* ]]; then
      echo "ERROR: Mach-O file is not Universal (x86_64 + arm64): $candidate ($ARCHS_OUT)" >&2
      exit 1
    fi
    OTOOL_OUT="$(otool -L "$candidate")"
    if grep -E "/opt/homebrew|/usr/local" <<<"$OTOOL_OUT"; then
      echo "ERROR: Found forbidden Homebrew or /usr/local dynamic library linkage in $candidate!" >&2
      exit 1
    fi
  fi
done < <(find "$APP_PATH" -type f -print0)

if [[ "$MACHO_COUNT" -lt 2 ]]; then
  echo "ERROR: Expected at least 2 Mach-O binaries (host + QuickZipFinder.appex), found ${MACHO_COUNT}!" >&2
  exit 1
fi
echo "[package] Verified ${MACHO_COUNT} Mach-O binary file(s): all Universal (x86_64 + arm64) with zero Homebrew dylib refs."

if [[ "$KEEP_APP" == "1" ]]; then
  rm -rf "$OUTPUT_DIR/QuickZip.app"
  ditto "$APP_PATH" "$OUTPUT_DIR/QuickZip.app"
  codesign --verify --deep --strict "$OUTPUT_DIR/QuickZip.app"
fi

DMG_NAME="QuickZip-${VERSION}-universal.dmg"
ZIP_NAME="QuickZip-${VERSION}-universal.zip"
DMG_PATH="$OUTPUT_DIR/$DMG_NAME"
ZIP_PATH="$OUTPUT_DIR/$ZIP_NAME"
MANIFEST_PATH="$OUTPUT_DIR/update-manifest.json"
SHA_FILE="$OUTPUT_DIR/SHA256SUMS.txt"
rm -f "$DMG_PATH" "$ZIP_PATH" "$MANIFEST_PATH" "$SHA_FILE"

echo "[package] Creating ZIP archive for in-app hot update: ${ZIP_NAME}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "[package] Creating verified Universal DMG: ${DMG_NAME}..."
ditto "$APP_PATH" "$STAGE_DIR/QuickZip.app"
ln -s /Applications "$STAGE_DIR/Applications"

hdiutil create \
  -volname "QuickZip ${VERSION}" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

hdiutil verify "$DMG_PATH"

hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MNT_DIR" >/dev/null
codesign --verify --deep --strict --verbose=2 "$MNT_DIR/QuickZip.app"
if ! codesign -d --entitlements - --xml "$MNT_DIR/QuickZip.app/Contents/PlugIns/QuickZipFinder.appex" 2>&1 | grep -q "com.apple.security.app-sandbox"; then
  echo "ERROR: Mounted DMG Finder extension missing App Sandbox entitlement!" >&2
  exit 1
fi
hdiutil detach "$MNT_DIR" -force >/dev/null

TAG="v${VERSION}"
ZIP_SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
DMG_SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
ZIP_BYTES="$(stat -f%z "$ZIP_PATH")"
PUBLISHED_AT="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP_PLIST" 2>/dev/null || echo '14.0')"

cat > "$SHA_FILE" <<EOF
${DMG_SHA256}  ${DMG_NAME}
${ZIP_SHA256}  ${ZIP_NAME}
EOF

python3 - "$MANIFEST_PATH" "$VERSION" "$BUILD_NUM" "$TAG" "$PUBLISHED_AT" "$MIN_MACOS" "$RELEASE_NOTES" "$REPO_SLUG" "$ZIP_NAME" "$DMG_NAME" "$ZIP_SHA256" "$ZIP_BYTES" <<'PY'
import json, sys

(
    manifest_path,
    version,
    build_num,
    tag,
    published_at,
    min_macos,
    release_notes,
    repo_slug,
    zip_name,
    dmg_name,
    zip_sha256,
    zip_bytes,
) = sys.argv[1:]

manifest = {
    "schemaVersion": 1,
    "appName": "QuickZip",
    "bundleIdentifier": "com.altair.quickzip",
    "version": version,
    "build": int(build_num),
    "tag": tag,
    "publishedAt": published_at,
    "minimumMacOS": min_macos,
    "releaseNotes": release_notes,
    "releaseUrl": f"https://github.com/{repo_slug}/releases/tag/{tag}",
    "assets": {
        "universal": {
            "zipUrl": f"https://github.com/{repo_slug}/releases/download/{tag}/{zip_name}",
            "dmgUrl": f"https://github.com/{repo_slug}/releases/download/{tag}/{dmg_name}",
            "sha256": zip_sha256,
            "sizeBytes": int(zip_bytes),
        }
    },
}

with open(manifest_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY

echo "[package] Packaged artifacts:"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$MANIFEST_PATH" "$SHA_FILE"
cat "$SHA_FILE"
if [[ "$KEEP_APP" == "1" ]]; then
  du -sh "$OUTPUT_DIR/QuickZip.app"
fi
