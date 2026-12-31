#!/usr/bin/env bash
set -euo pipefail

# QuickZip vendored static dependency builder (xz/liblzma + libarchive)
# Produces standalone static libraries with zero Homebrew dynamic library references.
# Usage: ./Vendor/scripts/build_deps.sh [--arch universal|arm64|x86_64]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
VENDOR_DIR="$ROOT_DIR/Vendor"
CACHE_DIR="$VENDOR_DIR/src-cache"
BUILD_TMP="$VENDOR_DIR/build-tmp/deps"
PREBUILT_DIR="$VENDOR_DIR/prebuilt"
PATCH_DIR="$VENDOR_DIR/patches"
LOCK_FILE="$VENDOR_DIR/versions.lock.json"

ARCH_MODE="universal"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch)
      ARCH_MODE="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

case "$ARCH_MODE" in
  arm64|x86_64|universal) ;;
  *)
    echo "Unsupported --arch value: $ARCH_MODE (expected arm64, x86_64, or universal)" >&2
    exit 1
    ;;
esac

read_lock() {
  python3 - "$LOCK_FILE" "$1" "$2" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
if sys.argv[2] == "root":
    print(data[sys.argv[3]])
else:
    print(data["dependencies"][sys.argv[2]][sys.argv[3]])
PY
}

DEPLOY_TARGET="$(read_lock root deploymentTarget)"
XZ_VER="$(read_lock xz version)"
XZ_URL="$(read_lock xz url)"
XZ_SHA="$(read_lock xz sha256)"
LA_VER="$(read_lock libarchive version)"
LA_URL="$(read_lock libarchive url)"
LA_SHA="$(read_lock libarchive sha256)"

XZ_TARBALL="$CACHE_DIR/xz-${XZ_VER}.tar.gz"
LA_TARBALL="$CACHE_DIR/libarchive-${LA_VER}.tar.xz"

mkdir -p "$CACHE_DIR"

fetch_and_verify() {
  local file="$1" url="$2" sha="$3"
  if [[ -f "$file" ]] && echo "$sha  $file" | shasum -a 256 -c - >/dev/null 2>&1; then
    echo "[deps] Verified cached $(basename "$file")"
    return
  fi
  echo "[deps] Downloading $(basename "$file")..."
  rm -f "$file"
  curl -fsSL --retry 3 --retry-delay 2 -o "$file" "$url"
  echo "$sha  $file" | shasum -a 256 -c -
}

fetch_and_verify "$XZ_TARBALL" "$XZ_URL" "$XZ_SHA"
fetch_and_verify "$LA_TARBALL" "$LA_URL" "$LA_SHA"

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
CC_BIN="$(xcrun --sdk macosx --find clang)"
NCPU="$(sysctl -n hw.ncpu)"

