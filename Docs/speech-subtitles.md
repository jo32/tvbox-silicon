# Generate Subtitles (speech to subtitles)

Issues #6337 (Rex Player-style AI subtitles: a small local model transcribes the dialogue, an LLM translates it) and
#6380 ("add subtitles automatically"). This page is the research behind the feature, how it is built, what was
measured, and what the owner still has to do.

## Short answer

- **Model:** SenseVoice-Small (int8, 240 MB download) with the Silero voice-activity detector, run through
  sherpa-onnx, which the app already links for Read Aloud. It hears Mandarin, Cantonese, English, Japanese and Korean
  and tells them apart by itself. On the test clip it got every English sentence right and 1–4% character error in
  Chinese, Japanese and Korean, about 20–40 times faster than real time.
- **Where:** iPhone, iPad and Apple-silicon Macs. **Not on Apple TV** (there is no ONNX Runtime for tvOS; see below)
  and not on Intel Macs (sherpa-onnx is built for arm64 only, as for Read Aloud).
- **How:** the app decodes the video's sound itself with its own FFmpeg, ahead of the playhead, from the same bytes it
  plays (file, web address with byte ranges, cloud drive stream, HLS). So it works the same in AVPlayer, mpv and
  AetherEngine. Lines become an ordinary subtitle file in the player ("Generated (Japanese)"): subtitle style, delay,
  secondary subtitles and Translate all work on it.
- **Owner decisions:** the SenseVoice model licence (FunASR Model License 1.1) needs a look before the model is
  published; the model must be uploaded to the CDN (steps at the end). Until then the menu item shows, and the sheet
  says the model isn't available for download yet.

## Options compared

| Option | Platforms (app minimums: iOS 17, macOS 15, tvOS 17) | zh / en / ja / ko | Speed | Memory | Download | Licence |
|---|---|---|---|---|---|---|
| **SenseVoice-Small int8 via sherpa-onnx** (chosen) | iOS, iPadOS, macOS (arm64). No tvOS build of ONNX Runtime. | Measured here: en 0%, zh 1.2%, ja 0–3.6%, ko 0–2.3% CER. Upstream: AISHELL-1 CER 2.96 vs Whisper-large-v3 5.14. Korean spacing is the model's word pieces (see Limits). | Measured: RTF 0.027 (4 threads) – 0.048 (2 threads) on an M5 Mac; upstream 70 ms per 10 s on a GPU. Non-autoregressive, so no hallucinated loops. | ~540 MB once loaded, 570 MB peak (process footprint) | 240 MB (model 239 MB + tokens 0.3 MB + VAD 0.6 MB) | Model: FunASR Model License 1.1 (custom, see Licences). sherpa-onnx Apache-2.0, Silero VAD MIT. |
| Whisper via WhisperKit (Core ML) | iOS 17+, macOS 14+; no tvOS target | Good en/ja/ko; zh weaker than SenseVoice and mixes simplified/traditional; hallucinates on music and silence | small: ~real time /3 on recent iPhones; large-v3-turbo needs the Neural Engine and a long first compile | small ~500 MB, turbo ~1.5 GB+ | tiny 75 MB, base 145 MB, small 480 MB, turbo ~800 MB (Core ML) | MIT (code and weights) |
| Whisper via whisper.cpp | iOS, macOS; would build for tvOS (plain C++ + Accelerate/Metal) but untested | as above | Metal on Mac fast; on iPhone small is ~1×–3× real time | similar to model size | same as above in ggml (q5 turbo ~550 MB) | MIT |
| MLX Whisper | macOS only (Apple silicon) | as above | fastest Whisper on a Mac | turbo ~1.6 GB | ~800 MB–1.6 GB | MIT |
| Apple SpeechAnalyzer / SpeechTranscriber | iOS/macOS 26+ only; headers don't mark it unavailable on tvOS 26, unverified | Apple's on-device model; good en, zh, ja, ko per locale; no automatic language choice (one locale at a time) | Fast, runs outside the app's memory | System-managed | System asset download | System; no third-party terms |
| SFSpeechRecognizer (on-device) | iOS/macOS; **unavailable on tvOS** | Older model; on-device support varies by locale; one locale | Real time-ish | Low | System | System |
| Qwen3-ASR 0.6B / FunASR Nano via sherpa-onnx | iOS, macOS | Strong zh; LLM-style decoder | Much slower than SenseVoice (autoregressive) | 880 MB int8 download, >1 GB in memory | 880 MB | Apache-2.0 |

Why SenseVoice: it is the only option that is accurate in all four languages at once, picks the language by itself
(films switch languages), is fast enough on a phone's CPU to stay minutes ahead of playback with two threads, needs
no OS 26, and runs on the sherpa-onnx the app already ships. Whisper is the fallback if the licence is a problem: the
same pipeline takes any sherpa-onnx offline model (Whisper small/turbo are one config change), at the cost of speed
on phones and weaker Chinese.

## How it works

### Getting the sound (`Sources/TVCore/SpeechAudio.swift`, `TVMedia.c` › Speech audio)

