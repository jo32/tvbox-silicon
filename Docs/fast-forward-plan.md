# Fast forward at 3× and 4×: a plan

Today the player holds every stream it can't fast-forward at 2× (`PlaybackSpeed.withoutFastForward`), because
above 2× AVPlayer stops decoding frames in order and starts scanning. That cap stopped the slideshow (#2550,
#2679) but it also took 3× and 4× away from streams where another player manages them, and the residual drift
in #2601 is still open. This document sets out where a real 3× and 4× can come from, and what each route costs.
It proposes work; none of it is implemented yet.

## Why 2× is where AVPlayer stops

At rates up to 2.0 AVPlayer decodes every frame and the audio is time-stretched to match, so picture and sound
stay together. Above 2.0 it treats the rate as a *scan*: it shows the keyframes it can find and discards the rest.
For a media playlist that carries an I-frame playlist this is exactly right — Apple's trick-play design. For one
that doesn't, AVPlayer has to drop what it has buffered, fetch segments again and show a few frames a second,
which is the slideshow in #2550 and #2679.

`AVPlayerItem.canPlayFastForward` reports exactly that: for HLS it is true when the media playlist's master
advertises an I-frame playlist, and false otherwise. [PlaybackSpeed.swift](../Sources/TVCore/PlaybackSpeed.swift)
turns "false" into a 2× ceiling in `followSpeedLimit()`
([PlaybackView.swift](../App/PlaybackView.swift)). So the ceiling is not a property of the file or the link; it
is a missing index.

## What Apple asks for

An I-frame playlist is a media playlist tagged `#EXT-X-I-FRAMES-ONLY` whose segments each hold one I-frame,
addressed by byte range, and declared in the master playlist as a separate rendition:

```
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:4
#EXT-X-PLAYLIST-TYPE:VOD
#EXT-X-I-FRAMES-ONLY
#EXTINF:4.00000,
#EXT-X-BYTERANGE:81234@1048576
video-0.m4s
...
#EXT-X-ENDLIST
```

```
#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1200000,CODECS="hvc1.1.6.L120.90",URI="iframes-0.m3u8"
```

Once that is in the master, `canPlayFastForward` is true, the ceiling lifts on its own (no change to
`PlaybackSpeed`), and AVPlayer jumps keyframe to keyframe at 3× and 4× instead of re-fetching and scanning.
Whether the sound keeps playing at those rates is part of what step 3 measures.

## Where we can produce one

### 1. Repackaged files (`Remux`) — cheap, do this first

This is the case where we already hold everything the playlist needs:

- `RemuxSession` reads the file's keyframe index (`tvm_keyframes`) and builds segments from keyframe to keyframe
  (`RemuxPlan.segmentBounds`, at least 4 s);
- each segment is produced by our own muxing step (`<track>-<segment>.m4s`), so the size and offset of the
  first sample written into it are available where it is written — the I-frame;
- `RemuxPlan.masterPlaylist` and `mediaPlaylist` already emit the rest of the HLS.

So an I-frame playlist can be produced while muxing, with no extra reads of the source: one entry per segment,
`EXT-X-BYTERANGE` set to the first sample's size at its offset in the segment. The serving side addresses
segments by `<track>-<segment>.m4s` already (`Remux.swift`), so the range is a matter of answering that request
from the offset rather than from the start — to be confirmed against the server's range handling while
implementing.

Cost: small, contained in `RemuxPlan` (master and an `iframes-<track>.m3u8`) and `RemuxSession` (keep the offset
of each segment's first sample). Granularity is one keyframe per segment, i.e. the same 4 s the seek bar already
lands on — which is all trick play needs.

Caveats: only for a copied video track (`mode == .copy`), and only when the index listed every keyframe — the
x264 intra-refresh case is already excluded by `RemuxPlan` for the same reason.

### 2. DASH (`DashStreams`) — possible, but the index has to be read

The playlists are ours, but they are built from each file's `sidx` alone, which gives fragment offsets and
durations, not sample sizes. An I-frame playlist needs, per fragment, the byte range of its first sample, i.e. the
`moof`/`traf`/`trun` sample table — a small read at the head of each fragment (typically a few KB).

Options, in order of preference:

1. **Lazily, only when the viewer asks for more than 2×.** Fetch the head of each fragment with a bounded
   concurrency, build the playlist, then tell the item the ceiling is gone. A 2 h Bilibili video at ~4 s
   fragments is ~1800 small requests; that has to be measured before it is promised.
2. **Opportunistically**, by keeping the `moof` of each fragment the player already fetched — true only where we
   serve the bytes ourselves, which on the Mac we do for HLS but not for `tvbox-dash://`.
3. **Not at all** for now, and keep the 2× ceiling on DASH while route 1 ships.

### 3. Sources that ship their own m3u8

If the link has no I-frame playlist there is nothing to index without copying the bytes ourselves; a proxy would
have to fetch every segment to find keyframes. This is where the custom renderer (below) is the only answer, and
it is out of scope for a first step.

## What this does to the drift in #2601

The drift is reported while playing *faster than the chosen speed*, on Bilibili (DASH), where the player is in
the scan path. A stream that plays rather than scans does not have two clocks to drift apart: AVPlayer stretches
the audio to the same rate as the picture. So route 1 and route 2 are expected to help #2601 as well — but that
is a hypothesis to measure, not a claim: `-qaRateLog` prints the rate, dropped frames and buffer once a second,
and `AVPlayerItem.accessLog().numberOfDroppedVideoFrames` is the number to watch at 3×.

## The alternative we are not proposing

A player that decodes frames itself and presents them on its own clock — `AVPlayerItemVideoOutput` into
`AVSampleBufferVideoRenderer`, audio through `AVAudioUnitTimePitch` — plays any rate the device can decode, which
is what mpv, VLC and Infuse do. We already use that machinery for smoothing
([VideoEnhancement.swift](../App/VideoEnhancement.swift)) and FFmpeg is already bundled. What it costs is
everything AVKit gives for free: Picture in Picture, AirPlay, HDR and Dolby Vision handling, subtitle styling,
the system's own playback controls, and the Mac's separate player window. That is a project, not a patch, and it
should not start until the cheap half of route 1 is measured.

## Steps

The first experiment (#3205, `-qaIFramePlaylist 1`, debug builds only) lists whole segments rather than byte
ranges, which needs no sample offsets. If AVPlayer scans those smoothly, steps 1 and 2 can keep that form.

1. `RemuxPlan`: build `iframes-<track>.m3u8` from the segment table and declare it in `masterPlaylist` with
   `EXT-X-I-FRAME-STREAM-INF`; keep the first sample's offset and size per segment in the plan.
2. `RemuxSession`: pass those offsets through when writing segments; add a unit test that parses the two playlists
   and checks every byte range lies inside its segment and starts with an I-frame (`Tests/TVCoreTests`).
3. Measure on a real MKV: `canPlayFastForward` after the item is ready, and dropped frames at 3× and 4× with
   `-qaRateLog`.
4. Only then decide on DASH: measure how long the per-fragment `moof` reads take for a typical episode, and
   whether they can be done lazily when 3× is chosen.
5. `PlaybackSpeed`: no change expected on the remux path — the ceiling lifts because the item says it can fast
   forward. Keep the 2× ceiling for everything else until its own route is measured.

## Risks

- A wrong byte range makes the item fail to play at all, which is worse than 2×. The I-frame playlist must be
  validated against the segments it points at before it is offered to AVPlayer, and dropped entirely if it isn't.
- Some sources may still scan if their variant is picked from a master without the I-frame rendition; the ceiling
  is per item, so a wrong master shows up as "3× still stutters", not as a crash.
- Repackaged files with a copied track are the common case, but MKV files converted frame by frame (HEVC 4:2:2,
  VP9, BVC2) are re-encoded into segments whose first sample is still an I-frame, so the same approach applies;
  it just needs the same test.

## 中文摘要

现在 3×、4× 被锁在 2×，不是源的问题，而是 AVPlayer 在 2× 以上需要一份 I 帧索引（`EXT-X-I-FRAMES-ONLY`）：
有它就逐关键帧快进、音画同速；没有就只能"扫帧"，也就是大家看到的幻灯片。映匣自己生成 playlist 的两类流
（转封装 MKV、DASH）里，转封装这一类的关键帧位置和分片字节布局本来就在手里（`RemuxPlan`/`RemuxSession`），
补一份 I 帧 playlist 几乎是零成本；DASH 需要逐分片读 `moof`，要先量成本；源站直给的 m3u8 没有索引，只能靠
自建渲染管线（成本是 PiP、AirPlay、HDR 这些 AVKit 白拿的能力）。所以正确的说法不是"Apple 做不到"，而是
"能做的部分我们还没做"。
