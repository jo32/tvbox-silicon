#!/bin/bash
# Builds libmpv for the second player engine (Docs/mpv-player-plan.md): mpv with the AVFoundation video output
# (frames go to an AVSampleBufferDisplayLayer, so HDR stays HDR and the system maps it on SDR screens), the
# AVFoundation/AudioUnit audio outputs, and libplacebo without any GPU backend (mpv needs its colour code only).
# It links against the app's own FFmpeg (Scripts/build-apple-ffmpeg.sh) and libass (Scripts/build-apple-libass.sh),
# so the app carries one copy of each. LGPL only (-Dgpl=false).
# Output: build/MPV/MPV.xcframework (Vendor/MPV links to it), one static library (libmpv + libplacebo) per platform.
# Builds are cached per recipe, patches and FFmpeg/libass build, like FFmpeg's. MPV_SLICES="macos-arm64 tvos"
# builds only those slices (for development; the result is cached under its own name).
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/build-apple-ffmpeg.sh > /dev/null
Scripts/build-apple-libass.sh > /dev/null
FFMPEG="$(readlink build/FFmpeg/FFmpeg.xcframework)"
LIBASS="$(readlink build/LibASS/LibASS.xcframework)"
CACHE="${TVBOX_MPV_CACHE:-$HOME/Library/Caches/tvbox-mpv}"
ALL_SLICES="macos-arm64 macos-x86_64 ios ios-simulator tvos tvos-simulator"
SLICES="${MPV_SLICES:-$ALL_SLICES}"
SIGNATURE="$({ sed -n '/^# RECIPE$/,/^# END$/p' "$0"; cat Vendor/MPV/patches/*.patch; echo "$FFMPEG $LIBASS"; } | shasum -a 256 | cut -c1-16)"
[ "$SLICES" = "$ALL_SLICES" ] || SIGNATURE="$SIGNATURE-$(echo "$SLICES" | tr ' ' '+')"
OUTPUT="$CACHE/$SIGNATURE/MPV.xcframework"
LINK="$PWD/build/MPV/MPV.xcframework"
link() {
  mkdir -p "$(dirname "$LINK")"
  [ "$(readlink "$LINK" 2>/dev/null)" = "$OUTPUT" ] || { rm -rf "$LINK"; ln -s "$OUTPUT" "$LINK"; }
}
if [ -f "$OUTPUT/Info.plist" ]; then
  link
  echo "mpv is up to date: $OUTPUT"
  exit 0
fi
WORK="$CACHE/work"
mkdir -p "$CACHE"
mkdir "$CACHE/lock" 2>/dev/null || { echo "Another mpv build is running (or remove $CACHE/lock)" >&2; exit 1; }
trap 'rmdir "$CACHE/lock"' EXIT
mkdir -p "$WORK"
PATCHES="$PWD/Vendor/MPV/patches"

