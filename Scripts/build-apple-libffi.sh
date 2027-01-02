#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$PWD/build/apple-runtime"
TARGET="${1:-ios}"
case "$TARGET" in
  ios) SDK=iphoneos; TRIPLE=arm64-apple-ios17.0 ;;
  ios-simulator) SDK=iphonesimulator; TRIPLE=arm64-apple-ios17.0-simulator ;;
  tvos) SDK=appletvos; TRIPLE=arm64-apple-tvos17.0 ;;
  tvos-simulator) SDK=appletvsimulator; TRIPLE=arm64-apple-tvos17.0-simulator ;;
  *) echo "Usage: $0 [ios|ios-simulator|tvos|tvos-simulator]" >&2; exit 2 ;;
esac
mkdir -p "$WORK"
ARCHIVE="$WORK/libffi-3.8.3.tar.gz"
if [ ! -f "$ARCHIVE" ]; then
  curl -fL --retry 2 https://github.com/libffi/libffi/releases/download/v3.8.3/libffi-3.8.3.tar.gz -o "$ARCHIVE.download"
  mv "$ARCHIVE.download" "$ARCHIVE"
fi
echo "ec4eced49619165c5a18a66b00a0a501250e74eb1b0e7b6547c8beabf95a98e2  $ARCHIVE" | shasum -a 256 -c -
if [ ! -d "$WORK/libffi-3.8.3" ]; then tar -xzf "$ARCHIVE" -C "$WORK"; fi
BUILD="$WORK/libffi-$TARGET-3.8.3"
mkdir -p "$BUILD"
cd "$BUILD"
SYSROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
CC="$(xcrun --sdk "$SDK" --find clang) -target $TRIPLE" \
  CFLAGS="-O2 -isysroot $SYSROOT" LDFLAGS="-isysroot $SYSROOT" \
  "$WORK/libffi-3.8.3/configure" --host=aarch64-apple-darwin \
  --disable-shared --enable-static --disable-docs --prefix="$BUILD/install"
make -j "${JOBS:-4}"
make install
test -f "$BUILD/install/lib/libffi.a"
echo "Static libffi: $BUILD/install/lib/libffi.a"
