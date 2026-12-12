# Novel Read Aloud

The novel reader reads the chapter aloud with [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh), a natural
voice that runs on the device: on the GPU through [MLX](https://github.com/ml-explore/mlx-swift) where the device has
one it can use, else on the CPU through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). The sentence being read is
marked with a soft blue band, the page follows it, and pressing and holding a sentence starts reading there.

## Where it is

- **Reader › Read Aloud** (headphones in the bottom bar) opens the panel: download card, voice, sleep timer,
  previous/next sentence, play/pause (press and hold it to stop), speed (0.75×–2×).
- **Press and hold** a sentence on the page (pages or scrolling, iPhone/iPad) to read from that sentence. On the Mac
  scroll layout the line's context menu has **Read Aloud from Here**.
- The Lock Screen / Control Center shows the book; next/previous track there skip chapters. Music steps aside while
  reading (`MusicRemoteControl` yields while `NovelReadAloud.shared.isActive`).
- Apple TV: the system voice (no ONNX Runtime for tvOS); Play/Pause on the remote pauses reading.
- Intel Macs: the system voice too. Both engines are compiled only for arm64 (`#if canImport(SherpaOnnxC) && arch(arm64)`),
  so `Kokoro.isAvailable` is false in the x86_64 slice, the Kokoro voices and download card are hidden, and that slice
  links neither sherpa-onnx nor ONNX Runtime.

## The model

`KokoroModel` (`Sources/TVCore/KokoroVoice.swift`) downloads entries of kind `kokoro` from the same catalog as the
upscaling models, `https://download.getmegaportal.com/yingxia/models/v1/models.json`, into
`Application Support/Voices/<id>` (excluded from backup): `kokoro-zh-v1_1-mlx` where `Kokoro.usesGPU` (below), else
`kokoro-zh-v1_1`. iPhone and iPad with the GPU model also download `kokoro-zh-v1_1`, after it, for the background
(`KokoroModel.modelIDs`, `keepsBackgroundModel`); the Mac doesn't (its GPU works in the background). Reading starts
once the first part is in; the card counts both parts together. Someone who has only the GPU model (from 1.8.50 or
earlier) gets the second part when Read Aloud next starts, through the same card ("Not Now" or Cancel puts it off
until the app starts again). The voice menu's "Remove Natural Voice (size)" deletes every part (the whole `Voices`
folder). Each file's size and SHA-256 are checked; files
that arrived whole stay when a download is cut short. `model.onnx` (310 MiB) is stored as two parts, because
Wrangler uploads at most 300 MiB: catalog entries that share a `name` are joined in order after each part is checked.

CPU entry, `kokoro-zh-v1_1` (about 388 MB): `model.onnx` (fp32), `voices.bin` (103 speakers), `tokens.txt`, `lexicon-zh.txt`,
`lexicon-us-en.txt`, `number-zh.fst`, `date-zh.fst`, `phone-zh.fst`. sherpa-onnx v2 needs no espeak-ng data or jieba
dictionary.

Why fp32 and not the published int8 model, measured on the M5 with `TVBoxProbe --tts` (37 s of novel text):

| Model | Size | 2 threads | 4 threads |
| --- | --- | --- | --- |
| int8 (`kokoro-int8-multi-lang-v1_1`) | 114 MB | RTF 0.91 | RTF 0.77 |
| fp32 (`kokoro-multi-lang-v1_1`) | 325 MB | RTF 0.42 | RTF 0.26 |

ONNX Runtime has no fast kernel for the int8 model's `ConvInteger`, so it is slower than fp32. A MatMul-only
quantization saved nothing (the weights are in the convolutions) and an fp16 conversion doesn't load.

GPU entry, `kokoro-zh-v1_1-mlx` (about 226 MB): `model.safetensors` (the same weights in fp16, from hexgrad's
`kokoro-v1_1-zh.pth` by `Scripts/read-aloud/convert-mlx.py`), `config.json`, and the same voices and text files.

