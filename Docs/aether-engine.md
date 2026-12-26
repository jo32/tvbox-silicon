# AetherEngine as a third player engine

Status: **built** on `feature/aether-engine` for issue #6588 ("implement 6588", 2026-12-15). Player Engine now offers
Automatic, AVPlayer, mpv and **AetherEngine**.

## What it is

[AetherEngine](https://github.com/superuser404notfound/AetherEngine) (7.83.1, LGPL-3.0 with an App Store exception)
plays a file with FFmpeg demuxing, VideoToolbox decoding and AVFoundation presenting. Most files go to an AVPlayer
the engine feeds as HLS from its own loopback server (its "native" route), so HDR10, HLG, Dolby Vision and E-AC-3
Atmos keep the system's own handling. What AVPlayer can't decode goes to its software route (dav1d, libavcodec) and
an `AVSampleBufferDisplayLayer`. Our repackager (`Remux`) does a similar job for AVPlayer; AetherEngine's route
differs in that it never encodes the picture again and does Dolby Vision Profile 7 → 8.1 and many more formats.

## How the app uses it

- **Which files.** Picked in the Player Engine menu (iPhone, iPad, Mac: the player's menu; Apple TV: More). Like
  mpv, AetherEngine plays every file the app repackages (MKV and the other formats AVPlayer can't open itself), and
  since #7119 also what AVPlayer would open itself: an MP4 is repackaged and handed over like an MKV, and an HLS stream
  (a drive's transcoded copy too) is read from the episode's HLS adapter on the loopback (`startStream`, where the
  engine picks its own route). Not live TV or a replay, and not DASH (`DashStreams` exists only for AVFoundation):
  those stay on AVPlayer, and the player says so. Automatic and the default are unchanged (Automatic never picks
  AetherEngine but for Dolby Vision 7 FEL).
- **Bytes.** The repackager hands over its source (`Remux.handOff`, as for mpv), and `AetherRemuxSource` gives it to
  the engine as a custom `IOReader`, so drive links, request headers, cookies, link renewal and the cloud
  read-ahead stay as they are. Each reader cursor (the engine opens more for subtitles) reads the same source.
- **Where it lives.** `PlaybackSession.mpv` is the second-engine slot: `MPVPlayback(engine: .aether)` plays
  AetherEngine there instead of libmpv, with the same interface (position, tracks, the menus, history, Now
  Playing, Sleep Timer), so the session and views didn't need a second path.
- **Views.** iPhone, iPad and Mac show the engine's view (`MPVPlayback.engineView`) under the app's own controls.
  Apple TV keeps AVKit's controls: the engine's view sits in `AVPlayerViewController.contentOverlayView` over the
  same blank stand-in item mpv uses (`MPVStandInItem`, `MPVStandInSync`), so the transport bar, scrubbing, the info
  tabs and the app's menus stay. The stand-in has no picture or sound track, so scrubbing shows the time alone (no
  preview frame), as for the streams the repackager serves AVPlayer. Seeks and stalls show the player's wait words
  (the bridge reports the engine's `playbackPhase`, which spans a seek until its picture lands). On Apple TV the
  engine writes the TV's display criteria itself (its default), with Match Content as the viewer set it.
- **Tracks and subtitles.** The engine's audio and subtitle tracks appear in the same Audio and Subtitles menus as
  mpv's (`MPVTrack`), with the remembered picks (`AudioChoice`, `SubtitleChoice`). The engine leaves drawing
  subtitles to the host: the YXAether view draws text cues (with the Subtitle Style's size, place, colour,
  background, bold and italic) and picture cues (PGS, VobSub) where the file places them.
- **Failure.** If the engine can't load, or fails before its first picture (or shows none in 45 s), the file plays
  in **mpv**, and the log says `aether failed, playing with mpv: <why>`; only if mpv fails too does it play through
  AVPlayer (`mpv failed, playing with avplayer: <why>`). The order is `PlayerEngine.engine(after:)`. A framework
  that wouldn't load isn't offered again until the app restarts.
- **Where it can't run** (below iOS / tvOS 17.4, an `AETHER=0` build, a framework that wouldn't load) the Player
  Engine menu offers Automatic, AVPlayer and mpv, and a saved AetherEngine choice shows and plays as **mpv**, the
  engine that takes the same files (`PlayerEngine.applying(aetherRuns:mpvStandsIn:)`, `PlayerEngine.chosen`).
  **Except on Apple TVs below tvOS 17.4**: there it counts as **Automatic**, as before
  (`AetherEngineLoader.mpvStandsInForAether`). mpv has never been tried on a real tvOS 17.0–17.3 Apple TV, and on the
  tvOS 17.2 simulator it aborts at audio start (`AURemoteIO::Start` RPC timeout), so a choice the viewer can't have
  made there doesn't move every file to it. The saved choice stays, so a device or build that can run AetherEngine
  still plays it.

## Packaging and licence

- AetherEngine needs iOS / tvOS 17.4; the app runs on 17.0. It must also call its own FFmpeg, never the app's static
  one (`Vendor/FFmpeg`), which the engine's docs name as the classic source of strange failures.
- So it lives in its own dynamic framework, **YXAether** (`Packages/AetherBridge`), built by
  `Scripts/build-apple-aether.sh` into `build/Aether/` (cached per recipe; run by verify.sh, package-mac-release.sh
  and testflight-upload.sh). Next to it go FFmpegBuild's nine `AetherLib*` frameworks, unchanged except that their
  iOS / tvOS `MinimumOSVersion` says 17.0 (FFmpegBuild ships 26.0; App Store processing refuses ITMS-90208). The app embeds
  all ten and links none: `AetherEngineLoader` loads YXAether at run time on iOS / tvOS 17.4 or later and every Mac,
  and talks to it only through the Objective-C protocols in `App/AetherBridging.swift`. Below 17.4 the menu doesn't
  offer AetherEngine (a saved choice plays in mpv there; on Apple TV it counts as Automatic).
- **Back-deployed `Date` comparisons.** YXAether weak-imports Foundation's back-deployed `Date <=` / `>=`
  (`$s10Foundation4DateV2leoiySbAC_ACtFZ`, `...geoiy...`) from upstream AetherEngine code, which we don't patch. Built
  with Xcode 27.2's SDK, those calls go to the system's copy on 27.2 or later, and early 27.2 betas lack it, so the
  import is NULL there (the crash `Scripts/check-weak-imports.sh` exists for, TestFlight 51/52). For YXAether that
  can only matter when a video plays in AetherEngine on such a beta (the framework is loaded then, not at launch), not
  on any released system. 1.8.53 (92) shipped with that one binary exempted. `Scripts/check-aether-frameworks.sh` runs
  `check-weak-imports.sh` on every framework binary the app embeds with exactly that exemption
  (`ALLOW_BACKDEPLOYED_DATE=1` for YXAether only; its other checks still apply).
- Licences: `Vendor/Aether/UPSTREAM.md` (exact tags and commits) and `Vendor/Aether/LICENSE`, `LICENSES/`, as mpv's
  are kept in `Vendor/MPV`. AetherEngine carries only the changes in `Vendor/Aether/Patches` and is dynamically linked.
- **Optional traits.** Four of its optional, possibly patent-encumbered traits are on (`Packages/AetherBridge/
  Package.swift`), for Dolby Vision profile 7 FEL (`Docs/dolby-vision-fel.md`): `DualLayerDolbyVision` (both layers
  decoded and composed on the GPU) and `DolbyVisionFelCurves` (the enhancement layer folded into the 8.1 RPU's
  curves); and for object sound (`Docs/object-audio.md`): `TrueHDObjectAudio` and `DTSXObjectAudio`. The rest (Dolby
  Vision stills) stays off. AetherEngine's words: "These components
  may be subject to third-party patent licensing; an integrator that enables one is responsible for its own
  licensing"; it recommends the curve fold rather than the composer for an app without a Dolby Vision licence (the
  composer evaluates the RPU's MMR prediction and the enhancement layer itself, "covered by live Dolby patents (the
  MMR family runs to 2032)"). Which ship is the owner's call before a release. The two Dolby Vision traits add about 0.6 MB to YXAether
  per iOS / tvOS slice (1.3 MB on the universal Mac one). Xcode doesn't rebuild a dependency when only its traits
  change, so `build-apple-aether.sh` keeps a DerivedData per `Package.swift`.

## Building without AetherEngine (`AETHER=0`)

`AETHER=0` in the environment (or as an Xcode build setting) builds an app without AetherEngine:

    AETHER=0 Scripts/verify.sh
    AETHER=0 Scripts/testflight-upload.sh <build>
    AETHER=0 Scripts/package-mac-release.sh ...
    AETHER=0 xcodebuild -project TVBox.xcodeproj -scheme TVBox-iOS ...

- **How.** The `SharedApp` template in `project.yml` sets `EXCLUDED_SOURCE_FILE_NAMES` to `YXAether* AetherLib*` and
  adds `NO_AETHER` to `SWIFT_ACTIVE_COMPILATION_CONDITIONS` when the `AETHER` setting is `0` (Xcode reads environment
  variables as build settings). The checked-in project stays the one `xcodegen generate` writes; nothing is
  generated again. Unset or `1` is today's app, with AetherEngine.
- **What changes.** None of the ten frameworks is embedded, and `NO_AETHER` compiles the engine out of
  `AetherEngineLoader` (no framework lookup or loading) and so out of the Player Engine choices: the menu offers
  Automatic, AVPlayer and mpv, and a saved AetherEngine choice plays in mpv (Automatic below tvOS 17.4).
- **Scripts.** `Scripts/build-apple-aether.sh` builds nothing with `AETHER=0`. Xcode still checks that the
  xcframeworks exist, so frameworks built before are kept, and on a Mac that never built them it links empty
  stand-ins (`build/AetherStandIns`); the next build without `AETHER=0` links the real ones back. verify.sh,
  testflight-upload.sh and package-mac-release.sh build `AETHER=0` apps in their own DerivedData (`*-noaether`),
  since Xcode leaves frameworks an earlier build embedded in the app.
- **Check.** `Scripts/check-aether-frameworks.sh <app>` (run by all three on every app they build): with `AETHER=0`,
  nothing named `Aether*` or `YXAether*` in the app; otherwise all ten frameworks with their binaries, and on iPhone,
  iPad and Apple TV built for the app's platform with no `MinimumOSVersion` or binary minos newer than the app's
  (TestFlight processing refuses that after the upload, ITMS-90208).

## QA

- Debug flags: `-qaEngine aether` (the same as picking AetherEngine), with `-qaSection home -qaPlayURL <file URL>`.
  `-qaMPVSeeks` and `-qaMPVPick` work for AetherEngine too (they drive the slot). `-qaAetherFail load|read`
  makes the framework fail to load, or every read fail, to check the fall back to mpv.
- Log tags: `aether` (load, first frame, tracks, failures, the engine's own warnings), `player` (`engine=aether`).

## Not done

- Picture in Picture (the engine offers it; the app's PiP is built on its own AVPlayer).
- Scrub preview frames on Apple TV (the engine can make them, `scrubThumbnail`, but AVKit takes a preview only from
  the item's own picture or an I-frame playlist), next-episode prefetch, Smooth Motion /
  Sharper Picture, the app's AI subtitle translation and second subtitle line for the file's own tracks.
- Pro gating: none (the issue asks for Pro; the owner hasn't decided).
