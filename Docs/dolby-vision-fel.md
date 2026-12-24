# Dolby Vision profile 7 (FEL / MEL)

What dual-layer Dolby Vision is, what each player engine does with it, and how the app plays it with both layers
(the AetherEngine composer, Settings › Playback › Full Dolby Vision (FEL)).

## What profile 7 is

Profile 7 is the Dolby Vision format of UHD Blu-ray discs, and of remuxes made from them. One HEVC stream carries
three things:

- **Base layer (BL)**: a complete 4K HEVC Main 10 picture in HDR10 (PQ, BT.2020). Its compatibility ID is 6, so
  any HDR10 player can show it alone.
- **Enhancement layer (EL)**: a second, 1080p HEVC stream, wrapped in NAL units of type 63 ("unspecified") inside
  the same access units. Ordinary HEVC decoders skip it.
- **RPU** (NAL type 62), one per frame: how to predict the 12-bit master from the base layer (a luma polynomial and
  chroma MMR per piece), how to add the enhancement layer (NLQ, a linear dead-zone quantizer), and Dolby's display
  management metadata (L1/L2/L6...).

The RPU's `el_type` (only there, never in the container's `dvcC` box) tells two kinds of enhancement layer apart:

- **MEL** (minimal): the layer is there but holds no residual. Dropping it loses nothing; the picture is the base
  layer plus the RPU's mapping.
- **FEL** (full): the layer holds a residual that the base layer lacks (the grade's highlights and colour beyond
  HDR10's 10 bits). How much it changes depends on the disc: most films differ little, some (and every test clip
  made to show it) a lot.

