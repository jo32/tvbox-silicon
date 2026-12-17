#!/usr/bin/env bash
# Builds one Yingxia CLI bundle: the CLI, the app's hosts from this checkout, and pinned standalone runtimes.
#   Tools/yingxia-cli/scripts/package.sh <macos|linux|windows> <arm64|x64> <javahost-dir> <out-dir>
# <javahost-dir> holds host.jar and lib/ (scripts/build-javahost.sh). Needs: curl, tar, uv, a JDK 21 in JAVA_HOME
# for the target architecture (jlink), and a C compiler (zig on Windows). Runs on GitHub Actions and on a Mac.
set -euo pipefail
OS=$1 ARCH=$2 JAVAHOST=$(cd "$3" && pwd) OUT=$4
HERE=$(cd "$(dirname "$0")/.." && pwd)
REPO=$(cd "$HERE/../.." && pwd)
VERSION=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$HERE/package.json" | head -1)
NODE_VERSION=v26.13.0
PYTHON_VERSION=3.12
NAME="yingxia-$VERSION-$OS-$ARCH"
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
STAGE="$OUT/stage/$NAME"
WORK="$OUT/work-$OS-$ARCH"
rm -rf "$STAGE" "$WORK"; mkdir -p "$STAGE"/{runtime,hosts,bin,LICENSES} "$WORK"
EXE=""; [ "$OS" = windows ] && EXE=.exe

echo "== Node $NODE_VERSION"
case "$OS" in macos) NOS=darwin; NEXT=tar.gz ;; linux) NOS=linux; NEXT=tar.xz ;; windows) NOS=win; NEXT=zip ;; esac
NODE_NAME="node-$NODE_VERSION-$NOS-$ARCH"
curl -fsSL --retry 3 -o "$WORK/SHASUMS256.txt" "https://nodejs.org/dist/$NODE_VERSION/SHASUMS256.txt"
curl -fsSL --retry 3 -o "$WORK/$NODE_NAME.$NEXT" "https://nodejs.org/dist/$NODE_VERSION/$NODE_NAME.$NEXT"
EXPECTED=$(grep " $NODE_NAME.$NEXT\$" "$WORK/SHASUMS256.txt" | cut -d' ' -f1)
ACTUAL=$( (command -v sha256sum >/dev/null && sha256sum "$WORK/$NODE_NAME.$NEXT" || shasum -a 256 "$WORK/$NODE_NAME.$NEXT") | cut -d' ' -f1)
[ -n "$EXPECTED" ] && [ "$EXPECTED" = "$ACTUAL" ] || { echo "Node checksum mismatch" >&2; exit 1; }
# Git Bash on the Windows runners no longer has unzip (12-11); 7z is there (it packs the archive below).
if [ "$NEXT" = zip ]; then (cd "$WORK" && if command -v unzip >/dev/null; then unzip -q "$NODE_NAME.zip"; else 7z x -y -bd "$NODE_NAME.zip" >/dev/null; fi); else tar -xf "$WORK/$NODE_NAME.$NEXT" -C "$WORK"; fi
mkdir -p "$STAGE/runtime/node"
if [ "$OS" = windows ]; then cp "$WORK/$NODE_NAME/node.exe" "$STAGE/runtime/node/"
else mkdir -p "$STAGE/runtime/node/bin"; cp "$WORK/$NODE_NAME/bin/node" "$STAGE/runtime/node/bin/"; fi
cp "$WORK/$NODE_NAME/LICENSE" "$STAGE/LICENSES/node.txt"

echo "== Python $PYTHON_VERSION"
case "$OS-$ARCH" in
  macos-arm64) PYREQ=cpython-$PYTHON_VERSION-macos-aarch64-none; PYPLAT=aarch64-apple-darwin ;;
  macos-x64) PYREQ=cpython-$PYTHON_VERSION-macos-x86_64-none; PYPLAT=x86_64-apple-darwin ;;
  linux-arm64) PYREQ=cpython-$PYTHON_VERSION-linux-aarch64-gnu; PYPLAT=aarch64-unknown-linux-gnu ;;
  linux-x64) PYREQ=cpython-$PYTHON_VERSION-linux-x86_64-gnu; PYPLAT=x86_64-unknown-linux-gnu ;;
  windows-x64) PYREQ=cpython-$PYTHON_VERSION-windows-x86_64-none; PYPLAT=x86_64-pc-windows-msvc ;;
esac
uv python install --managed-python "$PYREQ" >/dev/null
PYBIN=$(uv python find --managed-python "$PYREQ")
[ "$OS" = windows ] && PYBIN=$(cygpath -u "$PYBIN")
if [ "$OS" = windows ]; then PREFIX=$(dirname "$PYBIN"); else PREFIX=$(dirname "$(dirname "$PYBIN")"); fi
mkdir -p "$STAGE/runtime/python"
tar -C "$PREFIX" --exclude='__pycache__' --exclude='include' --exclude='share' --exclude='tcl*' --exclude='tk*' \
  --exclude='test' --exclude='idlelib' --exclude='tkinter' --exclude='turtledemo' --exclude='ensurepip' --exclude='site-packages' \
  --exclude='config-*' --exclude='_tkinter*' -cf - . | tar -C "$STAGE/runtime/python" -xf -
