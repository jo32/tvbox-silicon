#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
JDK="${JAVA_HOME:-$(/usr/libexec/java_home -v 19)}"
mkdir -p build/host-tests
"$JDK/bin/javac" -cp 'build/JavaHost/host.jar:build/JavaHost/lib/*' -d build/host-tests Tests/Java/HostCompatibilityTest.java Tests/Java/PluginLoadingTest.java Tests/Java/CloudDriveBridgeTest.java Tests/Java/NativeLibrariesTest.java Tests/Java/PhiMemoryTest.java Tests/Java/LazyDexTest.java Tests/Java/HandlerLifetimeTest.java Tests/Java/PluginWindowsTest.java Tests/Java/PreparationProgressTest.java Tests/Java/ConversionResumeTest.java Tests/Java/ConvertAheadTest.java Tests/Java/RequestCancellationTest.java Tests/Java/RequestStopTest.java Tests/Java/FillArrayDataTest.java Tests/Java/LongStringTest.java Tests/Java/LongMethodTest.java Tests/Java/RefusedTypesTest.java Tests/Java/FieldConstantTest.java Tests/Java/SuperSelfCallTest.java Tests/Java/InterfaceDefaultMethodTest.java Tests/Java/PluginClassLookupTest.java Tests/Java/GuestLoadClass.java Tests/Java/SuperclassMergeTest.java Tests/Java/FongMiSdkTest.java Tests/Java/RuntimeUnloadTest.java Tests/Java/AddressSpaceTest.java Tests/Java/GuestFailuresTest.java Tests/Java/SignedArchiveTest.java Tests/Java/PluginLeftoversTest.java Tests/Java/PageDrawingTest.java Tests/Java/UnansweredCodeTest.java Tests/Java/PluginExitTest.java Tests/Java/LoopbackRepliesTest.java
"$JDK/bin/java" --add-opens java.base/java.lang=ALL-UNNAMED -Djava.io.tmpdir=/private/tmp -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' HostCompatibilityTest

"$JDK/bin/java" --add-opens java.base/java.lang=ALL-UNNAMED -Djava.io.tmpdir=/private/tmp -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PluginLoadingTest

"$JDK/bin/java" -Dsun.net.http.allowRestrictedHeaders=true -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' CloudDriveBridgeTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' NativeLibrariesTest

"$JDK/bin/java" -Xmx128m -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PhiMemoryTest

"$JDK/bin/java" -Xmx128m -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' LazyDexTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' FillArrayDataTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' LongStringTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' LongMethodTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' RefusedTypesTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' FieldConstantTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' SuperSelfCallTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' InterfaceDefaultMethodTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PluginClassLookupTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' SuperclassMergeTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' FongMiSdkTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' HandlerLifetimeTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PluginWindowsTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PreparationProgressTest

"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' ConversionResumeTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' ConvertAheadTest

"$JDK/bin/java" -Dtvbox.stuckGraceMillis=500 -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' RequestCancellationTest

"$JDK/bin/java" -XX:+UseSerialGC -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' RuntimeUnloadTest
"$JDK/bin/java" -Dtvbox.ownSignInPollMillis=50 -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' RequestStopTest
"$JDK/bin/java" --enable-native-access=ALL-UNNAMED -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' AddressSpaceTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' SignedArchiveTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' GuestFailuresTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PluginLeftoversTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PageDrawingTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' UnansweredCodeTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' PluginExitTest
"$JDK/bin/java" -cp 'build/host-tests:build/JavaHost/host.jar:build/JavaHost/lib/*' LoopbackRepliesTest
