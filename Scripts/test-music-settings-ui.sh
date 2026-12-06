#!/bin/bash
# Exercise the production address row and nested editor in a separate QA bundle.
# Usage: bash Scripts/test-music-settings-ui.sh <macOS|iOS|tvOS> [simulator UUID]
set -euo pipefail
cd "$(dirname "$0")/.."
PLATFORM="${1:?Expected macOS, iOS or tvOS}"
OUT="build/MusicSettingsUI-$PLATFORM"
case "$PLATFORM" in
  macOS) DESTINATION='platform=macOS' ;;
  iOS|tvOS)
    mkdir -p "$OUT"
    # Let the fixture start while the simulator performs its first boot.
    python3 -u Scripts/qa-server.py --port 8776 > "$OUT/server.log" 2>&1 &
    QA_SERVER_PID=$!
    trap 'kill "$QA_SERVER_PID" 2>/dev/null || true' EXIT
    SIMULATOR_ID="${2:-}"
    if [[ -z "$SIMULATOR_ID" ]]; then
      mkdir -p "$OUT"
      xcrun simctl list devices available --json > "$OUT/devices.json"
      SIMULATOR_ID="$(python3 - "$PLATFORM" "$OUT/devices.json" <<'PY'
import json, sys
platform, path = sys.argv[1:]
with open(path) as file:
    runtimes = json.load(file)["devices"]
candidates = [(runtime, device) for runtime, devices in runtimes.items()
              if f".SimRuntime.{platform}-" in runtime
              for device in devices if device.get("isAvailable")]
candidates.sort(key=lambda pair: (pair[0], "iPhone" in pair[1]["name"]), reverse=True)
if not candidates:
    raise SystemExit(f"No available {platform} simulator")
print(candidates[0][1]["udid"])
PY
)"
    fi
    xcrun simctl boot "$SIMULATOR_ID" 2>/dev/null || true
    xcrun simctl bootstatus "$SIMULATOR_ID" -b
    DESTINATION="platform=$PLATFORM Simulator,id=$SIMULATOR_ID"
    ;;
  *) echo "Unknown platform: $PLATFORM" >&2; exit 1 ;;
esac
mkdir -p "$OUT"
if [[ "$PLATFORM" != macOS ]]; then
  # Cold runners need more than ten seconds to initialize Python and the fixture.
  # Require an actual response; the server's startup banner is not a readiness signal.
  if ! curl --noproxy '*' --fail --silent --show-error --connect-timeout 2 --max-time 5 \
    --retry 60 --retry-delay 2 --retry-max-time 120 --retry-connrefused \
    http://127.0.0.1:8776/empty-config.json > /dev/null; then
    cat "$OUT/server.log" >&2
    ps -p "$QA_SERVER_PID" -o pid,etime,state,command >&2 || true
    exit 1
  fi
  kill -0 "$QA_SERVER_PID"
fi
printf '%s\n' "$DESTINATION" > "$OUT/destination.txt"
cat > "$OUT/RuntimeUnavailable.c" <<'C'
#include <string.h>
char *TVAppleRuntimeRequest(const char *resources, const char *request) {
    return strdup("{\"error\":\"JAR runtime excluded from isolated settings UI tests\"}");
}
char *TVPythonRequest(const char *resources, const char *request) {
    return strdup("{\"error\":\"Python runtime excluded from isolated settings UI tests\"}");
}
C
python3 - "$PLATFORM" "$OUT/project.yml" <<'PY'
import json, sys
platform, output = sys.argv[1:]
sources = [{"path": "../../App"}, {"path": "RuntimeUnavailable.c"}]
dependencies = [{"package": "TVCore"}]
packages = {"TVCore": {"path": "../../Packages/TVCore"}}
settings = {
    "SWIFT_VERSION": "6.0",
    "OTHER_SWIFT_FLAGS": "$(inherited) -Xfrontend -disable-dynamic-actor-isolation",
    "PRODUCT_BUNDLE_IDENTIFIER": "com.tvbox.yingxia.qa.music-settings",
    "ENABLE_DEBUG_DYLIB": False,
    "GENERATE_INFOPLIST_FILE": True,
    "ASSETCATALOG_COMPILER_APPICON_NAME": "",
}
properties = {"CFBundleDisplayName": "Music Settings UI QA", "UILaunchScreen": {},
              "NSAppTransportSecurity": {"NSAllowsArbitraryLoads": True}}
if platform != "tvOS":
    sources += [{"path": "../../Widgets/Shared"}, {"path": "../../Widgets/Resources"}]
    dependencies += [{"package": "TVCore", "product": "WidgetData"}]
if platform == "macOS":
    packages.update({"Sparkle": {"url": "https://github.com/sparkle-project/Sparkle", "exactVersion": "2.10.0"},
                     "ColorfulX": {"url": "https://github.com/Lakr233/ColorfulX", "exactVersion": "6.2.1"}})
    dependencies += [{"package": "Sparkle"}, {"package": "ColorfulX"}]
else:
    settings["TARGETED_DEVICE_FAMILY"] = "1,2" if platform == "iOS" else "3"
    properties["UISupportedInterfaceOrientations"] = ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]
app = {"type": "application", "platform": platform, "sources": sources,
       "dependencies": dependencies, "settings": settings,
       "info": {"path": "Info.plist", "properties": properties}}
project = {
    "name": "MusicSettingsUI",
    "options": {"deploymentTarget": {platform: "15.0" if platform == "macOS" else "17.0"}},
    "packages": packages,
    "targets": {
        "MusicSettingsUI": app,
        "MusicSettingsUITests": {
            "type": "bundle.ui-testing", "platform": platform,
            "sources": [{"path": "../../UITests/MusicSettingsUITests.swift"}],
            "dependencies": [{"target": "MusicSettingsUI"}],
            "settings": {"SWIFT_VERSION": "6.0", "GENERATE_INFOPLIST_FILE": True,
                         "PRODUCT_BUNDLE_IDENTIFIER": "com.tvbox.yingxia.qa.music-settings-tests"},
        },
    },
    "schemes": {"MusicSettingsAcceptance": {
        "build": {"targets": {"MusicSettingsUI": "all", "MusicSettingsUITests": ["test"]}},
        "test": {"targets": ["MusicSettingsUITests"]},
    }},
}
with open(output, "w") as file:
    json.dump(project, file, indent=2)
PY
xcodegen generate --spec "$OUT/project.yml"
SIGNING=(CODE_SIGNING_ALLOWED=NO)
if [[ "$PLATFORM" == macOS ]]; then
  SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO)
  # The isolated settings bundle does not need the production LAN receivers.
  defaults write com.tvbox.yingxia.qa.music-settings playOnReceives -bool false
  defaults write com.tvbox.yingxia.qa.music-settings bilibiliCastEnabled -bool false
fi
xcodebuild -jobs "${JOBS:-2}" -project "$OUT/MusicSettingsUI.xcodeproj" -scheme MusicSettingsAcceptance -destination "$DESTINATION" -derivedDataPath "$OUT/DerivedData" -resultBundlePath "$OUT/Results.xcresult" -parallel-testing-enabled NO -test-timeouts-enabled YES -default-test-execution-time-allowance 360 -maximum-test-execution-time-allowance 360 "${SIGNING[@]}" -collect-test-diagnostics never test
