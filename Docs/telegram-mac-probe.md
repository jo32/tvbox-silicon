# Mac Telegram video probe

This development tool reads public channel and supergroup messages using a personal Telegram account,
independently of the anonymous `t.me/s/…` source. It does not yet change the Yingxia app.
It does not send messages or automatically join channels.

## Run

From the repository root:

```sh
python3 -m venv .venv-telegram
.venv-telegram/bin/python -m pip install -r Scripts/telegram-probe-requirements.txt
.venv-telegram/bin/python Scripts/telegram-probe.py --channel guomantg
```

On the first run, enter your developer application `api_id` and `api_hash`
from <https://my.telegram.org>, then your personal phone number, Telegram login
code and two-step verification password if enabled. Enter these only in your local
terminal. Subsequent runs reuse the local configuration and account session.

The tool prints a local browser URL after scanning the latest 200 messages. Open
that URL to choose a video. Keep the terminal running. Stop with Ctrl+C.
Browser playback requires FFmpeg with the libx264 and AAC encoders. The playback
page converts the original stream to fragmented H.264/AAC MP4 on demand. This
prototype's converted stream does not support arbitrary seeking. Its original
media URL still supports byte-range requests and can be used in IINA/VLC.
Only one browser conversion runs at once, and closing playback terminates its
FFmpeg process. Media is piped through memory rather than saved as a complete file.
Shutdown drains the converter's stdout pipe while terminating it; waiting for a
process with an unread full pipe can otherwise keep the playback slot occupied.
If direct connections do not work, specify your local proxy port, for example:

```sh
.venv-telegram/bin/python Scripts/telegram-probe.py --channel guomantg --proxy socks5://127.0.0.1:7890
```

The port is an example: use the actual SOCKS/HTTP port from your proxy app.
`TG_PROXY` can also supply the proxy URL. System HTTP proxy variables are not used.
Change `--limit 1000` to scan more messages; this is a message limit, not a video limit.
Only directly attached videos and recognizable video documents are listed. External
links, comment threads, series grouping and older-page navigation are not implemented.

## What to verify

For a finite download-only measurement, stop the web tool before running:

```sh
.venv-telegram/bin/python Scripts/telegram-probe.py --channel guomantg --download-check 11442 --check-mib 2
```

This reuses the local account session and reads at most 2 MiB in serial blocks,
without HTTP, FFmpeg or saving video files. Output includes each file RPC's method,
offset, limit, elapsed time and error type, without authorization payloads. Flood
waits are surfaced rather than silently slept through. `--block-kib 64` compares
smaller blocks; `--no-updates` compares the earlier InvokeWithoutUpdates path.
`--workers 3` compares parallel 512 KiB reads. When the message includes duration,
the result also reports its average required MiB/s for comparison with throughput.
Do not run multiple tools concurrently against the same account session file.

1. Confirm that the channel video list loads, and compare a few message IDs with Telegram.
2. Play a video and check that it starts before the whole file is downloaded.
3. Seek near the end and back to the beginning; check audio and progress.
4. Stop playback and select another video.

The bridge implements single HTTP byte ranges, including suffix requests, and streams
Telegram file chunks with bounded per-request memory and at most three active HTTP requests.
Each media request prefetches up to three 512 KiB blocks in parallel and yields them in
file order. Stopping playback cancels its outstanding block reads. This replaces serial
64 KiB reads that paid one Telegram request round trip for every small block.
It does not retain a complete media file or implement a shared cache. Each request refreshes
the message's file reference. A transport failure stops that response; retry playback.
The browser's codec support still applies. For unsupported formats, copy the displayed
local media URL into IINA or VLC's network-stream dialog. The URL works only while the
tool runs. These checks do not establish AVPlayer or physical Apple TV compatibility.

If playback stays loading, keep the terminal running and click the playback page's
“检测视频数据” link. It reads only one 64 KiB chunk, reports elapsed time and file
metadata, or an error type. Playback logs show requested ranges and first-chunk timing;
individual chunk reads time out after 45 seconds. Ctrl+C stops the media service:
restart the tool and open its newly printed URL before testing again.
Timeout diagnostics include the names of the awaited coroutine functions, without
their local variables or protocol payloads. This distinguishes waiting for a borrowed
data-center connection from waiting for a file RPC. Playback now waits for the first
64 KiB chunk before sending successful HTTP headers; a first-chunk timeout returns
HTTP 504 rather than an empty successful video response.
Telegram's MIME label is not trusted as a container signature: a file marked
`video/mp4` may actually contain Matroska/HEVC. The diagnostic result includes
`detected_mime_type`; the original response detects MP4/Matroska from its first bytes.

## Local data and logout

`.telegram-dev/config.json` stores application credentials; `.telegram-dev/account.session`
stores the account session. The directory is private to the OS user and ignored by Git,
as is `.venv-telegram`. Do not share these files. The server binds only to `127.0.0.1`
and uses a random URL path for each run. It has no public hosting or remote login service.

To revoke this tool's account session:

```sh
.venv-telegram/bin/python Scripts/telegram-probe.py --logout
```

You can also terminate the session in Telegram Settings → Devices.
Application credentials remain locally for the next login.

## Offline checks

```sh
.venv-telegram/bin/python Scripts/test-telegram-probe.py
```

These exercise byte-exact HTTP seeking with a fake Telegram transport, including
unaligned offsets, suffixes, HEAD and invalid ranges. Actual Telegram access and
codec playback require the manual steps above.

## Next integration

After account access and seeking are verified, add a native client/account layer
(TDLib), map channel/message identity into TVCore catalog responses, and connect the
file reader to the app's playback resource loader or local media server. The existing
anonymous Telegram source can remain available for channels with a public web preview.

## Recorded checks: 2026-11-29

With the existing local user session, `guomantg/11442` on file DC 5:

- Serial 512 KiB reads fetched 2 MiB in 12.273 seconds, including initial connection.
- The earlier InvokeWithoutUpdates path also completed 2 MiB (18.676 seconds).
  These samples do not establish that the wrapper caused the earlier timeouts.
- Three-way prefetch fetched 4 MiB in 10.200 seconds including startup (0.392 MiB/s).
  The file's average required rate from its size/duration was 0.075 MiB/s.
- The full Telegram → original range server → FFmpeg compatibility conversion →
  decoding path completed 90 seconds, 2158 frames, audio included, zero dropped frames.
  The decoder reported 11.4x after startup; this excludes the initial connection/probe wait.
  One source transfer progress sample was 0.51 MiB/s.
- Stopping the decoded stream released the converter. A regression test covers the
  full-stdout-pipe shutdown deadlock. The suite passed 23 tests, including real-sample
  MKV conversion, bounded read ordering/cancellation, and download diagnostics.

These are sampled transport/decoder checks, not browser UI or full-episode playback
verification. Initial data-center setup and Matroska tail probing still add startup delay.