The engine's own sound is never tapped: AVPlayer, mpv and AetherEngine each hide it differently, and a live tap only
hears what has already played. Instead the app opens the episode a second time with its own FFmpeg (`tvm_speech_*`),
reads only the audio stream (every other stream is discarded), and resamples it to 16 kHz mono floats.

| What plays | Where the sound is read from |
|---|---|
| A file on the device (downloads, Files) | the file |
| A web address (MP4, MKV, WebM, FLV, TS…) | byte ranges through `Remux.httpSource` (the same reader as the repackager, with the source's headers). Servers without byte ranges can't be listened to. |
| A cloud drive (Quark, UC, AList, …) | `CloudStreams.source`, the stream the player reads |
| HLS (VOD) | the master's default audio rendition, else its lowest-bandwidth variant; segments are fetched and decoded one by one (AES-128 and fMP4 init sections handled) |
| Live streams | not offered (no end to listen ahead to) |

The source tried first is what the player opened when that is the video itself, else the episode's own address (the
player may be playing through the app's repackager or proxy on 127.0.0.1).

Times are on the player's clock: an MP4/MKV's first video timestamp is subtracted, HLS segments are placed by the
playlist's durations.

Cost: an MP4 or MKV read for its sound still reads its video bytes (they are interleaved), so listening ahead roughly
doubles the network use of that stretch; HLS with a separate audio rendition reads only the sound.

### Listening (`SpeechListener.swift`, `SpeechSubtitleGenerator.swift`)

- A dedicated thread (utility QoS, never the main thread) keeps a window of **150 seconds ahead of the playhead**
  listened to, in 6-second chunks, and waits when it is ahead. A seek outside what is done moves it to 1.5 s before
  the new place; stretches already listened to are never listened to again (`SpeechCoverage`).
- Silero VAD cuts the sound into utterances (≤ 8 s each, so lines time well); each utterance goes to SenseVoice with
  0.3 s of sound before it (the detector notices speech late, which otherwise loses the first word) and 0.15 s after.
- An utterance becomes one or more lines (≤ 18 wide characters or ≤ 42 Latin characters), split at sentence ends,
  then pauses, then words; its time is shared between them by length (`SpeechLines`).
- Two model threads on iPhone and iPad, four on a Mac (half the cores at most).
- Listening holds still while the iPhone/iPad app is in the background and goes on when it returns; it stops when the
  episode ends or another starts, and with Stop Generating.
- Too little memory left (`os_proc_available_memory` under 800 MB on iPhone/iPad): it doesn't start, and says why.

### Showing (`App/GeneratedSubtitles.swift`, `App/ExternalSubtitles.swift`)

The track is a SubRip document in the player's subtitle list, "Generated (Japanese)" ("Generated Subtitles" under
Automatic until something is heard). It grows twice a second at most while listening; a growing document keeps its
translation going (`SubtitleCues.grow`) instead of starting over. Subtitle style, delay, secondary subtitles and
Translate (on-device or Assistant, `AssistantSubtitles`) work as on any file.

### Keeping (`SpeechSubtitleCache`)

Each video's track is kept in Caches/GeneratedSubtitles (JSON, keyed by the episode of the title, or the address
without its query; per language), saved every 20 seconds of new lines, whenever listening catches up, and when it
stops. The next time the video plays, the track is on at once (only listed, when another subtitle is already on);
starting again goes on where listening stopped. The newest 300 are kept.

### Model download (`SpeechModel.swift`)

Same catalog and pattern as Read Aloud's Kokoro voice: `models.json` entry `sense-voice-small-int8`, kind `speech`,
files checked by size and SHA-256, the model in two parts joined on the device, Application Support/SpeechModels
(excluded from backup), resumable file by file. The sheet shows the size before downloading and bytes while it
downloads; Delete Speech Model frees the space.

## Measurements

Test clip: 79.5 s, 17 sentences made with macOS `say` (6 English, 5 Mandarin with Tingting, 3 Japanese with Kyoko,
3 Korean with Yuna), 1.2 s apart, muxed with ffmpeg as H.264+AAC MP4, H.264+AC-3 MKV and 6-second HLS. Character
error rate counts letters only (punctuation and spaces ignored). `TVBoxProbe --speech-subs`, release build, M5 Mac
(shared with other builds, so times vary run to run).

| Input | Threads | Listening time | RTF | Peak footprint | CER en / zh / ja / ko | Mean start error |
|---|---|---|---|---|---|---|
| MP4 file, Automatic | 4 | 2.1 s | 0.027 | 561 MB | 0 / 1.2 / 3.6 / 2.3 % | 0.09–0.26 s |
| MP4 file, Automatic | 2 | 3.7 s | 0.047 | 560 MB | 0 / 1.2 / 3.6 / 2.3 % | same |
| MKV file (AC-3) | 2 | 3.8 s | 0.048 | 558 MB | 0 / 1.2 / 0 / 0 % | 0.18–0.26 s |
| MP4 over HTTP (byte ranges) | 2 | 3.8 s | 0.048 | 564 MB | 0 / 1.2 / 3.6 / 2.3 % | same as file |
| HLS over HTTP | 2 | 3.8 s | 0.049 | 570 MB | 0 / 1.2 / 0 / 0 % | 0.09–0.14 s |

