#!/bin/bash
# Xcode build phase of the iPhone and iPad app: embeds ThreeRT with the yearly recap's 3D scenes, if
# Scripts/build-apple-threert.sh has made it, and signs it before Xcode signs the app. Without it the app shows a recap's
# film as the website draws it (App/RecapFilm.swift), so nobody needs to build ThreeRT.
set -euo pipefail
APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
case "$PLATFORM_NAME" in
  iphoneos) SLICE=ios-arm64 ;;
  iphonesimulator) SLICE=ios-arm64-simulator ;;
  *) exit 0 ;;
esac
FRAMEWORK="$SRCROOT/build/ThreeRTFilm/$SLICE/ThreeRT.framework"
COPY="$APP/Frameworks/ThreeRT.framework"
STAMP="${DERIVED_FILE_DIR:-$TARGET_TEMP_DIR}/embed-threert.stamp"
# A test build in a worktree that never made it takes the newest one another worktree of this clone has: without it the store's
# line can't be pulled, swiped or turned. A release uses only its own.
if [ ! -f "$FRAMEWORK/ThreeRT" ] && [ "${CONFIGURATION:-}" != Release ]; then
  while IFS= read -r TREE; do
    OTHER="$TREE/build/ThreeRTFilm/$SLICE/ThreeRT.framework"
    [ -f "$OTHER/ThreeRT" ] && [ -f "$OTHER/pages.js" ] || continue
    if [ ! -f "$FRAMEWORK/ThreeRT" ] || [ "$OTHER/ThreeRT" -nt "$FRAMEWORK/ThreeRT" ]; then FRAMEWORK=$OTHER; fi
  done < <(git -C "$SRCROOT" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
  if [ -f "$FRAMEWORK/ThreeRT" ]; then echo "note: ThreeRT comes from $FRAMEWORK"; fi
fi
if [ ! -f "$FRAMEWORK/ThreeRT" ]; then
  echo "warning: No ThreeRT in this build (Scripts/build-apple-threert.sh); recaps show the website's film and the store still pictures."
  rm -rf "$COPY" "$STAMP"
  exit 0
fi
# One made before layout projects has no pages.js: Watch Now and Explore could not be drawn by a script's scene.
if [ ! -f "$FRAMEWORK/pages.js" ]; then
  if [ "${CONFIGURATION:-}" = Release ]; then
    echo "error: ThreeRT in $FRAMEWORK is too old (no pages.js). Run Scripts/build-apple-threert.sh --film."
    exit 1
  fi
  echo "warning: ThreeRT in $FRAMEWORK is too old (no pages.js): 3D layout pages won't work. Run Scripts/build-apple-threert.sh --film."
fi
# Nor is one from before scenes stood behind the pages' views (page.place, page.run).
if [ -f "$FRAMEWORK/pages.js" ] && ! grep -q moment "$FRAMEWORK/pages.js"; then
  if [ "${CONFIGURATION:-}" = Release ]; then echo "error: pages.js in $FRAMEWORK is too old. Run Scripts/build-apple-threert.sh --film."; exit 1; fi
  echo "warning: pages.js in $FRAMEWORK is too old: scenes behind pages won't work. Run Scripts/build-apple-threert.sh --film."
fi
SIGN=
if [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then SIGN=yes; fi
KEY=$({
  echo "$APP|$SIGN|${EXPANDED_CODE_SIGN_IDENTITY:-}|${OTHER_CODE_SIGN_FLAGS:-}"
  find "$FRAMEWORK" -exec stat -f '%m %z %N' {} +
} | md5 -q)
if [ "$(cat "$STAMP" 2>/dev/null)" = "$KEY" ] && [ -f "$COPY/ThreeRT" ] && { [ -z "$SIGN" ] || [ -d "$COPY/_CodeSignature" ]; }; then exit 0; fi
rm -f "$STAMP"
mkdir -p "$APP/Frameworks" "$(dirname "$STAMP")"
rsync -a --delete "$FRAMEWORK/" "$COPY/"
# A privacy manifest, as the other embedded runtimes carry.
cp "$SRCROOT/Config/Python/PrivacyInfo.xcprivacy" "$COPY/"
if [ -n "$SIGN" ]; then
  /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} --timestamp=none "$COPY"
fi
echo "$KEY" > "$STAMP"