# RECIPE
MPV_VERSION=0.41.0
MPV_COMMIT=41f6a645068483470267271e1d09966ca3b9f413
PLACEBO_VERSION=7.360.1
PLACEBO_COMMIT=cee9b076f2c63104ccfd497fa79c39a867293ec4
fetch() { # url tag commit dir
  if [ ! -f "$4/meson.build" ]; then
    rm -rf "$4.download"
    git -c advice.detachedHead=false clone --quiet --depth 1 --recurse-submodules --shallow-submodules --branch "$2" "$1" "$4.download"
    test "$(git -C "$4.download" rev-parse HEAD)" = "$3"
    rm -rf "$4"; mv "$4.download" "$4"
  fi
}
PLACEBO="$WORK/libplacebo-$PLACEBO_VERSION"
fetch https://github.com/haasn/libplacebo.git "v$PLACEBO_VERSION" "$PLACEBO_COMMIT" "$PLACEBO"
MPV_PRISTINE="$WORK/mpv-$MPV_VERSION"
fetch https://github.com/mpv-player/mpv.git "v$MPV_VERSION" "$MPV_COMMIT" "$MPV_PRISTINE"
# Patches (Vendor/MPV/UPSTREAM.md): the AVFoundation video output and the tvOS audio fixes from Streamyfin's
# MPVKit. The video output includes libplacebo's Vulkan headers but never calls them; without Vulkan they don't exist.
MPV="$WORK/mpv-$MPV_VERSION-patched"
rm -rf "$MPV"; cp -R "$MPV_PRISTINE" "$MPV"
for p in "$PATCHES"/*.patch; do patch -s -p1 -d "$MPV" < "$p"; done
sed -i '' -e '/#include <libplacebo\/vulkan.h>/d' -e '/#include <libplacebo\/renderer.h>/d' \
  -e '/#include <libplacebo\/utils\/upload.h>/d' "$MPV/video/out/vo_avfoundation.m"
TOOLS="$WORK/meson-1.9.1-ninja-1.13.2-jinja2-3.1.6"
if [ ! -x "$TOOLS/bin/ninja" ]; then
  rm -rf "$TOOLS"
  python3 -m venv "$TOOLS"
  "$TOOLS/bin/pip" install --quiet --disable-pip-version-check meson==1.9.1 ninja==1.13.2 jinja2==3.1.6
fi

# pkg-config files for the app's FFmpeg and libass, one xcframework slice each.
pc_version() { # header-dir lib PREFIX
  local major minor micro
  major=$(sed -n "s/^#define $3_VERSION_MAJOR *\([0-9]*\).*/\1/p" "$1/$2/version_major.h" "$1/$2/version.h" 2>/dev/null | head -1)
  minor=$(sed -n "s/^#define $3_VERSION_MINOR *\([0-9]*\).*/\1/p" "$1/$2/version.h")
  micro=$(sed -n "s/^#define $3_VERSION_MICRO *\([0-9]*\).*/\1/p" "$1/$2/version.h")
  echo "$major.$minor.$micro"
}
write_pc() { # dir framework-slice
  local pc=$1 ff="$FFMPEG/$2" ass="$LIBASS/$2" lib
  mkdir -p "$pc"
  local frameworks="-framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework AudioToolbox -framework CoreFoundation -framework Foundation -lz -liconv"
  for lib in libavcodec:LIBAVCODEC libavformat:LIBAVFORMAT libavutil:LIBAVUTIL libavfilter:LIBAVFILTER libswresample:LIBSWRESAMPLE libswscale:LIBSWSCALE; do
    printf 'Name: %s\nDescription: %s\nVersion: %s\nCflags: -I%s\nLibs: %s %s\n' "${lib%%:*}" "${lib%%:*}" \
      "$(pc_version "$ff/Headers" "${lib%%:*}" "${lib##*:}")" "$ff/Headers" "$ff/libFFmpeg.a" "$frameworks" > "$pc/${lib%%:*}.pc"
  done
  printf 'Name: libass\nDescription: libass\nVersion: 0.17.5\nCflags: -I%s\nLibs: %s -framework CoreText -framework CoreFoundation -lc++\n' \
    "$ass/Headers" "$ass/libASS.a" > "$pc/libass.pc"
}

build_slice() {
  local name=$1 sdk=$2 arch=$3 triple=$4 fw=$5
  local build="$WORK/build-$name" prefix="$WORK/install-$name"
  local sysroot cc
  sysroot="$(xcrun --sdk "$sdk" --show-sdk-path)"
  cc="$(xcrun --sdk "$sdk" --find clang)"
  rm -rf "$build" "$prefix"; mkdir -p "$build"
  write_pc "$build/pkgconfig" "$fw"
  cat > "$build/cross.txt" <<CROSS
[binaries]
c = '$cc'
objc = '$cc'
cpp = '$(xcrun --sdk "$sdk" --find clang++)'
ar = '$(xcrun --sdk "$sdk" --find ar)'
strip = '$(xcrun --sdk "$sdk" --find strip)'
pkg-config = '$(command -v pkg-config || command -v pkgconf)'
[built-in options]
c_args = ['-target', '$triple', '-isysroot', '$sysroot']
objc_args = ['-target', '$triple', '-isysroot', '$sysroot']
cpp_args = ['-target', '$triple', '-isysroot', '$sysroot']
c_link_args = ['-target', '$triple', '-isysroot', '$sysroot']
objc_link_args = ['-target', '$triple', '-isysroot', '$sysroot']
cpp_link_args = ['-target', '$triple', '-isysroot', '$sysroot']
[properties]
needs_exe_wrapper = true
[host_machine]
system = 'darwin'
cpu_family = '$arch'
cpu = '$arch'
endian = 'little'
CROSS
  # Only this slice's libraries, never ones installed on the Mac.
  export PKG_CONFIG_LIBDIR="$build/pkgconfig:$prefix/lib/pkgconfig" PKG_CONFIG_PATH=
  PATH="$TOOLS/bin:$PATH" meson setup "$build/placebo" "$PLACEBO" --cross-file "$build/cross.txt" \
    --prefix "$prefix" --libdir lib --buildtype release --default-library static \
    -Dvulkan=disabled -Dopengl=disabled -Dd3d11=disabled -Dglslang=disabled -Dshaderc=disabled -Dlcms=disabled \
    -Ddovi=enabled -Dlibdovi=disabled -Ddemos=false -Dtests=false -Dunwind=disabled -Dxxhash=disabled \
    > "$build/placebo-setup.log" 2>&1 || { tail -30 "$build/placebo-setup.log"; exit 1; }
  PATH="$TOOLS/bin:$PATH" ninja -C "$build/placebo" install > "$build/placebo-build.log" 2>&1 \
    || { tail -40 "$build/placebo-build.log"; exit 1; }
  local platform=()
  if [ "$sdk" = macosx ]; then
    platform=(-Dcoreaudio=enabled -Daudiounit=disabled)
  else
    platform=(-Dcoreaudio=disabled -Daudiounit=enabled)
  fi
  # Everything mpv would find by itself is off; only what the engine uses is on. zlib: Matroska tracks stored
  # compressed, as PGS subtitles often are, are skipped without it. `gl` is the one feature mpv turns
  # on by default, and vo_avfoundation doesn't draw with OpenGL.
  rm -rf "$build/mpv"
  PATH="$TOOLS/bin:$PATH" meson setup "$build/mpv" "$MPV" --cross-file "$build/cross.txt" \
    --prefix "$prefix" --libdir lib --buildtype release --default-library static -Dauto_features=disabled \
    -Dlibmpv=true -Dcplayer=false -Dgpl=false -Dtests=false -Dfuzzers=false -Dbuild-date=false \
    -Dgl=disabled -Diconv=enabled -Dzlib=enabled -Davfoundation=enabled -Dvo-avfoundation=enabled "${platform[@]}" \
    > "$build/mpv-setup.log" 2>&1 || { tail -40 "$build/mpv-setup.log"; exit 1; }
  PATH="$TOOLS/bin:$PATH" ninja -C "$build/mpv" install > "$build/mpv-build.log" 2>&1 \
    || { tail -40 "$build/mpv-build.log"; exit 1; }
  libtool -static -no_warning_for_no_symbols -o "$prefix/libMPV.a" "$prefix/lib/libmpv.a" "$prefix/lib/libplacebo.a"
  rm -rf "$prefix/headers"; mkdir -p "$prefix/headers"; cp -R "$prefix/include/mpv" "$prefix/headers/mpv"
  echo "mpv $name built"
}

for slice in $SLICES; do
  case $slice in
    macos-arm64) build_slice macos-arm64 macosx aarch64 arm64-apple-macos14.0 macos-arm64_x86_64 ;;
    macos-x86_64) build_slice macos-x86_64 macosx x86_64 x86_64-apple-macos14.0 macos-arm64_x86_64 ;;
    ios) build_slice ios iphoneos aarch64 arm64-apple-ios17.0 ios-arm64 ;;
    ios-simulator) build_slice ios-simulator iphonesimulator aarch64 arm64-apple-ios17.0-simulator ios-arm64-simulator ;;
    tvos) build_slice tvos appletvos aarch64 arm64-apple-tvos17.0 tvos-arm64 ;;
    tvos-simulator) build_slice tvos-simulator appletvsimulator aarch64 arm64-apple-tvos17.0-simulator tvos-arm64-simulator ;;
    *) echo "unknown slice $slice" >&2; exit 1 ;;
  esac
