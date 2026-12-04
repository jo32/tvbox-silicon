#!/bin/sh
# Installs the Yingxia CLI on macOS or Linux from GitHub Releases:
#   curl -fsSL https://raw.githubusercontent.com/jo32/tvbox-silicon/main/Tools/yingxia-cli/install.sh | sh
# YINGXIA_VERSION=0.1.0 picks a version; YINGXIA_INSTALL=<folder> changes ~/.yingxia; YINGXIA_NO_MODIFY_PATH=1 leaves
# your shell profile alone.
set -eu
REPO=jo32/tvbox-silicon
ROOT=${YINGXIA_INSTALL:-$HOME/.yingxia}
case "$(uname -s)" in Darwin) OS=macos ;; Linux) OS=linux ;; *) echo "Use install.ps1 on Windows." >&2; exit 1 ;; esac
case "$(uname -m)" in arm64|aarch64) ARCH=arm64 ;; x86_64|amd64) ARCH=x64 ;; *) echo "Unsupported CPU $(uname -m)" >&2; exit 1 ;; esac
fetch() { curl -fsSL --retry 3 "$@"; }
DOWNLOADS="https://github.com/$REPO/releases/download"
# The newest version, if possible without GitHub's API (60 calls an hour per address, shared by everyone behind it):
# the version on main, once its release is out. Between a version bump on main and its release, the API decides.
latest() {
  v=$(curl -fsSL "https://raw.githubusercontent.com/$REPO/main/Tools/yingxia-cli/package.json" 2>/dev/null | sed -n 's/^ *"version": *"\([0-9][0-9.]*\)".*/\1/p' | head -1)
  if [ -n "$v" ] && curl -fsIL -o /dev/null "$DOWNLOADS/cli-v$v/SHA256SUMS.txt" 2>/dev/null; then echo "$v"; return; fi
  fetch "https://api.github.com/repos/$REPO/releases?per_page=100" | sed -n 's/.*"tag_name": *"cli-v\([0-9][0-9.]*\)".*/\1/p' | head -1
}
VERSION=${YINGXIA_VERSION:-}
if [ -z "$VERSION" ]; then
  VERSION=$(latest || true)
  [ -n "$VERSION" ] || { echo "Could not find a Yingxia CLI release. Try again later, or set YINGXIA_VERSION." >&2; exit 1; }
fi
NAME="yingxia-$VERSION-$OS-$ARCH.tar.gz"
BASE="$DOWNLOADS/cli-v$VERSION"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
echo "Downloading Yingxia CLI $VERSION for $OS-$ARCH"
fetch -o "$TMP/$NAME" "$BASE/$NAME"
fetch -o "$TMP/SHA256SUMS.txt" "$BASE/SHA256SUMS.txt"
EXPECTED=$(grep " $NAME\$" "$TMP/SHA256SUMS.txt" | cut -d' ' -f1)
if command -v sha256sum >/dev/null; then ACTUAL=$(sha256sum "$TMP/$NAME" | cut -d' ' -f1); else ACTUAL=$(shasum -a 256 "$TMP/$NAME" | cut -d' ' -f1); fi
[ -n "$EXPECTED" ] && [ "$EXPECTED" = "$ACTUAL" ] || { echo "Checksum mismatch for $NAME" >&2; exit 1; }
TARGET="$ROOT/versions/$VERSION"
rm -rf "$TARGET"; mkdir -p "$TARGET" "$ROOT/bin"
tar -xzf "$TMP/$NAME" -C "$TARGET" --strip-components=1
printf '#!/bin/sh\nexec "%s/yingxia" "$@"\n' "$TARGET" > "$ROOT/bin/yingxia"
chmod +x "$ROOT/bin/yingxia"
for old in "$ROOT"/versions/*; do [ "$old" = "$TARGET" ] || rm -rf "$old"; done
"$ROOT/bin/yingxia" --version >/dev/null
echo "Installed yingxia $VERSION in $ROOT"
case ":$PATH:" in *":$ROOT/bin:"*) ;; *)
  LINE="export PATH=\"$ROOT/bin:\$PATH\""
  if [ -z "${YINGXIA_NO_MODIFY_PATH:-}" ]; then
    for RC in "$HOME/.zshrc" "$HOME/.bashrc" "$HOME/.profile"; do
      case "$RC" in *zshrc) [ -n "${ZSH_VERSION:-}" ] || [ "$(basename "${SHELL:-}")" = zsh ] || continue ;; *bashrc) [ "$(basename "${SHELL:-}")" = bash ] || continue ;; esac
      grep -qs "$ROOT/bin" "$RC" || printf '\n# Yingxia CLI\n%s\n' "$LINE" >> "$RC"
      echo "Added $ROOT/bin to PATH in $RC (open a new terminal)"; break
    done
  else echo "Add this to your shell profile: $LINE"; fi ;;
esac
echo "Try: yingxia init my-site && yingxia check my-site/tvbox.json --device iphone"
