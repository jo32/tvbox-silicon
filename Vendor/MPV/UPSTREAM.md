# mpv and libplacebo

`Scripts/build-apple-mpv.sh` builds libmpv for the second player engine (`Docs/mpv-player-plan.md`) from
unmodified upstream sources plus the patches in `patches/`, and links it statically. `MPV.xcframework` links to
the script's output in `build/MPV/`.

| Library | Version | Commit | License |
|---|---|---|---|
| [mpv](https://github.com/mpv-player/mpv) | 0.41.0 | `41f6a645068483470267271e1d09966ca3b9f413` | LGPL-2.1-or-later (built with `-Dgpl=false`) |
| [libplacebo](https://code.videolan.org/videolan/libplacebo) ([GitHub mirror](https://github.com/haasn/libplacebo)) | 7.360.1 | `cee9b076f2c63104ccfd497fa79c39a867293ec4` | LGPL-2.1-or-later |

libplacebo is built without Vulkan, OpenGL, Direct3D, shaderc, glslang or lcms2: mpv needs only its colour and
Dolby Vision metadata code. mpv links against the app's own FFmpeg (`Vendor/FFmpeg`) and libass (`Vendor/LibASS`).

## Patches

Taken unchanged from Streamyfin's MPVKit fork, [`streamyfin/MPVKit`](https://github.com/streamyfin/MPVKit) tag
`0.41.0-av5`, `Sources/BuildScripts/patch/libmpv/` (LGPL-3.0 repository; the patched mpv files keep mpv's
LGPL-2.1-or-later headers):

| Here | Upstream file | What it does |
|---|---|---|
| `0001-avfoundation-ao-tvos.patch` | `0003-enable-avfoundation-ao-tvos.patch` | Builds the AVFoundation audio output (`AVSampleBufferAudioRenderer`) on iOS and tvOS. |
| `0002-avfoundation-video-output.patch` | `0004-avfoundation-video-output.patch` | Adds `vo_avfoundation` (Alex Kim): decoded frames, VideoToolbox ones without a copy, go to an `AVSampleBufferDisplayLayer` with their colour tags, so the system shows HDR or maps it to SDR, and picture in picture works. |
| `0003-audiounit-clamp-hw-channel-layout.patch` | `0005-audiounit-clamp-hw-channel-layout.patch` | Keeps the AudioUnit output's channel layout within what the route can take. |
| `0004-audiounit-stereo-when-layout-unavailable.patch` | `0006-audiounit-stereo-when-layout-unavailable.patch` | Falls back to stereo when the route reports no layout. |

Our own patches:

| Here | What it does |
|---|---|
| `0005-vo-avfoundation-arc-build.patch` | `vo_avfoundation.m` needs ARC, but the rest of mpv's Objective-C is manual retain/release, so `meson.build` compiles that one file into a small static library with `-fobjc-arc` and links its objects into libmpv. The window ID is cast to the layer through `void *`, which ARC accepts. `osdep/utils-mac.c` (CFString helpers the audio and video outputs use) is also built when cocoa is off. |
| `0007-stream-cb-unlink-cancel-before-close.patch` | `stream_cb` closes a `yingxia://` stream by calling our `close_fn`, which frees the reader, while the stream's cancel hook still points at it until mpv frees the stream. A stop on the player thread in between called `cancel_fn` with the freed reader (SIGSEGV in `objc_msgSend` under `mp_cancel_trigger`, 1.8.55). The patch unlinks the hook first and zeroes the stream's private data. Upstream master has the same code. |

Backported from upstream mpv (commits after v0.41.0, combined into one patch):

| Here | Upstream commits | What it does |
|---|---|---|
| `0006-coreaudio-unregister-hotplug-on-init-failure.patch` | [`af067b5ea8e5`](https://github.com/mpv-player/mpv/commit/af067b5ea8e5fe396ebd9d3f895e51a7e75b3c09), [`c5d391adba7b`](https://github.com/mpv-player/mpv/commit/c5d391adba7bd024954d0df1e0405f5749f4d4ca) | The Mac's CoreAudio output registers its device listeners only after the audio unit works, and cleans up when init fails. In 0.41.0 a failed init left the listeners pointing at a freed output, so the next audio device change crashed the app in `hotplug_cb` → `mp_msg`. Drop this patch when mpv moves past 0.41. |

mpv is configured with `-Dgl=disabled`: `gl` is the only feature that stays on with `-Dauto_features=disabled`, and
without a GL output it stops the configure step.

The build script also removes three unused libplacebo includes from `vo_avfoundation.m` (Vulkan headers that a
build without Vulkan doesn't have). MPVKit's other patches (MoltenVK context, Swift build) are for outputs this
build leaves out.
