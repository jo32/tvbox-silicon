#!/bin/bash
# Uploads the iPhone/iPad and Apple TV apps to TestFlight and hands them to the public testers, and the same iPhone/iPad
# build to the two extra TestFlight apps, Yingxia Beta (com.jo32.yingxia.ios.beta) and Yingxia Pro (.ios.pro).
# Run from the repository root as part of every release, after the release build (same tree, same Java host):
#
#   Scripts/testflight-upload.sh <build> [--no-upload]
#
# <build> is the release's CURRENT_PROJECT_VERSION (e.g. 28); each upload needs a build number App Store
# Connect hasn't seen for that version. The version stays at TESTFLIGHT_VERSION (1.7.7) whatever the release
# is called: 1.7.7's first build passed Beta App Review, and later builds of an approved version usually
# reach external testers without another full review (Apple can still ask for one). A new version number
# means a full review again. The public links belong to the "Cloud Drive Browsing" groups, so they don't change.
#
# Builds with the APPSTORE flag (no software update, What's New, or extras before a subscription is added),
# signs with Apple Distribution and the "Yingxia iOS/tvOS App Store" profiles, uploads with altool, then runs
# Scripts/testflight-publish.py: wait for processing, copy What to Test, add to the group, submit for review.
# --no-upload stops after the export (to check the archives). Output: build/testflight/<version>-<build>/.
# Signs in iCloud key-value storage (Config/iCloud.entitlements, for iCloud sync) by default; the App IDs and the
# App Store profiles must have the iCloud capability, or the export fails. ICLOUD=0 builds without it.
# APPLE_SIGN_IN=1 also signs in Sign in with Apple (Settings › Account); the App IDs and profiles need that capability
# first. Without it the app still signs in with Telegram.
# Signs in SharePlay (Watch Together) by default: the App IDs and profiles have Group Activities since 12-29.
# GROUP_ACTIVITIES=0 builds without it: rooms work by link and code, and SharePlay is not offered.
# TF_PLATFORMS picks the apps, by default "iOS tvOS Beta Pro"; e.g. "tvOS" for a release of the Apple TV app only, or
# "Beta Pro" to add a build to the extra apps later. Beta and Pro are the iOS app under their own bundle ID, App Store
# profile ("Yingxia Beta/Pro iOS App Store") and name ("Yingxia Beta", "映匣 Beta"...); they sign in with Apple like the
# iOS app (their App IDs and profiles have the capability since 12-01, and the accounts Worker's APPLE_AUDIENCES lists them).
# The iPhone/iPad apps embed their widget extension (<bundle>.widgets, Docs/widgets.md): each app and its extension
# share the App Group group.<bundle>, and the export signs the extension with "Yingxia [Beta |Pro ]iOS Widgets App Store".
# The Apple TV app embeds its Top Shelf extension (com.jo32.yingxia.tv.shelf, #3686; com.jo32.yingxia.tv.topshelf is taken at Apple), signed with its own App Store
# profile "Yingxia tvOS Top Shelf App Store". Both App IDs need the App Groups capability with group.com.jo32.yingxia.tv,
# and "Yingxia tvOS App Store" must be made again after adding it, or the export fails.
set -euo pipefail

TESTFLIGHT_VERSION=${TESTFLIGHT_VERSION:-1.7.7}
BUILD=${1:?usage: Scripts/testflight-upload.sh <build> [--no-upload]}
UPLOAD=1
[ "${2:-}" = "--no-upload" ] && UPLOAD=0
[[ $BUILD =~ ^[0-9]+$ ]] || { echo "build must be a number: $BUILD" >&2; exit 1; }
# Inject the private-script key vault (Docs/PRIVATE_SCRIPTS.md) so these builds can open .yxpy/.yxjs scripts.
# No-op (keeps the stub) without the private material; the per-scheme check further down then fails loudly.
Scripts/generate-script-vault.sh
ICLOUD=${ICLOUD:-1}
APPLE_SIGN_IN=${APPLE_SIGN_IN:-0}
GROUP_ACTIVITIES=${GROUP_ACTIVITIES:-1}
# Config/<file> for the Apple TV app; Config/iOS/<file> (the same plus the widgets' App Group) for iPhone and iPad.
case $ICLOUD$APPLE_SIGN_IN in
  10) ICLOUD_FILE=iCloud.entitlements ;;
  11) ICLOUD_FILE=iCloud-AppleSignIn.entitlements ;;
  01) ICLOUD_FILE=AppleSignIn.entitlements ;;
  00) ICLOUD_FILE= ;;
  *) echo "ICLOUD and APPLE_SIGN_IN must be 1 or 0: $ICLOUD $APPLE_SIGN_IN" >&2; exit 1 ;;