The only Chinese "error" is 八点 written 8点 (inverse text normalization). Japanese once added a よ; Korean once
dropped 늘 from 오늘. Decoding the sound takes 0.05% of real time.

In the app (Debug build, iPhone 17 Pro simulator on iOS 27.2, `footprint` once a second): about 45-85 MB while the
video plays, a peak of 350 MB while the model loads, then about 160 MB while it listens. The simulator doesn't count
all of the model's mapped weights, so plan for the probe's ~560 MB on a device: the app won't start below 800 MB of
free memory (`SpeechRecognition.memoryNeeded`). The 79.5 s clip was done in a few seconds and its lines were on screen
from the first sentence, with AVPlayer, mpv and AetherEngine alike; playing it again showed the kept track at once.

## Platforms and engines

| | iPhone / iPad | Mac (Apple silicon) | Mac (Intel) | Apple TV |
|---|---|---|---|---|
| Generate Subtitles | Yes | Yes | No (no arm64) | No |
| AVPlayer / mpv / AetherEngine | all (sound read by the app) | all | – | – |
| Translate the lines | on-device or Assistant | on-device or Assistant | – | – |

Apple TV: sherpa-onnx's ONNX Runtime has no tvOS build, and the player's subtitle file menu (where the item lives) is
not on tvOS. Ways to add it later: SpeechTranscriber on tvOS 26 (its headers allow tvOS; needs a test on a device), or
whisper.cpp built for tvOS (pure C++), or making the subtitles on the iPhone/Mac and sending them with Play On.

## Limits and risks

- **Korean spacing:** SenseVoice writes Korean in word pieces ("안녕 하 세요"), readable but not standard spacing.
  Japanese spaces are removed by the app. Whisper spaces Korean correctly; a later option.
- **Line timing** inside one utterance is shared by length, not by word timestamps: good for short utterances, a
  little off inside long ones.
- **Music, effects and overlapping voices** lower accuracy; SenseVoice marks music/laughter events, which are dropped.
- **Memory:** about 560 MB while listening, on top of the player. Phones with little memory left are refused rather
  than killed. The model is freed when listening stops.
- **Energy:** two cores for a few seconds per minute of video while ahead; nothing while waiting, paused or in the
  background.
- **Bandwidth:** MP4/MKV over the network are read twice for the stretch listened ahead (once to play, once to listen).
- **Picture in Picture** on iPhone counts as background: listening holds still there.

## Licences

| Part | Licence | Notes |
|---|---|---|
| sherpa-onnx (already in the app) | Apache-2.0 | |
| SenseVoice-Small (FunAudioLLM, Alibaba Tongyi Lab) | FunASR Model Open Source License Agreement 1.1 | Allows use, copy, modification and sharing; requires naming the source and keeping the model's name; no commercial-use ban, but one clause calls the model "for reference and learning purposes", and the governing-law clause is blank. **Owner decision before publishing.** Attribution is in ThirdPartyNotices. |
| sherpa-onnx's SenseVoice conversion (k2-fsa) | same as the model | |
| Silero VAD v4 | MIT | |
| FFmpeg (already in the app) | LGPL as built | |

## Owner steps

1. Decide on the SenseVoice licence (above). If it is a no: say so, and the same pipeline can take Whisper (MIT)
   instead; that is a model and config change, not a redesign.
2. Package the model: `Scripts/package-speech-model.sh <out>` downloads exactly
   - https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2
     (model.int8.onnx 239,233,841 bytes and tokens.txt 315,894 bytes from it)
   - https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx (643,854 bytes)

   and writes `speech/sense-voice-small-int8/` (model.int8.onnx.part1, model.int8.onnx.part2, tokens.txt,
   silero_vad.onnx), `speech-model-entry.json` and a test `models.json`.
3. Upload `<out>/speech/` to the CDN under `yingxia/models/v1/` (so the files are at
   `https://download.getmegaportal.com/yingxia/models/v1/speech/sense-voice-small-int8/…`).
4. Add the object in `speech-model-entry.json` to the `models` array of `yingxia/models/v1/models.json`.
5. Nothing in the app needs to change: the sheet finds the entry and offers Download and Generate (240 MB).

Before publishing, a debug build can test the download against a local copy:
`-qaSpeechModelCatalog http://127.0.0.1:<port>/models.json` with `<out>` served on that port.

## QA

- `swift test --filter 'Speech(Lines|Coverage|Track|SubtitleGenerator)Tests'`: lines, coverage, SubRip, cache, and
  the generator following the playhead with a fake model.
- `TVBoxProbe --speech-subs <model folder> <file or address> [auto|zh|en|ja|ko|yue] [threads]`: the real model on a
  real file, with SubRip, timings, RTF and peak footprint.
- In the app (debug): `-qaSpeechModelCatalog <url>` for the download; `-qaAvailableMemoryMB <n>` to test the memory
  refusal.
