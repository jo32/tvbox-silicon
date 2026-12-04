#!/bin/sh
# Builds yx-tvscript from the app's own QuickJS sources (Vendor/QuickJS), with the app's defines (Package.swift).
#   native/build.sh <output> [target]     target: a zig target triple (cross build with `zig cc`), else the host cc
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
Q="$REPO/Vendor/QuickJS"
OUT=$1; TARGET=${2:-}
SOURCES="$Q/quickjs.c $Q/libregexp.c $Q/libunicode.c $Q/dtoa.c $Q/TVScript.c $HERE/tvscript-host.c"
FLAGS="-O2 -std=gnu11 -D_GNU_SOURCE -DQUICKJS_NG_BUILD -DNDEBUG -I$Q -I$Q/include -w"
mkdir -p "$(dirname "$OUT")"
if [ -n "$TARGET" ]; then
  case "$TARGET" in
    *windows*) zig cc -target "$TARGET" $FLAGS -include "$HERE/win-compat.h" -o "$OUT" $SOURCES -lm ;;
    *) zig cc -target "$TARGET" $FLAGS -o "$OUT" $SOURCES -lm -lpthread ;;
  esac
else
  ${CC:-cc} $FLAGS -o "$OUT" $SOURCES -lm -lpthread
fi
echo "built $OUT"
