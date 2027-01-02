#!/bin/bash
# Puts nodejs-mobile (Node.js built for iOS and tvOS; V8 runs without a JIT there) in build/NodeMobile, which
# Scripts/embed-node-mobile.sh adds to the iPhone, iPad and Apple TV apps. CatPawOpen (猫源) bundles run in it
# (EmbeddedNodeHost). The iOS and tvOS builds run this themselves, so nobody has to build Node.
#
# Prebuilt first: the framework is the release of https://github.com/jo32/nodejs-mobile pinned below
# (Node.js 26 LTS with Apple TV slices; that repository holds only the releases), checked against its SHA-256 and kept once per Mac in
# ~/Library/Caches/tvbox-nodejs-mobile, so other checkouts and worktrees only link to it.
# To try a framework you built yourself, point NODE_MOBILE_DIR at a folder
# holding NodeMobile.xcframework and LICENSE.node.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=26.15.1
RELEASE=v26.15.1-tvbox.1
ARCHIVE_SHA256=623dbbb1bff4ad97b7157f78eaa0758c67405b69cda8127896021f2ba9e9001f
LICENSE_SHA256=aab32fd9e51aaf2dd5218f2bcde3f567bfcd67f0eb8f8886c310d022251ef0ac
OUT=build/NodeMobile
CACHE_ROOT="${TVBOX_CACHE:-$HOME/Library/Caches}/tvbox-nodejs-mobile"
CACHE="$CACHE_ROOT/$RELEASE"

# Points build/NodeMobile at a folder; two builds (iOS and tvOS) may race to do it.
link() {
  [ "$(readlink "$OUT" 2>/dev/null)" = "$1" ] && return 0
  mkdir -p build
  rm -rf "$OUT"
  ln -s "$1" "$OUT" 2>/dev/null || [ "$(readlink "$OUT")" = "$1" ]
}

if [ -n "${NODE_MOBILE_DIR:-}" ]; then
  DIR=$(cd "$NODE_MOBILE_DIR" && pwd)
  [ -d "$DIR/NodeMobile.xcframework" ] || { echo "error: $DIR has no NodeMobile.xcframework" >&2; exit 1; }
  link "$DIR"
  echo "nodejs-mobile: using your build in $DIR"
  exit 0
fi

if [ "$(cat "$CACHE/VERSION" 2>/dev/null)" != "$RELEASE" ]; then
  echo "nodejs-mobile: downloading the prebuilt $RELEASE (about 80 MB, once per Mac)"
  mkdir -p "$CACHE_ROOT"
  TMP=$(mktemp -d "$CACHE_ROOT/.download.XXXXXX")
  trap 'rm -rf "$TMP"' EXIT
  BASE="https://github.com/jo32/nodejs-mobile/releases/download/$RELEASE"
  curl -fsSL --retry 3 -o "$TMP/apple.zip" "$BASE/nodejs-mobile-v$VERSION-apple.zip"
  echo "$ARCHIVE_SHA256  $TMP/apple.zip" | shasum -a 256 -c - > /dev/null
  # Node.js's LICENSE covers Node.js and the dependencies built into the framework.
  curl -fsSL --retry 3 -o "$TMP/LICENSE" "$BASE/LICENSE"
  echo "$LICENSE_SHA256  $TMP/LICENSE" | shasum -a 256 -c - > /dev/null
  mkdir "$TMP/release"
  unzip -q "$TMP/apple.zip" 'NodeMobile.xcframework/*' -d "$TMP/release"
  cp "$TMP/LICENSE" "$TMP/release/LICENSE.node"
  echo "$RELEASE" > "$TMP/release/VERSION"
  # A complete folder appears in one rename (rename(2), which unlike mv never moves it into a folder already
  # there); when another build got there first, its copy is the same.
  [ -f "$CACHE/VERSION" ] || rm -rf "$CACHE"
  perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$TMP/release" "$CACHE" || [ "$(cat "$CACHE/VERSION" 2>/dev/null)" = "$RELEASE" ]
fi
link "$CACHE"
echo "nodejs-mobile $RELEASE is in $OUT"
