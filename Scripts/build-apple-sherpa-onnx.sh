#!/bin/bash
# Builds sherpa-onnx's C API with a static ONNX Runtime for Read Aloud in the novel reader
# (App/NovelReadAloud*.swift, Docs/novel-read-aloud.md): it runs the Kokoro voice model the app downloads.
# iPhone, iPad (device + Apple silicon simulator) and Mac (arm64 + x86_64). No Apple TV: ONNX Runtime has no
# tvOS build, so the TV reads aloud with the system voice.
# Output: build/SherpaOnnx/SherpaOnnx.xcframework (Vendor/SherpaOnnx links to it), one static library per
# platform with sherpa-onnx, its small dependencies and ONNX Runtime merged into it.
# Builds are kept in a cache shared by every checkout and worktree, one per recipe (the lines between RECIPE and
# END below), so a checkout usually just links the one already built (about 5 minutes otherwise; needs cmake).
set -euo pipefail
cd "$(dirname "$0")/.."
CACHE="${TVBOX_SHERPA_CACHE:-$HOME/Library/Caches/tvbox-sherpa-onnx}"
SIGNATURE="$( (sed -n '/^# RECIPE$/,/^# END$/p' "$0"; cat Scripts/sherpa-onnx-extras/*) | shasum -a 256 | cut -c1-16)"
OUTPUT="$CACHE/$SIGNATURE/SherpaOnnx.xcframework"
LINK="$PWD/build/SherpaOnnx/SherpaOnnx.xcframework"
link() {
  mkdir -p "$(dirname "$LINK")"
  [ "$(readlink "$LINK" 2>/dev/null)" = "$OUTPUT" ] || { rm -rf "$LINK"; ln -s "$OUTPUT" "$LINK"; }
}
if [ -f "$OUTPUT/Info.plist" ]; then
  link
  echo "sherpa-onnx is up to date: $OUTPUT"
  exit 0
fi
command -v cmake >/dev/null || { echo "cmake is missing (brew install cmake)" >&2; exit 1; }
WORK="$CACHE/work"
mkdir -p "$CACHE"
mkdir "$CACHE/lock" 2>/dev/null || { echo "Another sherpa-onnx build is running (or remove $CACHE/lock)" >&2; exit 1; }
trap 'rmdir "$CACHE/lock"' EXIT
mkdir -p "$WORK"
JOBS="${TVBOX_SHERPA_JOBS:-8}"

# RECIPE
VERSION=2.0.4
COMMIT=4d40f91e0ddedf4bc7937aee5a2ca5862785a745
ORT_VERSION=1.28.2
SOURCE="$WORK/sherpa-onnx-v$VERSION"
if [ ! -f "$SOURCE/CMakeLists.txt" ]; then
  rm -rf "$SOURCE.download"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "v$VERSION" https://github.com/k2-fsa/sherpa-onnx.git "$SOURCE.download"
  test "$(git -C "$SOURCE.download" rev-parse HEAD)" = "$COMMIT"
  rm -rf "$SOURCE"; mv "$SOURCE.download" "$SOURCE"
fi
# ONNX Runtime as static libraries: the iOS build sherpa-onnx's own build-ios.sh uses; the Mac one comes from
# its CMake files (onnxruntime-osx-*-static.cmake) during the Mac build.
ORT_IOS="$WORK/onnxruntime-ios-$ORT_VERSION/onnxruntime.xcframework"
if [ ! -d "$ORT_IOS/ios-arm64" ]; then
  rm -rf "$WORK/onnxruntime-ios-$ORT_VERSION"; mkdir -p "$WORK/onnxruntime-ios-$ORT_VERSION"
  curl -fsSL -o "$WORK/ort-ios.zip" "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v$ORT_VERSION/onnxruntime-ios-static-xcframework-$ORT_VERSION.xcframework.zip"
  (cd "$WORK/onnxruntime-ios-$ORT_VERSION" && unzip -q "$WORK/ort-ios.zip")
  rm -f "$WORK/ort-ios.zip"
fi
COMMON=(-DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DSHERPA_ONNX_ENABLE_PYTHON=OFF -DSHERPA_ONNX_ENABLE_BINARY=OFF
  -DSHERPA_ONNX_ENABLE_TESTS=OFF -DSHERPA_ONNX_ENABLE_CHECK=OFF -DSHERPA_ONNX_ENABLE_PORTAUDIO=OFF -DSHERPA_ONNX_ENABLE_JNI=OFF
  -DSHERPA_ONNX_ENABLE_C_API=ON -DSHERPA_ONNX_ENABLE_WEBSOCKET=OFF -DSHERPA_ONNX_BUILD_C_API_EXAMPLES=OFF -DSHERPA_ONNX_ENABLE_TTS=ON)
