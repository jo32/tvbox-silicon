#!/bin/bash
# Touches the iPhone player's UIKit controls in a simulator of its own, made here and deleted after.
# SIM=<udid> uses that throwaway simulator instead and keeps it; TEST=<name> runs one test, TIMES=<n> repeats it.
# LAYOUT=template runs the standard layout as a script (ScriptAssets/player/guide.md), for the same touches on it.
# Usage: Scripts/test-player-ui.sh <TVBox-iOS.app built for the simulator> [runtime, e.g. iOS-26-0] [device type, e.g. iPhone-17]
set -euo pipefail
cd "$(dirname "$0")/.."
APP="${1:?Usage: Scripts/test-player-ui.sh <TVBox-iOS.app> [runtime] [device type]}"
RUNTIME="${2:-iOS-26-0}" DEVICE="${3:-iPhone-17}"
OUT="$PWD/build/PlayerUI-$RUNTIME" PORT="${PORT:-8791}"
mkdir -p "$OUT/tests"
if lsof -tiTCP:$PORT -sTCP:LISTEN >/dev/null; then echo "Port $PORT is in use." >&2; exit 1; fi
[ -f "$OUT/clip.mp4" ] || ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=640x360:rate=10 -f lavfi -i anullsrc=r=44100:cl=stereo \
  -t 600 -c:v libx264 -preset ultrafast -g 10 -pix_fmt yuv420p -c:a aac -movflags +faststart "$OUT/clip.mp4"
# The live channels' clip (`-qaPage player-live`).
if [ ! -f "$OUT/hls/index.m3u8" ]; then
  mkdir -p "$OUT/hls"
  ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=640x360:rate=10 -f lavfi -i anullsrc=r=44100:cl=stereo -t 120 \
    -c:v libx264 -preset ultrafast -g 20 -pix_fmt yuv420p -c:a aac -hls_time 2 -hls_list_size 0 -hls_playlist_type vod "$OUT/hls/index.m3u8"
fi
python3 Scripts/qa-server.py --port $PORT --media "$OUT/clip.mp4" --hls "$OUT/hls" > "$OUT/server.log" 2>&1 &
SERVER=$!
KEEP="${SIM:-}"
[ -n "$KEEP" ] || SIM=$(xcrun simctl create "Player UI test" "com.apple.CoreSimulator.SimDeviceType.$DEVICE" "com.apple.CoreSimulator.SimRuntime.$RUNTIME")
finish() {
  kill "$SERVER" 2>/dev/null || true
  [ -n "$KEEP" ] || { xcrun simctl shutdown "$SIM" 2>/dev/null || true; xcrun simctl delete "$SIM" 2>/dev/null || true; }
}
trap finish EXIT
cp UITests/PlayerControlsUITests.swift "$OUT/tests/"
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
cat > "$OUT/project.yml" <<YAML
name: PlayerUI
options:
  deploymentTarget:
    iOS: '17.0'
targets:
  PlayerUITests:
    type: bundle.ui-testing
    platform: iOS
    sources: [tests]
    settings:
      SWIFT_VERSION: '6.0'
      PRODUCT_BUNDLE_IDENTIFIER: com.tvbox.yingxia.qa.player-tests
      GENERATE_INFOPLIST_FILE: YES
schemes:
  PlayerUITests:
    build:
      targets:
        PlayerUITests: [test]
    test:
      targets: [PlayerUITests]
      environmentVariables:
        PLAYER_APP: $BUNDLE
        PLAYER_PORT: "$PORT"
        PLAYER_LAYOUT: "${LAYOUT:-}"
YAML
xcodegen generate --spec "$OUT/project.yml" --project "$OUT" >/dev/null
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl install "$SIM" "$APP"
rm -rf "$OUT/result.xcresult"
xcodebuild -project "$OUT/PlayerUI.xcodeproj" -scheme PlayerUITests -destination "id=$SIM" -derivedDataPath "$OUT/DerivedData" \
  -resultBundlePath "$OUT/result.xcresult" ${TEST:+-only-testing:PlayerUITests/PlayerControlsUITests/$TEST} ${TIMES:+-test-iterations $TIMES} test 2>&1 | tee "$OUT/test.log" | grep -E "Test Case|error:|\*\* TEST"