build_single_arch() {
  local arch="$1"
  local arch_tmp="$BUILD_TMP/$arch"
  local out_prefix="$PREBUILT_DIR/$arch"
  local host_triple
  if [[ "$arch" == "arm64" ]]; then
    host_triple="aarch64-apple-darwin"
  else
    host_triple="x86_64-apple-darwin"
  fi

  rm -rf "$arch_tmp" "$out_prefix"
  mkdir -p "$arch_tmp/xz-src" "$arch_tmp/la-src" "$out_prefix"

  local common_cppflags="-isysroot ${SDK_PATH}"
  local common_cflags="-arch ${arch} -isysroot ${SDK_PATH} -mmacosx-version-min=${DEPLOY_TARGET} -O2 -fPIC"
  local common_ldflags="-arch ${arch} -isysroot ${SDK_PATH} -mmacosx-version-min=${DEPLOY_TARGET}"
  export SDKROOT="$SDK_PATH"

  # 1. Build xz (liblzma.a)
  echo "[deps:$arch] Extracting & building xz ${XZ_VER}..."
  tar -xf "$XZ_TARBALL" -C "$arch_tmp/xz-src" --strip-components=1
  (
    cd "$arch_tmp/xz-src"
    CC="$CC_BIN" \
    CPPFLAGS="$common_cppflags" \
    CFLAGS="$common_cflags" \
    LDFLAGS="$common_ldflags" \
    ./configure \
      --host="$host_triple" \
      --prefix="$out_prefix" \
      --enable-static \
      --disable-shared \
      --disable-xz \
      --disable-xzdec \
      --disable-lzmadec \
      --disable-lzmainfo \
      --disable-scripts \
      --disable-doc \
      --disable-nls \
      --enable-threads=posix \
      >"$arch_tmp/xz-configure.log" 2>&1
    make -j"$NCPU" >"$arch_tmp/xz-build.log" 2>&1
    make install >"$arch_tmp/xz-install.log" 2>&1
  )

  # 2. Extract, patch & build libarchive (libarchive.a)
  echo "[deps:$arch] Extracting, patching & building libarchive ${LA_VER}..."
  tar -xf "$LA_TARBALL" -C "$arch_tmp/la-src" --strip-components=1
  (
    cd "$arch_tmp/la-src"
    for p in "$PATCH_DIR"/*.patch; do
      if [[ -f "$p" ]]; then
        echo "[deps:$arch] Applying $(basename "$p")"
        patch --batch -N -p1 < "$p"
      fi
    done

    # Explicitly isolate configure from Homebrew include/lib paths
    CC="$CC_BIN" \
    CPPFLAGS="-I${out_prefix}/include ${common_cppflags}" \
    CFLAGS="$common_cflags" \
    LDFLAGS="-L${out_prefix}/lib $common_ldflags" \
    PKG_CONFIG="/usr/bin/false" \
    ./configure \
      --host="$host_triple" \
      --prefix="$out_prefix" \
      --enable-static \
      --disable-shared \
      --disable-bsdtar \
      --disable-bsdcpio \
      --disable-bsdcat \
      --disable-bsdunzip \
      --disable-acl \
      --disable-xattr \
      --with-zlib \
      --with-bz2lib \
      --with-lzma \
      --with-iconv \
      --without-openssl \
      --without-nettle \
      --without-mbedtls \
      --without-cng \
      --without-zstd \
      --without-lz4 \
      --without-lzo2 \
      --without-libb2 \
      --without-xml2 \
      --without-expat \
      --without-pcre2 \
      --without-pcreposix \
      >"$arch_tmp/la-configure.log" 2>&1

    echo "[deps:$arch] Key libarchive config flags:"
    grep -E "HAVE_(COMMONCRYPTO|LIBZ|BZLIB_H|LZMA_H|ICONV|LIBCRYPTO|LIBZSTD|LIBLZ4|PKCS5_PBKDF2)" config.h | sort || true

    make -j"$NCPU" >"$arch_tmp/la-build.log" 2>&1
    make install >"$arch_tmp/la-install.log" 2>&1
  )

  # Generate THIRD_PARTY_LICENSES.txt from the exact unpacked sources
  {
    echo "QuickZip Third-Party Open Source Licenses"
    echo "=========================================="
    echo ""
    echo "1. libarchive ${LA_VER} (https://www.libarchive.org/)"
    echo "   Build patches: Vendor/patches/01-decoder-memlimit.patch"
    echo "------------------------------------------"
    cat "$arch_tmp/la-src/COPYING"
    echo ""
    echo "2. XZ Utils / liblzma ${XZ_VER} (https://tukaani.org/xz/)"
    echo "------------------------------------------"
    cat "$arch_tmp/xz-src/COPYING"
  } > "$VENDOR_DIR/THIRD_PARTY_LICENSES.txt"

  # Prune unnecessary doc/man/pkgconfig outputs from prebuilt
  rm -rf "$out_prefix/share" "$out_prefix/lib/pkgconfig" "$out_prefix/lib/"*.la

  # Verify no Homebrew paths leaked into headers or static archives
  if strings "$out_prefix/lib/libarchive.a" "$out_prefix/lib/liblzma.a" | grep -q "/opt/homebrew"; then
    echo "ERROR: Found /opt/homebrew reference in static archive!" >&2
    exit 1
  fi

  echo "[deps:$arch] Built static libraries:"
  ls -lh "$out_prefix/lib/libarchive.a" "$out_prefix/lib/liblzma.a"
}

if [[ "$ARCH_MODE" == "universal" ]]; then
  build_single_arch "arm64"
  build_single_arch "x86_64"
  rm -rf "$PREBUILT_DIR/universal"
  mkdir -p "$PREBUILT_DIR/universal/lib"
  cp -R "$PREBUILT_DIR/arm64/include" "$PREBUILT_DIR/universal/include"
  lipo -create "$PREBUILT_DIR/arm64/lib/liblzma.a" "$PREBUILT_DIR/x86_64/lib/liblzma.a" -output "$PREBUILT_DIR/universal/lib/liblzma.a"
  lipo -create "$PREBUILT_DIR/arm64/lib/libarchive.a" "$PREBUILT_DIR/x86_64/lib/libarchive.a" -output "$PREBUILT_DIR/universal/lib/libarchive.a"
  rm -rf "$PREBUILT_DIR/arm64" "$PREBUILT_DIR/x86_64"
  echo "[deps:universal] Created fat static archives in $PREBUILT_DIR/universal/lib"
else
  build_single_arch "$ARCH_MODE"
fi

# Clean temporary build directory to save disk space
rm -rf "$BUILD_TMP"
echo "[deps] Done."
