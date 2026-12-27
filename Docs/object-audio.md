# TrueHD Atmos and DTS:X (#9746)

Settings › Playback › **Lossless Atmos & DTS:X** (`ObjectAudio`, key `player.objectAudio`, off by default).

- **No bitstream passthrough.** CoreAudio has no TrueHD or DTS format, and no Apple platform hands a third-party app a
  compressed bitstream output. `AVAudioContentSource_Passthrough` (OS 26) only labels content for an encoder.
- **What the switch does.** Automatic plays a file with a TrueHD Atmos or DTS:X track in AetherEngine, whose optional
  `TrueHDObjectAudio` and `DTSXObjectAudio` traits decode the objects and render them to 7.1.4
  (`LoadOptions.objectAudioRendering = .render(.l714)`). The system plays that as spatial audio, or sends it to a
  receiver from an Apple TV. Off, or in another engine, FFmpeg decodes the lossless 7.1 without heights.
- **Where.** iOS, iPadOS, tvOS and macOS 26 or later, with HEVC hardware. A file whose HDR picture mpv converts for the
  screen stays in mpv. AVPlayer or mpv picked as the engine stays; AetherEngine picked renders the objects as well.
- **Detection.** FFmpeg's profile of the track: 30 for TrueHD Atmos, 61 and 62 for DTS:X
  (`RemuxPlan.Stream.hasLosslessObjects`). A track it doesn't name that way plays as before.
- **Surround on Headphones** (`HeadphoneSurround`, key `player.headphoneSurround`, off by default). AetherEngine's
  `AudioShaping.binaural`: Apple's `AUSpatialMixer` turns 5.1, 7.1 or the rendered 7.1.4 into binaural stereo, for
  headphones the system plays no Spatial Audio on (wired, a USB DAC, most Bluetooth ones). It follows the output while a
  video plays (`MPVPlayback.followHeadphones`): speakers, receivers, AirPlay and AirPods with Spatial Audio get the
  sound as before. It doesn't change which engine plays. Without the switch above, TrueHD Atmos and DTS:X have no
  heights in it, and E-AC-3 Atmos plays its 5.1. It also follows Spatial Audio being switched in
  Control Center. A Mac doesn't say where it plays Spatial Audio, so there every Apple Bluetooth headphone (by CoreAudio's
  model UID, format not checked with real AirPods) is left alone. Binaural sound is never spatialized again: the bridge
  takes stereo out of the AVPlayer item's `allowedAudioSpatializationFormats`. A Bluetooth speaker can't be told from
  headphones and gets binaural sound. **Not tried**: how it sounds on a device.
- **Full Dolby Vision (FEL)** files already play in AetherEngine; with the switch on they get their objects too.
- **Patents.** AetherEngine flags both traits as possibly patent-encumbered (`Vendor/Aether/UPSTREAM.md`).
- **Checked.** FFmpeg's own samples (FATE `truehd/atmos.thd`, `dts/dtsx_7.1.4_24bit.dts`, muxed into MKV) are detected:
  profiles 30 and 61. **Not tried**: how it sounds on a device, on headphones or on a receiver.