ios() { # platform folder
  local platform=$1 folder=$2 dir="$WORK/build-$1"
  export SHERPA_ONNXRUNTIME_LIB_DIR="$ORT_IOS/$folder"
  export SHERPA_ONNXRUNTIME_INCLUDE_DIR="$ORT_IOS/$folder/onnxruntime.framework/Headers"
  cmake -S "$SOURCE" -B "$dir" -DCMAKE_TOOLCHAIN_FILE="$SOURCE/toolchains/ios.toolchain.cmake" -DPLATFORM="$platform" \
    -DENABLE_BITCODE=0 -DENABLE_ARC=1 -DENABLE_VISIBILITY=0 -DDEPLOYMENT_TARGET=17.0 "${COMMON[@]}" >/dev/null
  cmake --build "$dir" -j "$JOBS" >/dev/null
  unset SHERPA_ONNXRUNTIME_LIB_DIR SHERPA_ONNXRUNTIME_INCLUDE_DIR
}
ios OS64 ios-arm64
ios SIMULATORARM64 ios-arm64_x86_64-simulator
MAC="$WORK/build-macos"
MACOSX_DEPLOYMENT_TARGET=14.0 cmake -S "$SOURCE" -B "$MAC" -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 "${COMMON[@]}" >/dev/null
cmake --build "$MAC" -j "$JOBS" >/dev/null
# Yingxia's additions (Scripts/sherpa-onnx-extras): sherpa-onnx's text normalizer behind a small C API, for the app's
# GPU Kokoro, and one ONNX Runtime session for the manga colorizer model. Built against the same kaldifst, OpenFst
# and ONNX Runtime headers as each build above and merged with them.
extras() { # build-dir sdk onnxruntime-include-dir clang-arguments...
  local dir=$1 sdk=$2 ort=$3; shift 3
  xcrun --sdk "$sdk" clang++ -std=c++17 -O2 "$@" -I"$dir/_deps/kaldifst-src" -I"$dir/_deps/openfst-src/src/include" \
    -c Scripts/sherpa-onnx-extras/yingxia-text-normalizer.cc -o "$dir/yingxia-text-normalizer.o"
  xcrun --sdk "$sdk" clang++ -std=c++17 -O2 "$@" -I"$ort" \
    -c Scripts/sherpa-onnx-extras/yingxia-colorizer.cc -o "$dir/yingxia-colorizer.o"
  libtool -static -o "$dir/lib/libyingxia-extras.a" "$dir/yingxia-text-normalizer.o" "$dir/yingxia-colorizer.o"
}
extras "$WORK/build-OS64" iphoneos "$ORT_IOS/ios-arm64/onnxruntime.framework/Headers" -target arm64-apple-ios17.0
extras "$WORK/build-SIMULATORARM64" iphonesimulator "$ORT_IOS/ios-arm64_x86_64-simulator/onnxruntime.framework/Headers" -target arm64-apple-ios17.0-simulator
# The Mac build's ONNX Runtime comes from sherpa-onnx's CMake files, headers and all, somewhere under _deps.
MAC_ORT_INCLUDE="$(dirname "$(find "$MAC/_deps" -name onnxruntime_c_api.h | head -1)")"
test -n "$MAC_ORT_INCLUDE" -a "$MAC_ORT_INCLUDE" != "."
extras "$MAC" macosx "$MAC_ORT_INCLUDE" -arch arm64 -arch x86_64 -mmacosx-version-min=14.0
# END

STAGE="$CACHE/$SIGNATURE.stage"
rm -rf "$STAGE"; mkdir -p "$STAGE/Headers"
cp "$SOURCE/sherpa-onnx/c-api/c-api.h" Scripts/sherpa-onnx-extras/yingxia-text-normalizer.h Scripts/sherpa-onnx-extras/yingxia-colorizer.h "$STAGE/Headers/"
cat > "$STAGE/Headers/module.modulemap" <<'EOF'
module SherpaOnnxC {
  header "c-api.h"
  header "yingxia-text-normalizer.h"
  header "yingxia-colorizer.h"
  export *
}
EOF
# One archive per platform: every library CMake made plus ONNX Runtime (thinned to arm64 for the simulator).
merge() { # build-dir onnxruntime-archive output
  local libs=()
  while IFS= read -r f; do libs+=("$f"); done < <(find "$1/lib" -name '*.a' | sort)
  libtool -static -no_warning_for_no_symbols -o "$3" "${libs[@]}" "$2"
}
mkdir -p "$STAGE/ios" "$STAGE/sim" "$STAGE/mac"
merge "$WORK/build-OS64" "$ORT_IOS/ios-arm64/onnxruntime.framework/onnxruntime" "$STAGE/ios/libSherpaOnnx.a"
lipo -thin arm64 "$ORT_IOS/ios-arm64_x86_64-simulator/onnxruntime.framework/onnxruntime" -output "$STAGE/sim/ort.a" 2>/dev/null \
  || cp "$ORT_IOS/ios-arm64_x86_64-simulator/onnxruntime.framework/onnxruntime" "$STAGE/sim/ort.a"
merge "$WORK/build-SIMULATORARM64" "$STAGE/sim/ort.a" "$STAGE/sim/libSherpaOnnx.a"
MAC_ORT="$(find "$MAC" -name 'libonnxruntime*.a' | head -1)"
[ -n "$MAC_ORT" ] || { echo "The Mac build has no static ONNX Runtime" >&2; exit 1; }
merge "$MAC" "$MAC_ORT" "$STAGE/mac/libSherpaOnnx.a"
rm -rf "$OUTPUT"; mkdir -p "$(dirname "$OUTPUT")"
xcodebuild -create-xcframework \
  -library "$STAGE/ios/libSherpaOnnx.a" -headers "$STAGE/Headers" \
  -library "$STAGE/sim/libSherpaOnnx.a" -headers "$STAGE/Headers" \
  -library "$STAGE/mac/libSherpaOnnx.a" -headers "$STAGE/Headers" \
  -output "$OUTPUT" >/dev/null
rm -rf "$STAGE"
link
echo "Built sherpa-onnx $VERSION with ONNX Runtime $ORT_VERSION: $OUTPUT"