To publish a new version: `Scripts/read-aloud/package.py <sherpa model folder> <out> <current models.json> [<MLX folder>]`
writes `kokoro/<version>/…` (`v1_1`, or `v1_1-mlx` with an MLX folder) and a new `models.json`; upload each file with
`wrangler r2 object put megaportal-downloads/yingxia/models/v1/<path> --file <f> --remote --cache-control "public, max-age=31536000, immutable"`
and `models.json` with `max-age=600`. Files are immutable: a changed file gets a new path.

## The GPU voice (`Sources/KokoroMLX`, `Sources/TVCore/KokoroGPUVoice.swift`)

`Kokoro.usesGPU` is true on iPhone, iPad and Mac with an Apple GPU of the A14 / M1 family or newer (`.apple7`), not in
the simulator (MLX has no simulator GPU) and not on Intel Macs; `YINGXIA_KOKORO_CPU=1` forces the CPU.
`Kokoro.loadVoice(folder:threads:)` returns `KokoroGPUVoice` when the folder has `model.safetensors`.

- The network (StyleTTS 2 + iSTFTNet) is vendored from
  [mlx-audio-swift](https://github.com/Neywa-Labs/mlx-audio-swift) (MIT) at the commit in `Sources/KokoroMLX/UPSTREAM.md`,
  on mlx-swift 0.33.0. Each file's header says what changed.
- The text front end is sherpa-onnx's, ported to Swift (`KokoroTokenizer`): the same lexicons, the same FSTs (through
  a small C API over kaldifst, `Scripts/sherpa-onnx-extras/`, built into the sherpa-onnx xcframework), the same
  longest-match lookup. `TVBoxProbe --tts-tokens <folder> <file>` prints its token IDs; on 20 tricky lines (dates,
  phone numbers, decimals, %, English, quotes) all 40 clauses matched sherpa-onnx's exactly.
- The style vector is the voice's row in `voices.bin` for the sentence's token count, as sherpa-onnx picks it.
- A sentence is spoken whole (sherpa-onnx speaks each clause on its own), except that one over 64 tokens is cut
  after commas into pieces of at most 64, joined with a comma's pause (0.12 s of each piece's silence kept).
- Errors: every MLX call runs in `KokoroMLXModel.run(onGPU:)`, inside mlx-swift's `withError`, so an MLX error is
  thrown (`MLXError`) instead of reaching MLX's default handler, which calls `fatalError`. `TVBoxProbe --tts-mlx-errors`
  checks it on the GPU and the CPU; `KokoroGPUVoiceTests` on the CPU.
- Background (iOS): iOS refuses GPU work from an app that isn't in front, and reloading the voice there after a
  pause stopped the app (12-12). The GPU voice never starts GPU work unless the app is active (`readAloudMayUseGPU()`,
  checked before each sentence; `Kokoro.engine(gpuModel:gpuAllowed:backgroundModel:)` picks the engine). iPhone and
  iPad with 6 GB or more keep the CPU model too (`KokoroModel.keepsBackgroundModel`): when the app resigns active
  (screen locked, app left, Control Center), `NovelSpeechMaker.prepareForBackground()` frees the GPU model and MLX's
  cache and loads the CPU model while the queued sound (about 40 s) plays; the same speaker reads on, and the first
  sentence made once the app is active again loads the GPU model back (the CPU one is let go). Only one model is loaded
  at a time, and the switch falls between two sentences, so nothing is skipped or repeated. Without the CPU model (4 GB
  devices, or before it is downloaded), sentences that weren't made ahead are read by the system voice (cached under the
  system voice) until the app is in front. The MLX model on the CPU is no substitute: RTF about 6 on an M5. The
  `readaloud` log has the footprint at each load and every 20 sentences in the background.
