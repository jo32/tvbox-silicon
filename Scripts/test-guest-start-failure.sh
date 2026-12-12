#!/bin/bash
# A plugin's native guest that cannot reserve its address space must fail that source, not end the app
# (crash groups 0faba4838c59, 5a7b2ed6b081, 0f3debf208c7). Uses the interpreter-only Unicorn that iOS and
# tvOS ship, built for the Mac (Scripts/build-apple-interpreter.sh macos), with the app's JNI patch, and
# Tests/Native/AddressSpaceShortage.c to act out a device that is out of address space.
# Usage: Scripts/test-guest-start-failure.sh   (APPLE_RUNTIME_WORK: build/apple-runtime of the checkout that has it)
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="${APPLE_RUNTIME_WORK:-$PWD/build/apple-runtime}"
JDK="${JAVA_HOME:-$(/usr/libexec/java_home -v 19)}"
OUT=build/host-tests/guest-start; mkdir -p "$OUT"
if [ ! -f "$WORK/unicorn-tci-macos/libunicorn.a" ]; then echo "Build the interpreter first: Scripts/build-apple-interpreter.sh macos" >&2; exit 1; fi
NATIVE="$WORK/unidbg/backend/unicorn2/src/main/native"
patch -s -o "$OUT/unicorn-jni.c" "$NATIVE/unicorn.c" Runtime/AppleRuntime/patches/unidbg-unicorn-jni.patch
clang -shared -O2 -I "$WORK/unicorn-tci/unicorn-engine-sys-tci/include" -I "$NATIVE" -I "$JDK/include" -I "$JDK/include/darwin" \
  "$OUT/unicorn-jni.c" "$WORK/unicorn-tci-macos/libunicorn.a" -o "$OUT/libunicorn-jni.dylib"
clang -shared -O2 Tests/Native/AddressSpaceShortage.c -o "$OUT/libaddress-space-shortage.dylib"
"$JDK/bin/javac" -cp 'build/JavaHost/host.jar:build/JavaHost/lib/*' -d "$OUT" Tests/Java/GuestStartFailureTest.java
run() {
  DYLD_INSERT_LIBRARIES="$PWD/$OUT/libaddress-space-shortage.dylib" "$JDK/bin/java" --enable-native-access=ALL-UNNAMED \
    -cp "$OUT:build/JavaHost/host.jar:build/JavaHost/lib/*" GuestStartFailureTest "$OUT/libunicorn-jni.dylib" "$1"
}
# Before the fix, a guest started without the check: the interpreter ends the process.
set +e; unchecked=$(run unchecked 2>&1); status=$?; set -e
echo "$unchecked" | grep -E 'ADDRESS_SPACE_SHORT|translator buffer|UNCHECKED' || true
if [ "$status" != 1 ] || ! echo "$unchecked" | grep -q 'Could not allocate dynamic translator buffer'; then
  echo "error: expected the unchecked guest to end the process with exit(1), got status $status" >&2; exit 1
fi
echo "unchecked guest: process exited with status 1 (what the app reported as a crash)"
run checked
