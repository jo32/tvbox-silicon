#!/usr/bin/env bash
# Signs and notarizes the macOS bundles of a published CLI release, then replaces them on GitHub (run on the release
# Mac, which has the Developer ID identity and the App Store Connect API key; see Tools/yingxia-cli/RELEASING.md).
#   Tools/yingxia-cli/scripts/sign-macos.sh <version> --identity <sha1> --notary-key <p8> --notary-key-id <id> --notary-issuer <uuid>
# Nothing on the release changes unless Apple accepts every archive, and each archive is swapped in only after its
# replacement has fully uploaded, so a failed run never leaves the release without a macOS download.
set -euo pipefail
VERSION=$1; shift
while [ $# -gt 0 ]; do case "$1" in
  --identity) IDENTITY=$2; shift 2 ;; --notary-key) KEY=$2; shift 2 ;; --notary-key-id) KEY_ID=$2; shift 2 ;; --notary-issuer) ISSUER=$2; shift 2 ;;
  *) echo "unknown option $1" >&2; exit 1 ;; esac; done
HERE=$(cd "$(dirname "$0")/.." && pwd); REPO=$(cd "$HERE/../.." && pwd)
ENTITLEMENTS="$REPO/Config/macOS/Hosts.entitlements"   # JIT for Node and Java, unsigned memory, outside libraries
GH_REPO=jo32/tvbox-silicon; TAG="cli-v$VERSION"; WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
NOTARY=(--key "$KEY" --key-id "$KEY_ID" --issuer "$ISSUER")
export COPYFILE_DISABLE=1   # no ._ AppleDouble files in the tarballs
sign() { codesign --force --timestamp --options runtime --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$1"; }

cd "$WORK"
gh release download "$TAG" --repo "$GH_REPO" --pattern "yingxia-$VERSION-macos-*.tar.gz" --pattern SHA256SUMS.txt
for archive in yingxia-"$VERSION"-macos-*.tar.gz; do
  name=${archive%.tar.gz}
  grep -q " $archive\$" SHA256SUMS.txt && (shasum -a 256 -c <(grep " $archive\$" SHA256SUMS.txt))
  rm -rf "$name"; tar -xzf "$archive"

  # Native libraries packed inside jars (JNA, unidbg, keystone, demumble) count too: Apple looks inside the jars.
  # Same approach as scripts/package-mac-release.sh for the app.
  jartmp=$(mktemp -d)
  while IFS= read -r -d '' jar; do
    entries=$(unzip -Z1 "$jar" | grep -E '\.(dylib|jnilib)$' || true)
    [ -n "$entries" ] || continue
    jar_abs=$(cd "$(dirname "$jar")" && pwd)/$(basename "$jar")
    rm -rf "${jartmp:?}"/*
    while IFS= read -r entry; do
      unzip -q -o "$jar" "$entry" -d "$jartmp"
      file -b "$jartmp/$entry" | grep -q '^Mach-O' || continue
      sign "$jartmp/$entry"
      (cd "$jartmp" && zip -q "$jar_abs" "$entry")
    done <<< "$entries"
  done < <(find "$name" -name '*.jar' -print0)
  rm -rf "$jartmp"

  # Inside out: every Mach-O (dylibs, .so, executables), each with hardened runtime and a secure timestamp.
  while IFS= read -r -d '' file; do
    if file -b "$file" | grep -q 'Mach-O'; then sign "$file"; fi
  done < <(find "$name" -type f -print0)

  # notarytool exits 0 even when Apple rejects the upload, so read the status and stop on anything but Accepted.
  ditto -c -k --keepParent "$name" "$name-notarize.zip"
  xcrun notarytool submit "$name-notarize.zip" "${NOTARY[@]}" --wait --timeout 45m --output-format json > "$name-notary.json"
  rm "$name-notarize.zip"
  status=$(plutil -extract status raw "$name-notary.json" 2>/dev/null || echo unknown)
  id=$(plutil -extract id raw "$name-notary.json" 2>/dev/null || echo "?")
  echo "$archive: notarization $status ($id)"
  if [ "$status" != Accepted ]; then
    xcrun notarytool log "$id" "${NOTARY[@]}" || true
    echo "Apple did not accept $archive; the release is unchanged." >&2; exit 1
  fi

  tar -czf "$archive" "$name"
  codesign --verify --strict "$name/runtime/node/bin/node" "$name/bin/yx-tvscript" "$name/runtime/jre/bin/java"
  "$name/yingxia" --version
done

# Replace the macOS archives and their checksums; Linux and Windows lines stay as they are.
grep -v -- '-macos-' SHA256SUMS.txt > SHA256SUMS.new
shasum -a 256 yingxia-"$VERSION"-macos-*.tar.gz >> SHA256SUMS.new
sort -k2 SHA256SUMS.new > SHA256SUMS.txt

# Upload each file under a temporary name (retrying, since big uploads sometimes time out), then delete the old asset
# and rename the new one, so the release is never missing a file for more than a moment.
RELEASE_ID=$(gh api "repos/$GH_REPO/releases/tags/$TAG" -q .id)
replace() {
  local file=$1 staged="$1.new" try old new
  cp "$file" "$staged"
  for try in 1 2 3 4 5; do
    gh api "repos/$GH_REPO/releases/$RELEASE_ID/assets" --paginate -q ".[] | select(.name==\"$staged\") | .id" | while read -r old; do
      gh api -X DELETE "repos/$GH_REPO/releases/assets/$old"; done
    gh release upload "$TAG" --repo "$GH_REPO" "$staged" && break
    [ "$try" = 5 ] && { echo "could not upload $file" >&2; return 1; }
    echo "upload of $file failed, retrying ($try)"; sleep 15
  done
  new=$(gh api "repos/$GH_REPO/releases/$RELEASE_ID/assets" --paginate -q ".[] | select(.name==\"$staged\") | .id")
  old=$(gh api "repos/$GH_REPO/releases/$RELEASE_ID/assets" --paginate -q ".[] | select(.name==\"$file\") | .id")
  [ -n "$old" ] && gh api -X DELETE "repos/$GH_REPO/releases/assets/$old"
  gh api -X PATCH "repos/$GH_REPO/releases/assets/$new" -f name="$file" -q .name
}
for archive in yingxia-"$VERSION"-macos-*.tar.gz; do replace "$archive"; done
replace SHA256SUMS.txt
echo "Signed and notarized macOS bundles uploaded to $TAG"
