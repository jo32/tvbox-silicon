#!/bin/bash
# Checks AetherEngine's frameworks in a built app (Docs/aether-engine.md):
#   Scripts/check-aether-frameworks.sh <app>
# With AETHER=0 the app must have none of them. Otherwise it must have every framework project.yml embeds, each with
# its binary; in an iPhone/iPad or Apple TV app, for the same platform as the app and none declaring a newer system
# than the app (App Store processing refuses that, ITMS-90208). Either way every framework binary the app embeds goes
# through Scripts/check-weak-imports.sh, with one exemption: YXAether may import Foundation's back-deployed Date <=/>=
# (upstream AetherEngine code; the import is NULL only on early OS 27.2 betas; 1.8.53 shipped with this exemption,
# Docs/aether-engine.md). Run by verify.sh, testflight-upload.sh and package-mac-release.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:?usage: Scripts/check-aether-frameworks.sh <app>}
fail() { echo "check-aether-frameworks: $(basename "$app"): $*" >&2; exit 1; }
[ -d "$app" ] || fail "no app at $app"

# Every framework the app embeds, its binary through check-weak-imports.sh.
weak_imports() {
  local folder=$app/Frameworks framework name binary checked=0
  [ -d "$app/Contents" ] && folder=$app/Contents/Frameworks
  [ -d "$folder" ] || return 0
  for framework in "$folder"/*.framework; do
    [ -d "$framework" ] || continue
    name=$(basename "$framework" .framework)
    binary=$framework/$name
    [ -f "$binary" ] || binary=$framework/Versions/A/$name
    [ -f "$binary" ] || continue
    if [ "$name" = YXAether ]; then
      ALLOW_BACKDEPLOYED_DATE=1 Scripts/check-weak-imports.sh "$binary" 2>/dev/null || fail "$name.framework fails check-weak-imports.sh"
    else
      Scripts/check-weak-imports.sh "$binary" || fail "$name.framework fails check-weak-imports.sh"
    fi
    checked=$((checked + 1))
  done
  echo "weak imports: $checked embedded frameworks checked (YXAether's Date <=/>= allowed)"
}
weak_imports

if [ "${AETHER:-1}" = 0 ]; then
  found=$(find "$app" \( -name 'Aether*' -o -name 'YXAether*' \) -prune -print)
  [ -z "$found" ] || fail "built with AETHER=0 but has AetherEngine in it (a stale build folder?):"$'\n'"$found"
  echo "AetherEngine: none in $(basename "$app") (AETHER=0)"
  exit 0
fi

names=$(sed -n 's#^ *- framework: Vendor/Aether/Frameworks/\(.*\)\.xcframework$#\1#p' project.yml)
[ -n "$names" ] || fail "project.yml names no AetherEngine frameworks"
# The newest of the minos values vtool prints for a binary (one per architecture), and its platforms.
minos() { xcrun vtool -show-build "$1" | awk '$1 == "minos" { print $2 }' | sort -V | tail -1; }
platforms() { xcrun vtool -show-build "$1" | awk '$1 == "platform" { print $2 }' | sort -u | tr '\n' ' '; }
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }

if [ -d "$app/Contents" ]; then
  folder=$app/Contents/Frameworks; mac=1
else
  folder=$app/Frameworks; mac=0
  appmin=$(plutil -extract MinimumOSVersion raw "$app/Info.plist")
  appbin=$app/$(plutil -extract CFBundleExecutable raw "$app/Info.plist")
  appplatforms=$(platforms "$appbin")
fi
count=0
for name in $names; do
  framework=$folder/$name.framework
  [ -d "$framework" ] || fail "$name.framework is missing"
  plist=$framework/Info.plist
  [ "$mac" = 1 ] && plist=$framework/Resources/Info.plist
  [ -f "$plist" ] || fail "$name.framework has no Info.plist (an empty AETHER=0 stand-in?)"
  binary=$framework/$(plutil -extract CFBundleExecutable raw "$plist")
  [ -s "$binary" ] || fail "$name.framework has no binary"
  if [ "$mac" = 0 ]; then
    declared=$(plutil -extract MinimumOSVersion raw "$plist" 2>/dev/null) || fail "$name.framework has no MinimumOSVersion"
    newer "$declared" "$appmin" && fail "$name.framework declares MinimumOSVersion $declared, newer than the app's $appmin (ITMS-90208)"
    needed=$(minos "$binary")
    [ -n "$needed" ] && newer "$needed" "$appmin" && fail "$name.framework's binary needs $needed, newer than the app's $appmin"
    [ "$(platforms "$binary")" = "$appplatforms" ] || fail "$name.framework is built for $(platforms "$binary"), the app for $appplatforms"
  fi
  count=$((count + 1))
done
# AetherEngine's resource bundle, inside YXAether: its `Bundle.module` traps without it, and it plays the silent clip
# in it for every E-AC-3 Atmos title (#7125).
resources=$folder/YXAether.framework/AetherEngine_AetherEngine.bundle
[ "$mac" = 1 ] && resources=$folder/YXAether.framework/Resources/AetherEngine_AetherEngine.bundle/Contents/Resources
[ -s "$resources/silent-atmos.mp4" ] || fail "YXAether.framework has no AetherEngine_AetherEngine.bundle with silent-atmos.mp4 (Scripts/build-apple-aether.sh)"
if [ "$mac" = 0 ]; then
  declared=$(plutil -extract MinimumOSVersion raw "$resources/Info.plist" 2>/dev/null || echo "$appmin")
  newer "$declared" "$appmin" && fail "AetherEngine_AetherEngine.bundle declares MinimumOSVersion $declared, newer than the app's $appmin (ITMS-90208)"
fi
echo "AetherEngine: $count frameworks in $(basename "$app")${appmin:+, none newer than $appmin}"
