# FFmpeg

Upstream: https://github.com/FFmpeg/FFmpeg, tag n9.1 (commit `74e4393595cf2b5857f0da925c4e0dd74ea306e5`),
LGPL-2.1-or-later as built here (`LICENSE`). No GPL or nonfree parts are enabled.

Nothing of FFmpeg is committed. `Scripts/build-apple-ffmpeg.sh` clones that tag, checks the commit, and builds
unmodified sources into one static library per platform (macOS arm64 + x86_64, iOS, tvOS and their simulators):
the demuxers, MP4 muxer, parsers and decoders listed in the script, AudioToolbox's AAC encoder and
VideoToolbox's H.264/HEVC encoders and hardware decoders, zlib from the SDK, dav1d, and nothing else (no network, programs, filters or
devices). `FFmpeg.xcframework` here is a link to the build in `build/FFmpeg/`.

It also holds dav1d (https://code.videolan.org/videolan/dav1d, tag 1.6.0, commit
`fea5342874fecce9020b0580073962b1e4999b15`, BSD-2-Clause, `LICENSE.dav1d`): FFmpeg's `libdav1d` decoder, for AV1 where
the device has no AV1 hardware. The script clones and checks it the same way and builds it unmodified with Meson.

`Sources/TVMedia` is this project's code on top of it: it repackages files AVPlayer can't open as fragmented MP4
for HLS (`Docs/mkv-playback-plan.md`).
