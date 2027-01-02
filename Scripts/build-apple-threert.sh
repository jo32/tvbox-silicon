#!/bin/bash
# Builds ThreeRT (https://github.com/meshy-dev/ThreeRT, MIT: three.js on Metal without a browser) for the iPhone and iPad
# app, with the 3D scenes of the yearly recap, the store and the pages of layout projects (native.ts in website/src/recap, store and pages) in it -> build/ThreeRTFilm/<slice>/ThreeRT.framework,
# which Scripts/embed-threert.sh adds to the app. See Docs/threert.md.
#
#   Scripts/build-apple-threert.sh          everything (the first time about 5 minutes)
#   Scripts/build-apple-threert.sh --film   only the scenes, after a change in website/src/recap, store or pages (seconds)
#
# Needs Node 24. Rust is installed inside the work folder, not in the home folder. THREERT_WORK: another work folder,
# to share one between worktrees.
set -euo pipefail
cd "$(dirname "$0")/.."
COMMIT=61c9f4232aa25666c65f8b6d5e05c774b78eb0db
REPO=$PWD OUT=$PWD/build/ThreeRTFilm
mkdir -p "${THREERT_WORK:-build/threert-kit}" "$OUT"
WORK=$(cd "${THREERT_WORK:-build/threert-kit}" && pwd)
SRC=$WORK/src
export RUSTUP_HOME=$WORK/rustup CARGO_HOME=$WORK/cargo CARGO_TARGET_DIR=$WORK/target IPHONEOS_DEPLOYMENT_TARGET=17.0
export PATH=$CARGO_HOME/bin:$PATH

if [ "${1:-}" != --film ]; then
  [ -d "$SRC" ] || git init -q "$SRC"
  # A work folder kept from an earlier version moves to this one.
  if [ "$(git -C "$SRC" rev-parse -q --verify HEAD || true)" != "$COMMIT" ]; then
    git -C "$SRC" fetch -q --depth 1 https://github.com/meshy-dev/ThreeRT.git "$COMMIT"
    git -C "$SRC" checkout -q -f FETCH_HEAD
    rm -rf "$SRC/node_modules" "$SRC/android/node_modules"
  fi
  if [ ! -x "$CARGO_HOME/bin/rustup" ]; then
    BASE=https://static.rust-lang.org/rustup/dist/aarch64-apple-darwin/rustup-init
    curl -fsSL -o "$WORK/rustup-init" "$BASE"
    echo "$(curl -fsSL "$BASE.sha256" | awk '{print $1}')  $WORK/rustup-init" | shasum -a 256 -c - > /dev/null
    chmod +x "$WORK/rustup-init"
    "$WORK/rustup-init" -y --no-modify-path --profile minimal --default-toolchain none
    rm "$WORK/rustup-init"
  fi
  (cd "$SRC" && { rustup show active-toolchain > /dev/null 2>&1 || rustup toolchain install; rustup target add aarch64-apple-ios aarch64-apple-ios-sim; })
  [ -d "$SRC/node_modules" ] || (cd "$SRC" && npm ci --ignore-scripts --no-audit --no-fund)
  [ -d "$SRC/android/node_modules" ] || (cd "$SRC/android" && npm ci --ignore-scripts --no-audit --no-fund)
  # Its page runtime and three.js, as its own iPhone app has them.
  mkdir -p "$WORK/stage"
  echo '{"name":"Recap","id":"app.yingxia.recap","version":"1.0.0","build":1,"input":{"touch":{"needs":[],"controls":"direct"}}}' > "$WORK/stage/app.json"
  : > "$WORK/stage/game.js"
  node "$SRC/android/build.ts" --js-only --app "$WORK/stage" --build-dir "$WORK/js" --release
fi