On our sample (`Verify_BL_EL_SYNC.mkv`, a 2-minute FEL test pattern, profile 7.6) AetherEngine's `aetherctl
felcheck` measures, as ΔE ITP against the picture composed from both layers (median / 95th percentile / max):

| Picture | median | p95 | max |
|---|---|---|---|
| Base layer alone (HDR10) | 10.65 | 19.97 | 20.01 |
| Base layer + RPU mapping, no EL (8.1, dovi_tool mode 2) | 10.65 | 19.97 | 20.01 |
| 8.1 with the EL folded into its curves (`DolbyVisionFelCurves`) | 0.78 | 1.34 | 2.32 |

A ΔE ITP of 1 is about the smallest visible difference; the base layer alone is visibly wrong here (the clip's
"ARE FEL" text is dimmer and greyer than in the composed picture).

## What each engine did before this change

| Engine | Layers | RPU | Picture out | Tags / badges |
|---|---|---|---|---|
| AVPlayer, HDR screen | BL only (the repackager drops the EL) | converted to 8.1 (dovi_tool mode 2: FEL mapping made identity, residual dropped) | Dolby Vision 8.1 | `DV P7→P8.1` |
| AVPlayer, SDR screen (most Macs with an external SDR monitor, every Simulator) | BL only | unused | BL tone-mapped to SDR and re-encoded as 1080p **H.264** | `H264` → the badge pack's **AVC** |
| mpv (Automatic picks it for HDR on an SDR screen) | BL only (FFmpeg skips NAL 63: "Dolby Vision enhancement-layer playback is not supported") | unused (our libplacebo has no GPU backend, so no reshaping) | HDR10 | `HDR10 H265`, no Dolby Vision at all |
| AetherEngine (no optional traits) | BL only | converted to 8.1 per packet (libdovi mode 2) | Dolby Vision 8.1 where the screen takes it, else the RPU-driven tone map (software decoding without HEVC hardware: SDR) | at best `DV`; never profile 7 (`HEVC` alone on the Simulator) |

So the tester's report holds: no engine used the FEL residual, and mpv's and AVPlayer's SDR path said nothing about
Dolby Vision. The "AVC" badge is the AVPlayer SDR path's H.264 copy, not the source's codec.

## What is possible

- **AVPlayer / VideoToolbox**: Apple's decoder never decodes the EL, and the system has no API that takes two
  layers. Best it can do is 8.1 (BL + converted RPU) — what it already did.
- **mpv**: FFmpeg (ours n8.1.3, AetherEngine's n9.1) parses the RPU, including its NLQ parameters, but its HEVC
  decoder never decodes the EL, and libplacebo (7.360) implements the polynomial / MMR reshaping but not NLQ. Even a
  GPU-enabled libplacebo (ours is built without one, for `vo_avfoundation`) would give MEL quality, not FEL. Full FEL
  in mpv would mean decoding the EL and writing the composer ourselves — what AetherEngine already ships.
- **AetherEngine 7.83.1** has both, as optional package traits that are off unless the host turns them on:
  - `DualLayerDolbyVision`: decodes both layers with VideoToolbox and composes them on the GPU (Metal
    `DoviFelComposer`: polynomial + MMR prediction, NLQ residual), then hands 10-bit frames to the display layer with
    the 8.1 RPU attached, so display management still runs. It needs hardware HEVC decoding, a seekable file (not
    live), `el_type` FEL in the first RPU, and a device that keeps up in real time; otherwise it logs "not taken"
    and plays the native route. It plays through the engine's software playback host, which gives up Picture in
    Picture, scrub thumbnails, AirPlay video and Atmos objects (E-AC-3 JOC plays as its bed) for that file.
  - `DolbyVisionFelCurves`: on the native route (8.1), folds the EL's luma residual into each scene's RPU luma
    polynomial (the table above), so the system's licensed Dolby Vision decoder applies it. Not taken on an Apple TV
    set to Match Dynamic Range on an HDR10 TV (the fold pauses there).

## What the app does now

- **Detection**: `TVMedia` reads the first RPUs of a profile 7 stream (`tvm_dovi_enhancement`) and records FEL or
  MEL (`TVMStream.doviEnhancement`, `Remux.dolbyVisionSource`). A FEL in any of the first eight frames counts (a FEL
  frame may carry no residual).
- **Where the layer is**: inside the base layer's stream (NAL units of type 63, as MakeMKV writes an MKV), or a
  stream of its own, found the way AetherEngine finds it: a UHD Blu-ray's M2TS or disc image (`.iso`) has the base
  layer on PID 0x1011 and the enhancement layer, RPUs included, on 0x1015 with no Dolby Vision record on either; an MKV
  or MP4 may carry it as a second track whose `dvcC` declares the enhancement layer alone (the base track declares
  profile 7, or in Dolby's MP4 layout is plain HEVC). Such a base layer has no RPUs, so through AVPlayer it plays as
  HDR10 (`DV P7 FEL→HDR10`), never as 8.1 without its metadata. A base layer alone is not Dolby Vision.
- **Which files reach it**: every file the repackager opens (MKV, M2TS, disc images, from a drive, a link or this
  device). A drive's M2TS (192-byte packets, which AVPlayer can't open) goes to the repackager at once rather than
  after AVPlayer refused it. An MP4 that AVPlayer opens itself and that declares profile 7 (a `dvcC` / `dvvC` on any
  video track) is repackaged as soon as it is ready, where AetherEngine could compose it (Automatic or AetherEngine,
  the switch on, hardware HEVC), so that its RPUs are read: a FEL plays in AetherEngine, a MEL as 8.1 in AVPlayer.
- **A stale record**: a file that declares profile 7 but whose first frames carry no RPU (a base layer kept alone, its
  RPUs and enhancement layer stripped by a remux that copied the record) is no Dolby Vision. It plays as the HDR10 it
  is, with no 8.1 and no DV tag (`remux-dv7-norpu.mkv`).
- **Routing**: with Player Engine on Automatic and **Settings › Playback › Full Dolby Vision (FEL)** on (the
  default), a profile 7 FEL file plays in AetherEngine, where AetherEngine runs (iOS / tvOS 17.4+, every Mac) and
  the device decodes HEVC in hardware (the switch is hidden elsewhere). AetherEngine is asked for the dual-layer route
  (`LoadOptions.preferDualLayerDolbyVision`, shaders pre-compiled with `prewarmDualLayerDolbyVision`); when it
  can't take it, it plays 8.1 with the curve fold. A failure falls back to mpv, then AVPlayer, as for any
  AetherEngine file. MEL, other profiles, the switch off, or an engine picked by hand play as before (AetherEngine
  picked by hand also composes FEL while the switch is on).
- **A decoder that can't**: the engine's own check passes on iPhone 12 and 13, but their decoder then fails on 6 to 12
  pictures a second (`-12909`) and the video flickers to its end (#7611, #7621). At the hundredth failure
  (`DolbyVisionFEL.decoderFails`) the video goes on from the same place as with the switch off, and so do later FEL
  files until the app opens again; the switch itself stays as the viewer set it.
- **Tags and the info panel** say what plays: `DV P7 FEL` (both layers composed), `DV P7 FEL→P8.1` (8.1),
  `DV P7 FEL→HDR10` (mpv, the base layer), `DV P7 FEL→SDR` (converted for an SDR screen), and the info panel
  `Dolby Vision 7 FEL (HEVC)` and so on. The badge packs' "DV P7" pictures match every one of them.

## Measured

M5 Pro MacBook Pro (macOS), `aetherctl` built with both traits, the sample above:

- `feltest` (300 frames): 296 frames composed on the GPU at **324 fps** (3840×2160, 13× real time), 295 / 295
  frames carry the 8.1 RPU attachment; peak memory footprint **118 MB** for the whole tool.
- `felcheck` (every 12th frame, CPU reference): the table above; 72 s, 296 MB peak.

- `aetherctl play --fel --seconds 30` (the whole engine, as the app loads it): "DV P7 dual-layer route: taken
  (el_type=FEL, 3840x2160@23.976, budget 80%)", 722 frames composed, **0 dropped**, peak footprint **129 MB**,
  2.1 s of CPU in 30.8 s (about 7 % of one core; VideoToolbox decodes both layers, Metal composes). The same
  without `--fel` (native route, 8.1 + curve fold): 39 MB, 1.6 s of CPU, but its decoding runs in the system's
  decoder process, which the footprint doesn't count.

Simulators (iPhone 17 Pro iOS 27.2, Apple TV 4K tvOS 27.2), the app's Debug build, 4K sample from a loopback server:

| Run | Engine | Tags | Footprint |
|---|---|---|---|
| iPhone, before, Automatic | mpv | `HDR10 H265` (badges 4K / HDR10 / HEVC) | 286 MB |
| iPhone, after, Automatic | mpv (no HEVC hardware) | `DV P7 FEL→HDR10 H265` (badges 4K / P7 / Dolby Vision / HEVC) | 286 MB |
| iPhone, after, AetherEngine picked | AetherEngine, software decoding ("no hardware HEVC decoder") | `DV P7 FEL→SDR` | 851 MB (before: 856 MB) |
| Apple TV, after, Automatic | mpv | | 279 MB (peak 621 MB at start) |

Simulators have no hardware HEVC decoder (AetherEngine logs "no hardware HEVC decoder for this stream"), so they
show the routing and tags but never the composer; Automatic keeps mpv there.

## Licence

Both traits are "possibly patent-encumbered" in AetherEngine's own words. Its `Package.swift`: "These components
may be subject to third-party patent licensing; an integrator that enables one is responsible for its own
licensing." Its `Docs/dolby-vision-fel.md` recommends the curve fold over the composer for a shipping app: the
dual-layer route "evaluates the RPU's MMR chroma prediction and the enhancement layer on every pixel, and those steps
are covered by live Dolby patents (the MMR family runs to 2032). A host without a Dolby Vision licence should build
`DolbyVisionFelCurves`, which leaves every evaluation of the stream's mapping to the platform's licensed decoder."

The owner decides before a release whether both traits ship, only the curve fold (remove `DualLayerDolbyVision`
from `Packages/AetherBridge/Package.swift`; the switch then gives 8.1 + fold), or neither.
