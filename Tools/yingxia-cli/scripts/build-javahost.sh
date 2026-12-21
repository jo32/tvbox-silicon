#!/usr/bin/env bash
# host.jar and its libraries, as Scripts/build-java-host.sh makes them (platform-independent; the jre is per bundle).
#   Tools/yingxia-cli/scripts/build-javahost.sh <out-dir>     needs a JDK 17+ and Maven
set -euo pipefail
REPO=$(cd "$(dirname "$0")/../../.." && pwd)
OUT=$1; mkdir -p "$OUT/lib"; OUT=$(cd "$OUT" && pwd)
cd "$REPO"
rm -rf Runtime/JavaHost/target/lib
MAVEN=${MAVEN_BIN:-$(command -v mvn || echo "$REPO/build/tools/apache-maven-3.9.9/bin/mvn")}
"$MAVEN" -q -f Runtime/JavaHost/pom.xml package org.apache.maven.plugins:maven-dependency-plugin:3.7.1:copy-dependencies -DoutputDirectory=target/lib
SARDINE="$OUT/sardine-android-0.9.aar"; SARDINE_SHA256=6501973e47061e5de4a24d222fb1b459dd26ad3e02631afa06ecda45b7fd2dde
curl -fsSL -o "$SARDINE" https://jitpack.io/com/github/thegrizzlylabs/sardine-android/0.9/sardine-android-0.9.aar
[ "$( (command -v sha256sum >/dev/null && sha256sum "$SARDINE" || shasum -a 256 "$SARDINE") | cut -d' ' -f1)" = "$SARDINE_SHA256" ] || { echo "sardine checksum mismatch" >&2; exit 1; }
unzip -p "$SARDINE" classes.jar > Runtime/JavaHost/target/lib/sardine-android-0.9.jar
rm -f "$SARDINE"
cp Runtime/JavaHost/target/local-jar-host-0.1.0.jar "$OUT/host.jar"
cp Runtime/JavaHost/target/lib/*.jar "$OUT/lib/"
echo "host.jar + $(ls "$OUT/lib" | wc -l | tr -d ' ') libraries in $OUT"
