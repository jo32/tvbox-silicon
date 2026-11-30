# Telegram account source integration

## Reused implementations

- [TDLibKit](https://github.com/Swiftgram/TDLibKit), pinned to commit
  `72f8e593c4dc4c122b5af394160686aa615f3a0e`, supplies the generated Swift API,
  response dispatch and update receiver. Its matching TDLibFramework binary is
  resolved at `1.8.71-18f0716b`. TDLib supplies authentication, network connections,
  file downloads and its disk cache.
- [iDuanJu](https://github.com/my-name-is-alan/iDuanJu), commit `2fe0b49`,
  supplies `TDLibStream.swift` directly (GPL-3.0), including `TDStreamSession`,
  oldest-waiter scheduling, download windows, prefix checks and cancellation.
  Its `TDLibKitEngine` streaming adapter is ported to `TelegramAccount`.
  `TelegramRangeReader` only adapts lifecycle and cancellation; it no longer
  reads physical cache files or implements a separate download scheduler.
- Yingxia's existing `RemuxSource`, `Remux` and AVPlayer provide format detection,
  repackaging, decoder selection, HLS segments, playback controls and seeking.
  No browser or external FFmpeg process is used by this native path.

The earlier Python/browser probe remains a diagnostic tool. It is not a dependency
of the app or its Telegram source.

## Application flow

Settings → Accounts → Telegram signs in the viewer's own account (phone/code,
two-step verification, or QR). Add a public `https://t.me/<channel>` subscription
normally. An authorized session reads message history through TDLib, mapping both
`messageVideo` and video documents into the existing TVBox catalog response.
Anonymous web-preview reading is retained when not signed in. Refresh the source
after signing in if its previous result was cached.

The catalog saves chat/message identity in a `yingxia-telegram://video/…` playback
address. Opening it resolves a current TDLib file ID, creates a `TelegramRangeReader`,
and passes it to the existing remuxer. Session-local file IDs are not persisted in
favorites or history. iDuanJu's session maintains a 16 MiB read-ahead download
window. Downloaded-range tracking and reads use TDLib APIs, including
`getFileDownloadedPrefixSize` and `readFilePart`. Missing downloaded files left
by Simulator container relocation are invalidated through TDLib `deleteFile`
before downloading again. Cancelling playback cancels pending reads. Cache
optimization targets 2 GiB when no native Telegram playback is active, with a short
immunity period; a new playback waits for active optimization to finish.

## Developer configuration

End users only sign into their account. Application credentials are configured by
the developer at build time, not requested in the login screen:

```sh
python3 Scripts/configure-telegram-native.py
xcodegen generate
```

The script reads the existing ignored `.telegram-dev/config.json`, or the local
`TELEGRAM_API_ID` / `TELEGRAM_API_HASH` environment variables, and writes the ignored
`Config/Telegram.local.xcconfig` with user-only permissions. It never prints values.
`Config/Telegram.xcconfig` optionally includes that local file. The generated app
Info.plist receives the application ID/hash via build settings. Other developers
configure their own application credentials. Release builds must provide them in
the build environment or local configuration.

TDLib's native session is separate from the Python probe's Telethon session: the
first native app launch requires a new account sign-in. Native database/files are
under Application Support/<bundle identifier>/Telegram; the database encryption
key is generated and stored in Keychain. Raw TDLib logging is disabled. Account
sign-out is handled by TDLib. The Mac app sends `close` on termination.

## Verification and current limits

The independent `Packages/Telegram` module can compile without the app's FFmpeg,
libass, Java, Node and Python build products:

```sh
swift test --package-path Packages/Telegram --scratch-path .build/telegram-native
```

The port's tests use iDuanJu's mock TDLib source and cover exact bytes across
unaligned/tail/seek reads, cancellation releasing the oldest waiter, preserving
downloaded parts and avoiding repeated restarts of a queued window. Simulator
builds use the installed Xcode and `Scripts/run-telegram-simulator.sh`.
Live Telegram playback remains subject to verification; passing mock tests is
not evidence that a real video plays or seeks smoothly.

The login screen currently handles phone, login code, password and QR states. Email,
registration and login-purchase states are reported as unsupported instructions.
Automatic series grouping, linked-channel comment episodes and offline download
integration are outside this change.

## iDuanJu port verification (2026-11-29)

`TDLibStream.swift` is byte-for-byte upstream after the added provenance header.
The port built and was installed in the iPhone 17 Pro Simulator. Three mock-source
regressions passed. An automatic `qaPlayURL` run of guomantg message 12077498368
reported AVPlayer ready, AVC 1920×816 playable, decoded picture and AAC speaker
audio after about 38 seconds. Later playback buffered: measured HTTP delivery was
about 63–79 kB/s against about 493 kB/s required. This is not smooth-playback
validation. A separate resume-at-120-seconds run did not reach playback during
the observation window (last stage: resolving playback message); seek remains
unverified. No network/proxy cause has been established by these measurements.