done
# END

arguments=()
if [[ " $SLICES " == *" macos-arm64 "* ]]; then
  mkdir -p "$WORK/install-macos"
  macs=("$WORK/install-macos-arm64/libMPV.a")
  [[ " $SLICES " == *" macos-x86_64 "* ]] && macs+=("$WORK/install-macos-x86_64/libMPV.a")
  lipo -create "${macs[@]}" -output "$WORK/install-macos/libMPV.a"
  rm -rf "$WORK/install-macos/headers"; cp -R "$WORK/install-macos-arm64/headers" "$WORK/install-macos/headers"
  arguments+=(-library "$WORK/install-macos/libMPV.a" -headers "$WORK/install-macos/headers")
fi
for slice in ios ios-simulator tvos tvos-simulator; do
  [[ " $SLICES " == *" $slice "* ]] && arguments+=(-library "$WORK/install-$slice/libMPV.a" -headers "$WORK/install-$slice/headers")
done
PARTIAL="$CACHE/$SIGNATURE.partial"
rm -rf "$OUTPUT" "$PARTIAL"; mkdir -p "$PARTIAL"
xcodebuild -create-xcframework "${arguments[@]}" -output "$PARTIAL/MPV.xcframework" > /dev/null
rm -rf "$(dirname "$OUTPUT")"; mv "$PARTIAL" "$(dirname "$OUTPUT")"
link
echo "mpv $MPV_VERSION: $OUTPUT"