esac
APPLE_SIGN_IN_SETTING=APPLE_SIGN_IN=$([ "$APPLE_SIGN_IN" = 1 ] && echo YES || echo NO)
case $GROUP_ACTIVITIES in
  0|1) GROUP_SETTING=GROUP_ACTIVITIES=$([ "$GROUP_ACTIVITIES" = 1 ] && echo YES || echo NO) ;;
  *) echo "GROUP_ACTIVITIES must be 1 or 0: $GROUP_ACTIVITIES" >&2; exit 1 ;;
esac
# Settings › Trakt: the Trakt app's Client ID from the environment, else from ~/.config/yingxia/trakt.env
# (TRAKT_CLIENT_ID=...). Without it the builds have no Trakt.
if [ -z "${TRAKT_CLIENT_ID:-}" ] && [ -f "$HOME/.config/yingxia/trakt.env" ]; then . "$HOME/.config/yingxia/trakt.env"; fi
TRAKT_SETTINGS=(TRAKT_CLIENT_ID="${TRAKT_CLIENT_ID:-}")
echo "== Trakt: $([ -n "${TRAKT_CLIENT_ID:-}" ] && echo on || echo 'off (no TRAKT_CLIENT_ID)')"

TEAM=WWNM49L69R
DISTRIBUTION=8871E484354649A0272A1FD042C4EBDAF5989C28 # Apple Distribution: Dailin Jiang
KEY_ID=JFADGLA7XZ
ISSUER=cc097225-575e-4c18-837b-b44d6f57024f
KEY=$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8
OUT=build/testflight/$TESTFLIGHT_VERSION-$BUILD
[ -f "$KEY" ] || { echo "missing App Store Connect key $KEY" >&2; exit 1; }
# Xcode builds the working tree: refuse uncommitted changes (another session's edits) unless ALLOW_DIRTY=1.
if [ -n "$(git status --porcelain --untracked-files=no)" ] && [ "${ALLOW_DIRTY:-}" != 1 ]; then
  git status --short --untracked-files=no >&2
  echo "uncommitted changes would be uploaded; commit them or set ALLOW_DIRTY=1" >&2
  exit 1
fi
mkdir -p "$OUT"
git rev-parse HEAD >"$OUT/commit.txt"

# Xcode embeds build/AppleRuntime/<platform>/Resources/JavaHost as it is (check-java-host.sh only catches an
# older converter), so rebuild the Java host from this checkout first.
echo "== Java host"
if ! { Scripts/build-java-host.sh && Scripts/sync-apple-javahost.sh iphoneos appletvos; } >"$OUT/java-host.log" 2>&1; then
  tail -20 "$OUT/java-host.log"
  exit 1
fi

echo "== FFmpeg, libass and mpv"
Scripts/build-apple-ffmpeg.sh
Scripts/build-apple-libass.sh
Scripts/build-apple-sherpa-onnx.sh
Scripts/build-apple-mpv.sh
Scripts/build-apple-aether.sh