- Background memory, `KOKORO_SWITCH_TO=<CPU model folder> TVBoxProbe --tts <GPU model folder> …` on the M5 (process
  footprint; the probe alone is about 90 MB): GPU model loaded 263 MB, 517 MB peak while speaking; after freeing it
  196 MB; CPU model (2 threads) loaded 780 MB, peak 795 MB after a sentence, 834 MB peak overall (`time -l`). The CPU
  model alone (2 threads): 677 MB loaded, 764 MB peak; 1 thread: the same memory at half the speed (RTF 0.71 against
  0.37 on the M5), so 2 threads. Most of it is the fp32 weights (325 MB), the voices (54 MB) and the lexicons; ONNX
  Runtime's arena adds about 90 MB while speaking. That is why 4 GB devices don't keep the CPU model.
- Memory: MLX's buffer cache is capped at 64 MB. The generator evaluates stage by stage, Snake is one compiled kernel,
  and the upsampling transposed convolutions are a matrix multiply plus an overlap-add (MLX convolves a zero-stuffed
  input, 620 MB for ten seconds of speech). `KOKORO_PEAK=1` prints MLX's peak per sentence.

Measured on the M5 with `TVBoxProbe --tts` (the same 40 s of novel text, speaker zf_001):

| Voice | RTF | Peak footprint | Whisper CER |
| --- | --- | --- | --- |
| GPU, fp16 (MLX) | 0.033 | 749 MB | 6.6% |
| CPU, fp32, 4 threads (sherpa-onnx) | 0.224 | 802 MB | 7.2% |

MLX's per-sentence peak is 420–580 MB (156 MB of it the weights). The first run on a device takes about 10 s more
while Metal compiles the shaders; later loads take 0.6 s. CER: whisper-large-v3-turbo, Chinese characters only; most
misses are homophones in names (梓 → 子) in both.

## How reading works (`App/NovelReadAloud.swift`)

- `NovelSpeechScript` turns a chapter into utterances: the heading, then sentences from `NovelSpeechText`
  (`Sources/TVCore`), cut at 。！？!?；;… and newlines, with quotes kept, and long ones cut after a comma near
  64 characters. Each keeps its range in the chapter's set text, which is what the reader marks.
- A producer keeps about 40 s of sound queued ahead (at most 30 buffers) on an `AVAudioEngine` player, through an
  `AVAudioUnitTimePitch`, so the speed changes without re-synthesizing and without a pitch change. It crosses into the
  next chapter on its own.
- Sounds are cached as 16-bit PCM in `Caches/NovelReadAloud/<book>/<voice>/<sentence hash>.pcm`. Opening another book
  for reading deletes the other books' sounds; a book keeps at most 400 MB.
- The model loads (on the CPU with 2–4 threads, half the cores) and is unloaded a minute after reading pauses or stops, or at
  once on a memory warning while not playing.
- Pauses between sentences: 0.7 s after the heading, 0.32 s after 。！？, 0.22 s after ；：, 0.12 s after a cut.

## The reader side (`App/NovelReaderView.swift`, `App/NovelTypesetter.swift`)

- Pages: `NovelPages.draw(column:at:highlight:color:)` draws one rounded band per line behind the sentence, as tall
  as the type. `characterIndex(column:at:)` maps a press to a character.
- Scrolling: iPhone/iPad cells get a `.backgroundColor` run (only visible cells are reset when the sentence changes);
  Mac/tvOS lines use an `AttributedString` background.
- Following: when the sentence before was on screen and the new one is not, the page turns (or scrolls). A sentence
  that runs over the page's foot turns the page part-way, by the share of its characters on this page. A reader who
  turned away to look back keeps their page.

## QA

- `TVBoxProbe --tts <model folder> <out.wav> <text or file> [speaker] [threads]` prints load time and per-sentence RTF
  (GPU for an MLX folder; build it with `xcodebuild -scheme TVBoxProbe`, since `swift build` can't build MLX's Metal
  shaders).
- `swift test --filter NovelSpeechText` covers the sentence cutter.