# The scenes, with the recap's own source and ThreeRT's shader translator.
node "$REPO/Scripts/build-threert-film.mjs" "$SRC" "$WORK/js/film.js"
node "$REPO/Scripts/build-threert-film.mjs" "$SRC" "$WORK/js/store.js" store
# Pages drawn by layout projects read their scripts with acorn (website/src/pages), the version website/package.json names.
ACORN=$(node -p "require('$REPO/website/package.json').devDependencies.acorn")
[ -f "$WORK/acorn-$ACORN/node_modules/acorn/package.json" ] || npm install --prefix "$WORK/acorn-$ACORN" --no-save --ignore-scripts --no-audit --no-fund "acorn@$ACORN"
THREERT_ACORN=$WORK/acorn-$ACORN/node_modules/acorn node "$REPO/Scripts/build-threert-film.mjs" "$SRC" "$WORK/js/pages.js" pages

for SLICE in ios-arm64:aarch64-apple-ios:iphoneos: ios-arm64-simulator:aarch64-apple-ios-sim:iphonesimulator:-simulator; do
  IFS=: read -r NAME TARGET SDK SUFFIX <<< "$SLICE"
  FRAMEWORK=$OUT/$NAME/ThreeRT.framework
  mkdir -p "$FRAMEWORK"
  if [ "${1:-}" != --film ]; then
    (cd "$SRC" && nice -n 5 cargo rustc --locked --release --lib --crate-type staticlib --target "$TARGET" --manifest-path android/native/Cargo.toml)
    ROOTS=() EXPORTS=()
    for CALL in set_sink start eval event frame resize visible stop free; do ROOTS+=(-u "_threert_$CALL"); EXPORTS+=(-Wl,-exported_symbol,_threert_$CALL); done
    LINKED=()
    for LIBRARY in Foundation Metal QuartzCore AVFAudio AudioToolbox JavaScriptCore Security SystemConfiguration IOSurface CoreText CoreGraphics ImageIO; do LINKED+=(-framework "$LIBRARY"); done
    # On its own, so that nothing in it meets the Java and Python runtimes' symbols, and nothing loads until a recap opens.
    xcrun -sdk "$SDK" clang -dynamiclib -target "arm64-apple-ios17.0$SUFFIX" "${ROOTS[@]}" "${EXPORTS[@]}" "$CARGO_TARGET_DIR/$TARGET/release/libthreert_android.a" \
      "${LINKED[@]}" -lc++ -liconv -lresolv -Wl,-dead_strip -Wl,-x -install_name @rpath/ThreeRT.framework/ThreeRT -o "$FRAMEWORK/ThreeRT"
    PLIST=$FRAMEWORK/Info.plist
    plutil -create xml1 "$PLIST"
    for PAIR in CFBundleIdentifier=dev.threert.film CFBundleExecutable=ThreeRT CFBundleInfoDictionaryVersion=6.0 CFBundleName=ThreeRT CFBundlePackageType=FMWK CFBundleShortVersionString=0.3.0 CFBundleVersion=1 MinimumOSVersion=17.0; do
      plutil -insert "${PAIR%%=*}" -string "${PAIR#*=}" "$PLIST"
    done
    # App Store Connect reads it from every framework.
    case "$SDK" in iphoneos) PLATFORM=iPhoneOS ;; *) PLATFORM=iPhoneSimulator ;; esac
    plutil -insert CFBundleSupportedPlatforms -json "[\"$PLATFORM\"]" "$PLIST"
    cp "$SRC/LICENSE" "$FRAMEWORK/LICENSE"
    rsync -a --delete "$WORK/js/assets/licenses/" "$FRAMEWORK/licenses/"
  fi
  cp "$WORK/js/assets/runtime.js" "$WORK/js/assets/three.js" "$WORK/js/film.js" "$WORK/js/store.js" "$WORK/js/pages.js" "$FRAMEWORK/"
  mkdir -p "$FRAMEWORK/licenses/acorn"; cp "$WORK/acorn-$ACORN/node_modules/acorn/LICENSE" "$FRAMEWORK/licenses/acorn/"
done
du -sh "$OUT"/*/ThreeRT.framework