for platform in ${TF_PLATFORMS:-iOS tvOS Beta Pro}; do
  scheme=TVBox-$platform
  if [ "$platform" = tvOS ]; then
    ICLOUD_SETTING=${ICLOUD_FILE:+ICLOUD_ENTITLEMENTS=Config/$ICLOUD_FILE}
  else
    ICLOUD_SETTING=ICLOUD_ENTITLEMENTS=Config/iOS/${ICLOUD_FILE:-App.entitlements}
  fi
  # SharePlay and the larger address space: the same entitlements and two more, written beside the archives.
  if [ "$GROUP_ACTIVITIES" = 1 ]; then
    [ -n "$ICLOUD_SETTING" ] || { echo "GROUP_ACTIVITIES=1 needs ICLOUD=1 or APPLE_SIGN_IN=1 on the Apple TV" >&2; exit 1; }
    entitlements=$PWD/$OUT/$platform.entitlements
    source=${ICLOUD_SETTING#ICLOUD_ENTITLEMENTS=}
    # The Apple TV project reads the file of the same name in Config/tvOS (it adds the Top Shelf's App Group), so the
    # copy goes there, git-ignored, and only its name counts.
    if [ "$platform" = tvOS ]; then
      source=Config/tvOS/$(basename "$source")
      entitlements=$PWD/Config/tvOS/SharePlay.generated.entitlements
    fi
    cp "$source" "$entitlements"
    /usr/libexec/PlistBuddy -c 'Add :com.apple.developer.group-session bool true' "$entitlements"
    # A larger address space: without it the Java, Node and video hosts together could use it up with memory to spare,
    # and the app stopped. The four App IDs and their profiles have it.
    /usr/libexec/PlistBuddy -c 'Add :com.apple.developer.kernel.extended-virtual-addressing bool true' "$entitlements"
    ICLOUD_SETTING=ICLOUD_ENTITLEMENTS=$entitlements
  fi
  settings=(${ICLOUD_SETTING:+"$ICLOUD_SETTING"} "$APPLE_SIGN_IN_SETTING" "$GROUP_SETTING" "${TRAKT_SETTINGS[@]}")
  # Extensions embedded in the app, each with its App Store profile: <key>bundle ID</key><string>profile</string>.
  extensions=
  case $platform in
    iOS) bundle=com.jo32.yingxia.ios; profile="Yingxia iOS App Store"; type=ios; apple_id=6825717102 ;;
    tvOS)
      bundle=com.jo32.yingxia.tv; profile="Yingxia tvOS App Store"; type=appletvos; apple_id=6825717931
      extensions="<key>$bundle.shelf</key><string>Yingxia tvOS Top Shelf App Store</string>"
      ;;
    Beta|Pro)
      scheme=TVBox-iOS
      bundle=com.jo32.yingxia.ios.$(printf %s "$platform" | tr '[:upper:]' '[:lower:]')
      profile="Yingxia $platform iOS App Store"; type=ios
      case $platform in Beta) apple_id=6838344462 ;; Pro) apple_id=6838347717 ;; esac
      # YINGXIA_APP_ID, not PRODUCT_BUNDLE_IDENTIFIER: it names the widget extension (<bundle>.widgets) and the App Group too.
      settings=(YINGXIA_APP_ID="$bundle" ${ICLOUD_SETTING:+"$ICLOUD_SETTING"} "$APPLE_SIGN_IN_SETTING" "$GROUP_SETTING" "${TRAKT_SETTINGS[@]}")
      # Yingxia Pro's own icon is Black Gold (App/AppIcons.swift reads it back); Pocket, the others' own, is an alternate.
      if [ "$platform" = Pro ]; then
        alternates=$(sed -n 's/^ *YINGXIA_ALTERNATE_ICONS: //p' project.yml | head -1)
        settings+=(YINGXIA_APP_ICON=AppIcon-BlackGold "YINGXIA_ALTERNATE_ICONS=AppIcon $(printf %s "$alternates" | sed 's/ *AppIcon-BlackGold//')")
      fi
      ;;
    *) echo "unknown TF_PLATFORMS entry: $platform (iOS, tvOS, Beta or Pro)" >&2; exit 1 ;;
  esac
  destination=$([ "$platform" = tvOS ] && echo tvOS || echo iOS)
  archive=$OUT/TVBox-$platform.xcarchive

  echo "== $platform: archive $TESTFLIGHT_VERSION ($BUILD)$([ "${AETHER:-1}" = 0 ] && echo ', without AetherEngine (AETHER=0)')"
  rm -rf "$archive"
  if ! xcodebuild archive -scheme "$scheme" -destination "generic/platform=$destination" \
      -derivedDataPath "build/testflight/DerivedData-$destination$([ "${AETHER:-1}" = 0 ] && echo -noaether)" -archivePath "$archive" \
      -allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER" \
      DEVELOPMENT_TEAM=$TEAM MARKETING_VERSION="$TESTFLIGHT_VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
      "${settings[@]}" \
      'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) APPSTORE' >"$OUT/$platform-archive.log" 2>&1; then
    grep -E 'error:|BUILD FAILED|ARCHIVE FAILED' "$OUT/$platform-archive.log" | tail -20
    echo "archive failed, log: $OUT/$platform-archive.log" >&2
    exit 1
  fi

  # Beta and Pro: their name on the Home Screen ("Yingxia Beta", "映匣 Beta"). The export below signs the app again.
  if [ "$scheme" != "TVBox-$platform" ]; then
    app=$archive/Products/Applications/$scheme.app
    plutil -replace CFBundleDisplayName -string "Yingxia $platform" "$app/Info.plist"
    for strings in "$app"/*.lproj/InfoPlist.strings; do
      for key in CFBundleDisplayName CFBundleName; do
        name=$(plutil -extract "$key" raw "$strings" 2>/dev/null) || continue
        plutil -replace "$key" -string "$name $platform" "$strings"
      done
    done
  fi

  # The version, build and bundle ID App Store Connect will see.
  info=$archive/Products/Applications/$scheme.app/Info.plist
  got="$(plutil -extract CFBundleIdentifier raw "$info") $(plutil -extract CFBundleShortVersionString raw "$info") $(plutil -extract CFBundleVersion raw "$info")"
  want="$bundle $TESTFLIGHT_VERSION $BUILD"
  [ "$got" = "$want" ] || { echo "archive is \"$got\", expected \"$want\"" >&2; exit 1; }
  if [ "$platform" = Pro ]; then
    icon=$(plutil -extract CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName raw "$info")
    [ "$icon" = AppIcon-BlackGold ] || { echo "Yingxia Pro's icon is $icon, expected AppIcon-BlackGold" >&2; exit 1; }
  fi
  # The widget extension: the same version, the app's bundle ID plus .widgets, and only system frameworks.
  profiles="<key>$bundle</key><string>$profile</string>"
  if [ "$type" = ios ]; then
    appex=$archive/Products/Applications/$scheme.app/PlugIns/YingxiaWidgets.appex
    got="$(plutil -extract CFBundleIdentifier raw "$appex/Info.plist") $(plutil -extract CFBundleShortVersionString raw "$appex/Info.plist") $(plutil -extract CFBundleVersion raw "$appex/Info.plist")"
    [ "$got" = "$bundle.widgets $TESTFLIGHT_VERSION $BUILD" ] || { echo "widget extension is \"$got\"" >&2; exit 1; }
    Scripts/check-weak-imports.sh "$appex/YingxiaWidgets"
    profiles+="<key>$bundle.widgets</key><string>${profile% App Store} Widgets App Store</string>"
  fi
  # The embedded JVM finds JIMAGE_Open and the JNI_OnLoad_* functions with dlsym, so a binary stripped of its
  # global symbols crashes the first time a Java source starts (TestFlight 1.7.7, builds 25-27). STRIP_STYLE in
  # project.yml keeps them. No grep -q: with pipefail, nm would die of SIGPIPE when grep quit early.
  nm -gU "$archive/Products/Applications/$scheme.app/$scheme" | grep ' _JIMAGE_Open$' >/dev/null ||
    { echo "$scheme does not export JIMAGE_Open: its global symbols were stripped" >&2; exit 1; }
  # Early OS 27.2 betas crash at launch on back-deployed Foundation symbols (TestFlight 51/52).
  Scripts/check-weak-imports.sh "$archive/Products/Applications/$scheme.app/$scheme"
  # AetherEngine's frameworks, or none with AETHER=0: all there, for the app's platform, none declaring a newer
  # system than the app (processing refuses that after the upload, ITMS-90208).
  Scripts/check-aether-frameworks.sh "$archive/Products/Applications/$scheme.app"
  # A release opens private scripts (Docs/PRIVATE_SCRIPTS.md): the build-injected key vault was generated
  # (Scripts/generate-script-vault.sh, run before xcodebuild).
  Scripts/generate-script-vault.sh --check >/dev/null || { echo "error: no private-script key vault embedded in $scheme; run Scripts/generate-script-vault.sh before building; see Docs/PRIVATE_SCRIPTS.md" >&2; exit 1; }
  # tvOS 17 Apple TVs quit at launch when a required SwiftUI symbol is missing (#634).
  if [ "$platform" = tvOS ]; then Scripts/check-tvos17-symbols.sh "$archive/Products/Applications/$scheme.app/$scheme"; fi

  echo "== $platform: export"
  cat >"$OUT/$platform-export.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key><string>export</string>
	<key>method</key><string>app-store-connect</string>
	<key>manageAppVersionAndBuildNumber</key><false/>
	<key>signingStyle</key><string>manual</string>
	<key>signingCertificate</key><string>$DISTRIBUTION</string>
	<key>teamID</key><string>$TEAM</string>
	<key>provisioningProfiles</key><dict>$profiles$extensions</dict>
	<key>uploadSymbols</key><true/>
</dict>
</plist>
EOF
  rm -rf "${OUT:?}/$platform"
  if ! xcodebuild -exportArchive -archivePath "$archive" -exportPath "$OUT/$platform" \
      -exportOptionsPlist "$OUT/$platform-export.plist" >"$OUT/$platform-export.log" 2>&1; then
    tail -20 "$OUT/$platform-export.log"
    exit 1
  fi
  ipa=$OUT/$platform/$scheme.ipa
  echo "   $ipa ($(du -h "$ipa" | cut -f1))"
  # The Top Shelf rides inside the Apple TV app: an export that dropped it would ship an app without one.
  if [ "$platform" = tvOS ]; then
    unzip -l "$ipa" | grep "Payload/$scheme.app/PlugIns/TVBox-TopShelf.appex/TVBox-TopShelf$" >/dev/null ||
      { echo "$ipa has no Top Shelf extension" >&2; exit 1; }
  fi
  if [ "$type" = ios ]; then
    check=$OUT/$platform/check
    rm -rf "$check" && mkdir -p "$check" && ditto -x -k "$ipa" "$check"
    codesign --verify --deep --strict "$check/Payload/$scheme.app"
    if [ "$GROUP_ACTIVITIES" = 1 ]; then
      codesign -d --entitlements - --xml "$check/Payload/$scheme.app" 2>/dev/null | grep -F extended-virtual-addressing >/dev/null ||
        { echo "$ipa is not signed for the larger address space" >&2; exit 1; }
    fi
    # The app and its widget extension must share the App Group, or the widgets stay empty.
    for bundle_path in "$check/Payload/$scheme.app" "$check/Payload/$scheme.app/PlugIns/YingxiaWidgets.appex"; do
      codesign -d --entitlements - --xml "$bundle_path" 2>/dev/null | grep -F "<string>group.$bundle</string>" >/dev/null ||
        { echo "$bundle_path is not signed with the App Group group.$bundle" >&2; exit 1; }
    done
    if [ "$scheme" != "TVBox-$platform" ]; then
      # The renamed app must come out of the export signed again, under its own bundle ID and name.
      got="$(plutil -extract CFBundleIdentifier raw "$check/Payload/$scheme.app/Info.plist") $(plutil -extract CFBundleDisplayName raw "$check/Payload/$scheme.app/Info.plist")"
      [ "$got" = "$bundle Yingxia $platform" ] || { echo "exported $platform app is \"$got\"" >&2; exit 1; }
    fi
    rm -rf "$check"
  fi

  if [ $UPLOAD = 1 ]; then
    echo "== $platform: upload"
    # The App Store app IDs (as in testflight-publish.py): without them altool guesses the bundle ID and can
    # pick an embedded Python module framework instead of the app. With --apple-id it also needs the bundle
    # ID and versions, or it assumes 1.0 (1).
    xcrun altool --upload-app --type "$type" -f "$ipa" --apple-id "$apple_id" \
      --bundle-id "$bundle" --bundle-version "$BUILD" --bundle-short-version-string "$TESTFLIGHT_VERSION" --apiKey "$KEY_ID" --apiIssuer "$ISSUER" >"$OUT/$platform-upload.log" 2>&1 || true
    grep -q "UPLOAD SUCCEEDED" "$OUT/$platform-upload.log" || { cat "$OUT/$platform-upload.log"; exit 1; }
  fi
done

[ $UPLOAD = 1 ] || { echo "exported only (--no-upload): $OUT"; exit 0; }

# Processing takes 5-30 minutes; then the build goes to the public group and Beta App Review.
uv run --quiet --with 'pyjwt[crypto]' --with requests Scripts/testflight-publish.py "$TESTFLIGHT_VERSION" "$BUILD" | tee "$OUT/publish.log"
