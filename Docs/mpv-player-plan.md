# mpv as a second player engine (proposal)

Status: **in progress** on `feature/mpv-engine-spike`, built with the recommended answers to "Decisions needed"
(hybrid, one FFmpeg, the app's own glass bar on Apple TV, no visible setting). Written 2026-12-13 from `main`
07117c8e2.

## Progress

- **Phase 0, done.** `Scripts/build-apple-mpv.sh` builds libmpv 0.41.0 + libplacebo against our FFmpeg and libass for
  all six slices (about 4 MB a slice). On 客厅 (Apple TV 4K, SDR mode) a 4K60 HDR10 HEVC file plays at 3840×2160
  with VideoToolbox, 0 dropped frames in 90 s, CPU 17–24 %, 378–535 MB, seeks 85–189 ms; today's path converts it
  to 1080p. Not measured yet: Jo32iPhone, the Mac, heat over a whole film, the app's size change.
- **Engine choice, working.** Instead of a `PlayerEngine` protocol over all of `PlaybackSession`, the session hands
  a file to mpv where the repackager would convert its picture from HDR to SDR (`Remux.convertsHDRPicture`, not
  Dolby Vision 5): the repackager gives up its byte source (`Remux.handOff`) and mpv reads it through
  `mpv_stream_cb` (`MPVPlayer.load(_:name:start:)`), so drive links, headers and link renewal stay as they are.
  `MPVPlayback` owns the core; `PlaybackSession.mpv` routes play/pause, skips, jumps, speed, volume, history, end of
  file and Now Playing to it. If mpv fails before its first frame, the file plays converted through AVPlayer as
  before. Everything else stays on AVPlayer, unchanged.
- **Views.** iPhone, iPad and Mac show `MPVSurface` over the empty AVPlayer layer, under their own controls, and the
  seek bar follows mpv (`PlayerClock.attach(_: MPVPlayback)`). Apple TV keeps AVPlayerViewController and all its
  controls (transport bar, scrubbing, info tabs, the app's menus, Skip Intro): mpv's layer sits in its
  `contentOverlayView`, and the player plays `MPVStandInItem`, a silent black clip as long as the film (two frames,
  written to Caches). `MPVStandInSync` keeps the two together: mpv is the clock, and AVKit's play, pause, speed and
  jumps go to mpv. (A one-second clip stretched in an `AVMutableComposition` plays on the Mac, but tvOS refuses it,
  -12780.) Never call mpv synchronously on the main thread before its first frame: on tvOS `vo_avfoundation` waits
  on the main thread while it starts, so `MPVPlayer` sends commands and settings asynchronously.
- **Player Engine menu.** Automatic (mpv only where AVPlayer would convert the picture), AVPlayer, or mpv (every file
  the app repackages), in the player's menu on every platform (Apple TV: More). Kept in `PlayerEngine.current`; the
  episode reopens in the new engine where it was, only when the engine really changes. While a file is read to
  choose, the player says "Reading the video"; "Repackaging" only when AVPlayer plays it repackaged.
- **QA flags (Debug).** `-qaEngine av` keeps those files on AVPlayer; `-qaEngine mpv` sends every repackaged file to
  mpv; `-qaEngine spike` is the phase 0 measuring view; `-qaMPVSeeks 30,-20,40` skips through the session;
  `-qaMPVTrace 1` logs the stream's reads and mpv's verbose log.
- **Subtitles and audio tracks.** mpv lists the file's tracks (`track-list` → `MPVTrack`, named as `TrackLabel`
  names AVPlayer's options) and draws the file's own subtitles itself, text and PGS (zlib is on, so compressed
  Matroska tracks play). The Subtitles and Audio menus on iPhone, iPad and Mac list mpv's tracks while it plays;
  on Apple TV they are menus in AVKit's transport bar. Picks are remembered and restored through
  `AudioChoice` and `SubtitleChoice`, the same records AVPlayer uses, so a pick in one engine applies in the other.
  Subtitle files the app draws itself follow mpv's clock, and the file's own subtitles turn off while one shows;
  the subtitle delay applies to mpv's. `-qaMPVPick sub:1,audio:2` (Debug) drives them.
  Not yet: the subtitle style settings (size, colour, position) for the subtitles mpv draws, a second subtitle
  line from the file's own tracks, and AI translation of them.
- **Picture in Picture** on iPhone and iPad shows mpv's display layer (`MPVPictureInPictureFeed`), with the file's
  subtitles mpv draws into its frames. Subtitles the app draws (a file, an online subtitle) and danmaku don't show in
  that window yet.
- **Not done yet:** the frame tap for Smooth Motion / Sharper Picture,
  scrub preview frames (on Apple TV the blank stand-in has no picture, so scrubbing shows the time alone), next-episode prefetch, frame-rate matching for
  mpv, skipping the repackager's read when the engine is mpv, and asking for the tone-mapped plan up front on an SDR Apple TV (today the
  first AVPlayer attempt is refused, about 0.7 s, before mpv takes over).

## 中文摘要

**问题：** 电视不在 HDR 模式时（客厅那台就设为 1080p SDR），AVPlayer 拒绝播放 HDR 的 HLS（-17223）。所以我们把每一帧
解码、映射成 SDR、再重新编码给 AVPlayer。重新编码太慢，iPhone、iPad 和 Apple TV 只能输出 1080p，A15 上每次拖动进度条
还要等 3–7 秒。AVPlayer 不能解码的格式（VP9、MPEG-2、WMV、DTS、TrueHD 等）也一样要转码。

**别人怎么做：** KSPlayer 和 Streamyfin 都不用 AVPlayer 播这些文件。它们自己解码，把画面交给
`AVSampleBufferDisplayLayer`，屏幕不支持 HDR 时由系统转成 SDR。不重新编码，所以是完整 4K，拖动也快。Streamyfin 用的是
mpv。

**建议：** 加入 mpv 作为第二个播放内核，按文件自动选择，不是一次性替换 AVPlayer：
- 需要转码的文件（SDR 屏幕上的 HDR、AVPlayer 不能解码的格式）交给 mpv：完整 4K，不再转码。
- 其余仍用 AVPlayer：普通 HLS/MP4、杜比视界电视上的杜比视界、杜比全景声直通、AirPlay。这几项 mpv 做不到或做得更差。
- 先抽出 `PlayerEngine` 接口，以后如果数据支持，可以把更多文件甚至全部交给 mpv。

**代价：** Apple TV 需要自己做一套播放控制条（现在用的是系统的 AVPlayerViewController），这是最大的工作。iPhone/iPad 的
播放器本来就是自己画的，改动最小。

**分阶段：** 0 先做技术验证（在客厅实测 4K HDR → SDR 的掉帧、内存、拖动时间）→ 1 抽出接口 → 2 iPhone/iPad/Mac 上线 →
3 Apple TV 控制条 → 4 字幕、画中画、画质增强等补齐 → 5 根据数据决定是否扩大范围。

**需要决定：** 混合方案还是全部替换；mpv 和现有功能共用一份 FFmpeg；Apple TV 控制条的样式；设置里是否显示“播放内核”选项。

## Why

### The problem

- When the display can't show HDR (an Apple TV set to SDR, an SDR Mac screen), AVPlayer refuses every HDR HLS
  variant ("cannot be played on the device", -17223). Our MKV path serves HLS, so since PR #149 TVMedia decodes each
  frame, tone maps it to SDR (VideoToolbox, `VTPixelTransferSession` to BT.709) and **encodes it again** for AVPlayer.
- Encoding again, faster than real time, is the expensive part. `RemuxSession.device()` caps the result at
  1920×1080 on iPhone, iPad and Apple TV. On the A15 (Apple TV 4K, 3rd gen) each seek still waits about 3–7 s, and
  60 fps needed two mapper threads plus an adaptive half-rate fallback (PR #635).
- The same decode-and-encode path runs for every codec AVPlayer can't decode: VP9 (YouTube 4K, PR #6341), MPEG-2,
  MPEG-4 Part 2, VC-1, WMV, RealVideo, H.264 Hi10, DTS, TrueHD, Opus and more (see `Docs/mkv-playback-plan.md`).
- Users notice: "why is everything 1080p on the TV, even a 106 GB UHD remux?" (Telegram, 2026-12-12).

### What other players do

| Player | 4K HDR10 on an SDR screen | Dolby Vision P5 |
|---|---|---|
| KSPlayer 2.3.4 (last open source) | Own FFmpeg + VideoToolbox player, frames to `AVSampleBufferDisplayLayer`; the system maps HDR to SDR. Optional SDR request via `kVTDecompressionPropertyKey_PixelTransferProperties`. Full 4K, nothing encoded again. | Correct colours only with a paid feature |
| Streamyfin | mpv (`vo=avfoundation`, `hwdec=videotoolbox`, `target-colorspace-hint=yes`) into `AVSampleBufferDisplayLayer`. Full 4K. | Its Jellyfin server converts it (device profile: `VideoRangeType NotEquals DOVI`) |
| Yingxia today | AVPlayer refuses HDR, so decode → map → **encode** → HLS. 1080p. | Our Metal reshaping (`DolbyVision.m`, PR #2800), then the same 1080p path |

Every player that shows 4K HDR on an SDR screen does it by not going through AVPlayer. We have no server to hand the
work to, because files come straight from cloud drives.

### Why revisit the MKV plan's choice

`Docs/mkv-playback-plan.md` chose "repackage for AVPlayer" over a second player because copying costs nothing and
every AVPlayer feature keeps working. That is still right for files that only need **repackaging**. It doesn't hold
for files that need **conversion**: there, the cost is a full decode plus encode, and it caps the picture at 1080p.
This proposal only changes the engine for that second group first.

## What mpv would give and cost

| Area | Today (AVPlayer) | With mpv | Work |
|---|---|---|---|
| HDR on an SDR screen | decode + map + encode, 1080p, slow seeks | decode once, system maps, full 4K, normal seeks | the point of this |
| Codecs AVPlayer can't decode | converted by TVMedia | decoded directly (VideoToolbox where it can, otherwise software) | none once mpv plays |
| Dolby Vision on a DV TV | real Dolby Vision output | **no** DV output; mpv sends it as HDR10 | keep AVPlayer for it |
| Dolby Vision P5 on SDR | our Metal reshaping | not in mpv's AVFoundation output | hook `DolbyVision.m` in, or keep the current path |
| Dolby Atmos (E-AC-3 JOC) | passed through to the receiver | decoded to multichannel PCM, **Atmos lost** | keep AVPlayer for it |
| AirPlay video | AVPlayer external playback | **not available** (audio route only) | stay on AVPlayer while AirPlaying |
| Play On (our Bonjour send) | sends the link | unchanged | none |
| Picture in Picture | `AVPictureInPictureController` on the player | `AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:)` | M: playback delegate |
| Now Playing, remote commands | already filled in by hand (`MPNowPlayingInfoCenter`) | same | S |
| iPhone/iPad player UI | our own `MobilePlayer` over `AVPlayerLayer` | same UI over the mpv surface | S |
| Mac player UI | our chrome over `AVPlayerView` | same chrome over the mpv surface | S–M |
| Apple TV player UI | `AVPlayerViewController`: transport bar, Siri Remote scrubbing, info tabs, menus (Danmaku, Quality, Audio, Speed), Skip Intro, live mode | **our own transport bar** | **L**, the biggest piece |
| Embedded subtitles | `AVPlayerItemLegibleOutput` → `SubtitleOverlay` | mpv `sub-text` / ASS events → the same overlay (libass is already in the app) | M |
| AI subtitle translation | text cues from the overlay | same, from mpv's text | S |
| Danmaku | our overlay | unchanged | none |
| Smooth Motion, Sharper Picture, AI upscaling | `AVPlayerItemVideoOutput` frames → `EnhancedVideoSurface` | frames from the mpv output | M |
| Scrub preview | `ScrubPreview` (`AVPlayerItemVideoOutput`) | TVMedia thumbnails or a second mpv handle | M |
| Next episode without a gap | `AVQueuePlayer` | mpv playlist + `prefetch-playlist` | M |
| Speed | `audioTimePitchAlgorithm` | `speed` + `scaletempo2` | S |
| Live streams | `requiresLinearPlayback`, our HLS proxies | same proxies; mpv plays live HLS | M |
| Downloads | local HLS | unchanged (mpv can also play them) | none |

The surface already exists: `EnhancedVideoSurface` (`App/VideoEnhancement.swift`) puts an
`AVSampleBufferDisplayLayer` over the picture on iPhone, iPad, Mac and Apple TV. The mpv output can draw into the same
kind of layer.

## Recommendation: a second engine, chosen per file

A full switch would make some users' playback worse: Dolby Vision TVs would lose Dolby Vision, receivers would lose
Atmos, and AirPlay would lose video. Plain HLS and MP4 sources, which are most of what people watch, gain nothing.
So:

1. **`PlayerEngine` protocol.** Move what the UI needs out of `PlaybackSession.player` (an `AVQueuePlayer`, used in
   about 90 places across `App/`): play, pause, rate, seek, current time, buffered ranges, tracks, events, frame tap,
   PiP source. AVPlayer is the first implementation, with no change in behaviour.
2. **Automatic choice** (`PlaybackSession.prepare`), using what `RemuxPlan` already knows:
   - **mpv** when the remux would have to *convert* video: an HDR or HLG picture on a display that refuses HDR
     (`Remux.refusesHDR`, `eligibleForHDRPlayback`, display matching), or a video codec AVPlayer can't decode.
   - **AVPlayer** for everything else: plain HLS/MP4, copy-only remuxes, Dolby Vision on a DV display, files with an
     Atmos track when the audio route passes it through, and whenever AirPlay is active.
   - A file that fails in one engine retries once in the other (the same pattern as `retryHDR`).
3. **Grow from there.** Error reports gain an `engine` field. If mpv proves better for more cases (for example
   YouTube VP9 instead of the VP9 → HEVC conversion, or DTS/TrueHD audio), widen the rule. A full migration stays
   possible later, behind the same protocol, once the tvOS UI and the gaps in the table are done.

## Building libmpv

- **Source.** Upstream mpv plus the AVFoundation video output (`video/out/vo_avfoundation.m`, about 1,300 lines,
  LGPL-2.1-or-later). It isn't upstream or in MPVKit; it comes from Streamyfin's MPVKit fork
  (`streamyfin/MPVKit`, tag `0.41.0-av5`, patch `0004-avfoundation-video-output.patch`). We would carry that patch
  and its updates ourselves. MPVKit's other patches (tvOS AVFoundation audio output, AudioUnit channel layouts) are
  also needed.
- **One FFmpeg.** TVMedia already links FFmpeg n8.1.3 statically (`Scripts/build-apple-ffmpeg.sh`). MPVKit ships
  its own FFmpeg, and two copies in one binary clash. So libmpv should be built against **our** FFmpeg, which then
  needs libavfilter, libswresample and more decoders, plus libplacebo (mpv requires it). Network protocols can stay
  off: mpv reads through our loopback servers (`HLSProxy`, `RemuxServer`) or mpv's `stream_cb` API on top of
  `CloudByteStream`, so drive headers, sign-ins and link renewal keep working unchanged.
- **License.** The app is GPL-3.0, so either an LGPL or a GPL mpv build is allowed. An LGPL build (`-Dgpl=false`)
  matches how FFmpeg and libass are shipped today. `Docs/THIRD_PARTY_NOTICES.md` and `Vendor/` get mpv, libplacebo
  and the patch.
- **Size and memory.** The size added to each app has to be measured in phase 0. mpv's demuxer cache must be capped
  (`demuxer-max-bytes`, `demuxer-max-back-bytes`): low-memory crashes are a priority on the Apple TV and older
  iPhones.

## Phases

| Phase | What | Done when |
|---|---|---|
| **0. Spike** | Build libmpv + `vo_avfoundation` against our FFmpeg for tvOS, iOS and macOS. Debug flag `-qaEngine mpv` plays a file into `EnhancedVideoSurface`. | On 客厅 in SDR mode: a 4K HDR10 film at 24 fps **and** 60 fps play at 4K without dropped frames; seek wait, first-frame time, peak memory, CPU/GPU and heat measured against today's remux path. Same check on Jo32iPhone and the Mac. App size change known. **Go/no-go for the rest.** |
| **1. Engine protocol** | `PlayerEngine`, AVPlayer behind it. | All platforms behave as before; existing tests and UI tests pass. |
| **2. iPhone, iPad, Mac** | mpv engine with the automatic choice; PiP, Now Playing, subtitles, speed. | HDR on an SDR Mac screen plays at full size; no regressions in the QA rigs. |
| **3. Apple TV** | Our own transport bar for mpv playback: Siri Remote scrubbing, info tabs, the existing menus, Skip Intro, live mode. Follows the TV glass style. | Side-by-side with AVPlayerViewController on 客厅, UI tests pass with the Siri Remote driver. |
| **4. Parity** | Frame tap for Smooth Motion / Sharper Picture / AI upscaling, scrub preview, next-episode prefetch, Dolby Vision P5 reshaping on mpv frames. | Every row in the table above is either done or deliberately kept on AVPlayer. |
| **5. Widen** | Error reports per engine; move more cases to mpv where the numbers say so. | Owner decides on a full migration with data. |

Phase 0 is small and answers the main question; phases 1 and 3 are the large ones.

## Risks

- **Two engines to test.** Every player change has to be checked in both. The protocol keeps the UI shared, and the
  QA rigs gain an engine flag.
- **A patch we maintain.** `vo_avfoundation` is not upstream. If Streamyfin stops updating it, mpv updates are on us.
- **Things mpv can't do on Apple platforms:** Dolby Vision output, Atmos passthrough and AirPlay video. The automatic
  choice keeps those on AVPlayer, so users don't lose them, but those cases don't get the mpv benefits either.
- **tvOS feel.** Our transport bar has to feel as good as Apple's with the Siri Remote, or TV users will see it as a
  downgrade.
- **Memory and heat** on older devices with 4K software decoding (VP9 or AV1 without a hardware decoder). Phase 0 has
  to measure them.

## Decisions needed

1. **Hybrid (recommended) or full replacement?** Full replacement loses Dolby Vision output, Atmos passthrough and
   AirPlay video for everyone.
2. **One FFmpeg for TVMedia and mpv** (recommended), built by our own script, or MPVKit's prebuilt libraries with
   TVMedia moved onto them?
3. **Apple TV transport bar:** match Apple's look closely, or use the app's own glass player style?
4. **A visible setting** (Settings › Playback › Player Engine: Automatic / AVPlayer / mpv)? It's a UI change, so it
   needs the owner's OK; without it the choice stays automatic, with a debug flag for QA.
