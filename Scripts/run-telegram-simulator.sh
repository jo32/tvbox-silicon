#!/bin/bash
# Reuses test-library-ui.sh's isolated simulator target and production media recipes.
# This QA bundle excludes JAR/Python runtimes; never archive or install it on a device.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcodebuild -version >/dev/null
xcrun --sdk iphonesimulator --show-sdk-path >/dev/null
xcrun simctl list devices available
SIMULATOR_ID="${1:?Pass an available iPhone/iPad simulator UUID from the list above}"
OUT=build/TelegramSimulator
mkdir -p "$OUT"
# Refresh tracking refs before builds as required by AGENTS.md; never rebase a dirty tree silently.
git fetch origin
if ! git merge-base --is-ancestor origin/main HEAD; then
  echo 'Bring this development branch up to date with origin/main before building.' >&2
  exit 1
fi
python3 Scripts/configure-telegram-native.py
TVBOX_APPLE_PLATFORM=ios-simulator bash Scripts/build-apple-ffmpeg.sh
TVBOX_APPLE_PLATFORM=ios-simulator bash Scripts/build-apple-libass.sh
python3 - <<'PY'
from pathlib import Path
original = Path('Scripts/test-library-ui.sh').read_text()
spec = original.split("<<'YAML'\n", 1)[1].split('\nYAML', 1)[0]
spec = spec.split('  LibraryUITests:\n', 1)[0]
spec = spec.replace('LibraryUI', 'TelegramSimulator').replace('com.tvbox.yingxia.qa.library', 'com.tvbox.yingxia.qa.telegram')
spec = spec.replace('        CFBundleDisplayName: Playback UI QA', '        CFBundleDisplayName: Yingxia Telegram QA\n        YingxiaTelegramAPIID: $(TELEGRAM_API_ID)\n        YingxiaTelegramAPIHash: $(TELEGRAM_API_HASH)')
spec = spec.replace('    type: application', '    configFiles:\n      Debug: ../../Config/Telegram.xcconfig\n      Release: ../../Config/Telegram.xcconfig\n    type: application', 1)
spec = spec.replace("      SWIFT_VERSION: '6.0'", "      SWIFT_VERSION: '6.0'\n      SUPPORTED_PLATFORMS: iphonesimulator", 1)
spec += '\nschemes:\n  TelegramSimulator:\n    build:\n      targets:\n        TelegramSimulator: all\n'
out = Path('build/TelegramSimulator')
(out/'project.yml').write_text(spec)
stub = original.split("<<'C'\n",1)[1].split('\nC\n',1)[0]
(out/'RuntimeUnavailable.c').write_text(stub+'\n')
PY
XCODEGEN="${XCODEGEN_BIN:-xcodegen}"
"$XCODEGEN" generate --spec "$OUT/project.yml"
xcodebuild -project "$OUT/TelegramSimulator.xcodeproj" -scheme TelegramSimulator \
  -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -derivedDataPath "$OUT/DerivedData" \
  CODE_SIGNING_ALLOWED=NO build > "$OUT/build.log" 2>&1 || { tail -70 "$OUT/build.log"; exit 1; }
if ! xcrun simctl list devices booted | grep -Fq "$SIMULATOR_ID"; then xcrun simctl boot "$SIMULATOR_ID"; fi
xcrun simctl bootstatus "$SIMULATOR_ID" -b
xcrun simctl terminate "$SIMULATOR_ID" com.tvbox.yingxia.qa.telegram >/dev/null 2>&1 || true
xcrun simctl install "$SIMULATOR_ID" "$OUT/DerivedData/Build/Products/Debug-iphonesimulator/TelegramSimulator.app"
xcrun simctl launch "$SIMULATOR_ID" com.tvbox.yingxia.qa.telegram
echo 'Yingxia Telegram QA launched. This simulator-only bundle excludes JAR/Python plugins.'
