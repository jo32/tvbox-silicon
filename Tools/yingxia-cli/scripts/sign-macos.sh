#!/usr/bin/env bash
# Signs and notarizes the macOS bundles of a published CLI release, then replaces them on GitHub (run on the release
# Mac, which has the Developer ID identity and the App Store Connect API key; see Tools/yingxia-cli/RELEASING.md).
#   Tools/yingxia-cli/scripts/sign-macos.sh <version> --identity <sha1> --notary-key <p8> --notary-key-id <id> --notary-issuer <uuid>
set -euo pipefail
VERSION=$1; shift
while [ $# -gt 0 ]; do case "$1" in
  --identity) IDENTITY=$2; shift 2 ;; --notary-key) KEY=$2; shift 2 ;; --notary-key-id) KEY_ID=$2; shift 2 ;; --notary-issuer) ISSUER=$2; shift 2 ;;
  *) echo "unknown option $1" >&2; exit 1 ;; esac; done
HERE=$(cd "$(dirname "$0")/.." && pwd); REPO=$(cd "$HERE/../.." && pwd)
ENTITLEMENTS="$REPO/Config/macOS/Hosts.entitlements"   # JIT for Node and Java, unsigned memory, outside libraries
TAG="cli-v$VERSION"; WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
gh release download "$TAG" --repo jo32/tvbox-silicon --pattern "yingxia-$VERSION-macos-*.tar.gz" --pattern SHA256SUMS.txt
for archive in yingxia-"$VERSION"-macos-*.tar.gz; do
  name=${archive%.tar.gz}
  grep -q " $archive\$" SHA256SUMS.txt && (shasum -a 256 -c <(grep " $archive\$" SHA256SUMS.txt))
  rm -rf "$name"; tar -xzf "$archive"
  # Inside out: every Mach-O (dylibs, .so, executables) first, each with hardened runtime and a secure timestamp.
  find "$name" -type f | while read -r file; do
    if file -b "$file" | grep -q 'Mach-O'; then
      codesign --force --timestamp --options runtime --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$file"
    fi
  done
  ditto -c -k --keepParent "$name" "$name-notarize.zip"
  xcrun notarytool submit "$name-notarize.zip" --key "$KEY" --key-id "$KEY_ID" --issuer "$ISSUER" --wait --timeout 30m
  rm "$name-notarize.zip"
  tar -czf "$archive" "$name"
  codesign --verify --strict "$name/runtime/node/bin/node" "$name/bin/yx-tvscript" "$name/runtime/jre/bin/java"
  "$name/yingxia" --version
done
# Replace the macOS archives and their checksums; Linux and Windows lines stay as they are.
grep -v -- '-macos-' SHA256SUMS.txt > SHA256SUMS.new
shasum -a 256 yingxia-"$VERSION"-macos-*.tar.gz >> SHA256SUMS.new
sort -k2 SHA256SUMS.new > SHA256SUMS.txt
gh release upload "$TAG" --repo jo32/tvbox-silicon --clobber yingxia-"$VERSION"-macos-*.tar.gz SHA256SUMS.txt
echo "Signed and notarized macOS bundles uploaded to $TAG"
