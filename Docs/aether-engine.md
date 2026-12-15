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
  mpv, AetherEngine plays every file the app repackages (MKV and the other formats AVPlayer can't open itself);
  HLS and MP4 that AVPlayer opens directly stay on AVPlayer. Automatic and the default are unchanged (Automatic
  never picks AetherEngine).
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
  through AVPlayer as before, and the log says `aether failed, playing with avplayer: <why>`.

## Packaging and licence

- AetherEngine needs iOS / tvOS 17.4; the app runs on 17.0. It must also call its own FFmpeg, never the app's static
  one (`Vendor/FFmpeg`), which the engine's docs name as the classic source of strange failures.
- So it lives in its own dynamic framework, **YXAether** (`Packages/AetherBridge`), built by
  `Scripts/build-apple-aether.sh` into `build/Aether/` (cached per recipe; run by verify.sh, package-mac-release.sh
  and testflight-upload.sh). Next to it go FFmpegBuild's nine `AetherLib*` frameworks, unchanged except that their
  iOS / tvOS `MinimumOSVersion` says 17.0 (FFmpegBuild ships 26.0; App Store processing refuses ITMS-90208). The app embeds
  all ten and links none: `AetherEngineLoader` loads YXAether at run time on iOS / tvOS 17.4 or later and every Mac,
  and talks to it only through the Objective-C protocols in `App/AetherBridging.swift`. Below 17.4 the menu doesn't
  offer AetherEngine (a saved choice counts as Automatic there).
- Licences: `Vendor/Aether/UPSTREAM.md` (exact tags and commits) and `Vendor/Aether/LICENSE`, `LICENSES/`, as mpv's
  are kept in `Vendor/MPV`. AetherEngine is unmodified and dynamically linked; none of its optional, possibly
  patent-encumbered traits (TrueHD / DTS:X objects, Dolby Vision FEL composer and curve fold, Dolby Vision stills)
  are on.

## QA

- Debug flags: `-qaEngine aether` (the same as picking AetherEngine), with `-qaSection home -qaPlayURL <file URL>`.
  `-qaMPVSeeks` and `-qaMPVPick` work for AetherEngine too (they drive the slot). `-qaAetherFail load|read`
  makes the framework fail to load, or every read fail, to check the fall back to AVPlayer.
- Log tags: `aether` (load, first frame, tracks, failures, the engine's own warnings), `player` (`engine=aether`).

## Not done

- Picture in Picture (the engine offers it; the app's PiP is built on its own AVPlayer).
- Scrub preview frames on Apple TV (the engine can make them, `scrubThumbnail`, but AVKit takes a preview only from
  the item's own picture or an I-frame playlist), next-episode prefetch, Smooth Motion /
  Sharper Picture, the app's AI subtitle translation and second subtitle line for the file's own tracks.
- Pro gating: none (the issue asks for Pro; the owner hasn't decided).
