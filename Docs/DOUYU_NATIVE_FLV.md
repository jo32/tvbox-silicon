# Native Douyu HTTP-FLV playback test

This is an experimental test fixture, not a built-in source release. `Fixtures/douyu-native.js` uses the native source API to sign in with a Douyu QR code and request the PC HTTP-FLV stream. `Fixtures/douyu-native-test.json` points to this branch's script for an import test. It contains no account credentials; the signed-in cookie stays in Yingxia's account storage.

## Why the host change is needed

For a resolved native live room, `PlaybackView.prepare` previously passed a `.flv` URL to `Remux.httpSource`. That path probes `Range: bytes=0-1`. A Douyu CDN replied `200 OK` instead of `206 Partial Content`; the range connection was cancelled, then `FLVLive.open` made a second GET of the **same signed URL**. That second connection ended after a few hundred kilobytes. The established 2.0.36 live plugin calls `FLVLive.open` directly and bypasses the range probe.

The test subscription explicitly enables `directFLV` for `douyu-live`. The host takes the direct `FLVLive` route only when an opted-in native Douyu room resolves to an HTTP(S) `.flv` URL. Native platforms without that opt-in, installed plugins, HLS and ordinary FLV files retain their existing routes. `FLVLive.NotFLV` falls through to the existing path unless playback was cancelled. Other errors follow the existing room failure handling.

## Reproduction evidence (2026-12-03)

- Native PC `rate=0`, fresh signed URL, direct GET: 130 seconds, 57,290,993 bytes; FFprobe reported 2560×1440 at 60 fps, and FFmpeg decoded 7,980 frames through 02:13.08.
- The exact script attached to this PR was checked again: a fresh direct GET ran for the full 15-second limit, received 30,081,525 bytes, and FFprobe reported H.264 at 2560×1440 and 60 fps.
- Same signed URL after a range probe: the CDN answered 200 to the probe; the subsequent GET ended after 395,959 bytes in 274 ms. An earlier attempt ended after approximately 212–443 KB. The failure occurs after URL resolution and authentication, during the host's connection sequence.
- Native mobile HLS returned 1280×720 at 30 fps despite an “original 2K60” label. PC converted HLS segments returned 404. Neither is a high-quality workaround.

## Cross-platform checks (2026-12-04)

The published Bilibili, Huya, Douyin and Douyu native scripts each returned an HLS sample that FFmpeg decoded for 120 seconds. Sampled video was 720p30 for signed-out Bilibili, 1440p at about 60 fps for Huya, 1088×1920 for Douyin's top tier and 1080p30 for one official Douyu room. The official Douyu script served 720p30 in room 9999 at `rate=0`. A second Huya room ended early on one run and returned HTTP 403 on retry. These checks exercised CDN delivery and decoding outside Yingxia.

In room 9999 the QR sign-in PC FLV script received 44,558,357 bytes on a fresh GET over 25 seconds. Reopening that URL ended after 336 ms. A fresh URL probed with `Range: bytes=0-1` answered 200. After cancellation, a GET using that URL ended after 622,978 bytes in 214 ms. These results support the opt-in for this source.

## Author validation

1. Build the PR branch for iPad. Import and enable `Fixtures/douyu-native-test.json` as a Yingxia sources subscription. Sign in by QR code on the test device. When using an existing test subscription, use `Fixtures/douyu-native.js` and set `directFLV: true` on its native Douyu platform entry.
2. Open a live Douyu room and select the original PC quality. Confirm sustained playback beyond two minutes and inspect the decoded resolution and frame rate, not just the quality label.
3. Switch quality, stop and reopen, and verify that the 2.0.36 plugin and a seekable FLV file still play.

The fixture logs room ID, requested/returned rate, CDN code, and CDN hostname. It does not log cookies, signatures, or signed playback URLs. A new iPad test package is intentionally deferred until real native HD playback is confirmed.