[ -f "$PREFIX/LICENSE.txt" ] && cp "$PREFIX/LICENSE.txt" "$STAGE/LICENSES/python.txt" || cp "$PREFIX"/lib/python3*/LICENSE.txt "$STAGE/LICENSES/python.txt" 2>/dev/null || true
PY="$STAGE/runtime/python/bin/python3"; [ "$OS" = windows ] && PY="$STAGE/runtime/python/python.exe"
mkdir -p "$STAGE/hosts/python"
uv pip install --quiet --python-platform "$PYPLAT" --python-version "$PYTHON_VERSION" --target "$STAGE/hosts/python/site-packages" \
  --only-binary ':all:' -r "$REPO/Runtime/PythonHost/requirements.txt"
rm -rf "$STAGE/hosts/python/site-packages/bin"
cp "$REPO/Runtime/PythonHost/host.py" "$REPO/Runtime/PythonHost/cancellation.py" "$REPO/Runtime/sandbox/spider.sb" "$STAGE/hosts/python/"
cp -R "$REPO/Runtime/PythonHost/base" "$STAGE/hosts/python/"

echo "== Java runtime (jlink) and host.jar"
JDK="$JAVA_HOME"; [ "$OS" = windows ] && JDK=$(cygpath -u "$JAVA_HOME")
JLINK="$JDK/bin/jlink$EXE"
"$JLINK" --add-modules java.base,java.logging,java.xml,java.desktop,java.management,java.naming,jdk.unsupported,jdk.crypto.ec,jdk.zipfs,jdk.httpserver,jdk.charsets \
  --strip-debug --no-header-files --no-man-pages --output "$STAGE/runtime/jre"
mkdir -p "$STAGE/hosts/java"
cp "$JAVAHOST/host.jar" "$STAGE/hosts/java/"; cp -R "$JAVAHOST/lib" "$STAGE/hosts/java/"; cp "$REPO/Runtime/sandbox/spider.sb" "$STAGE/hosts/java/"
cp -R "$STAGE/runtime/jre/legal" "$STAGE/LICENSES/openjdk" 2>/dev/null || true

echo "== Script hosts"
mkdir -p "$STAGE/hosts/script/assets" "$STAGE/hosts/node" "$STAGE/hosts/quickjs"
cp "$REPO/Runtime/ScriptHost/host.mjs" "$REPO/Runtime/ScriptHost/LICENSE.assets" "$REPO/Runtime/sandbox/spider.sb" "$STAGE/hosts/script/"
cp -R "$REPO/Sources/TVCore/ScriptAssets/js" "$STAGE/hosts/script/assets/"
cp "$REPO"/Runtime/NodeHost/*.mjs "$STAGE/hosts/node/"
cp -R "$REPO/Sources/TVCore/ScriptAssets/js" "$REPO/Sources/TVCore/ScriptAssets/tvbox" "$REPO/Sources/TVCore/ScriptAssets/venera" "$STAGE/hosts/quickjs/"

echo "== QuickJS helper"
case "$OS-$ARCH" in
  windows-x64) sh "$HERE/native/build.sh" "$STAGE/bin/yx-tvscript.exe" x86_64-windows-gnu ;;
  macos-x64) CC="cc -arch x86_64 -mmacosx-version-min=11.0" sh "$HERE/native/build.sh" "$STAGE/bin/yx-tvscript" ;;
  macos-arm64) CC="cc -arch arm64 -mmacosx-version-min=11.0" sh "$HERE/native/build.sh" "$STAGE/bin/yx-tvscript" ;;
  *) sh "$HERE/native/build.sh" "$STAGE/bin/yx-tvscript" ;;
esac

echo "== CLI"
mkdir -p "$STAGE/cli"
cp -R "$HERE/bin" "$HERE/src" "$HERE/templates" "$HERE/package.json" "$HERE/README.md" "$STAGE/cli/"
cp "$REPO/LICENSE" "$STAGE/LICENSES/yingxia-GPL-3.0.txt"
cp "$REPO/Docs/THIRD_PARTY_NOTICES.md" "$STAGE/LICENSES/"
if [ "$OS" = windows ]; then
  printf '@echo off\r\nsetlocal\r\n"%%~dp0runtime\\node\\node.exe" "%%~dp0cli\\bin\\yingxia.mjs" %%*\r\n' > "$STAGE/yingxia.cmd"
else
  cat > "$STAGE/yingxia" <<'SH'
#!/bin/sh
# Yingxia CLI launcher: the bundled Node runs the CLI; nothing on the system is needed.
HERE=$(cd "$(dirname "$(readlink "$0" 2>/dev/null || echo "$0")")" && pwd)
exec "$HERE/runtime/node/bin/node" "$HERE/cli/bin/yingxia.mjs" "$@"
SH
  chmod +x "$STAGE/yingxia"
fi
APP=$(sed -n "s/.*MARKETING_VERSION: *'\{0,1\}\([0-9.]*\).*/\1/p" "$REPO/project.yml" | head -1)
COMMIT=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unknown)
printf '{"version":"%s","platform":"%s-%s","app":"%s","commit":"%s","built":"%s","node":"%s","python":"%s"}\n' \
  "$VERSION" "$OS" "$ARCH" "$APP" "$COMMIT" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$NODE_VERSION" "$PYTHON_VERSION" > "$STAGE/manifest.json"

echo "== Archive"
mkdir -p "$OUT/dist"
if [ "$OS" = windows ]; then (cd "$OUT/stage" && 7z a -tzip -mx=9 -bd "$OUT/dist/$NAME.zip" "$NAME" >/dev/null)
else tar -C "$OUT/stage" -czf "$OUT/dist/$NAME.tar.gz" "$NAME"; fi
ls -la "$OUT/dist"
echo "$STAGE" > "$OUT/stage-path.txt"
