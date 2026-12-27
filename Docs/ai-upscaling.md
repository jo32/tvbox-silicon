# AI upscaling (Anime4K, Waifu2x)

Two machine-learning upscalers made for drawn pictures:
- Comic pages: the reader menu's **Upscale Pages**, or Settings › Comic Sources on Apple TV.
- Video: Settings › Picture › Sharper Picture › **Upscaler**.

Neither model ships in the app. Each one is downloaded from the CDN the first time it is chosen.

| | Anime4K | Waifu2x |
|---|---|---|
| Network | mpv GLSL CNN shaders (bloc97/Anime4K, MIT) | upconv_7 "art" models (nagadomi/waifu2x, MIT) |
| Runs as | Metal compute passes (`AIUpscaleEngine.runAnime4K`) | Core ML on the Neural Engine, in 256 px tiles (`runWaifu2x`) |
| Size | 6–90 KB per model | about 1 MB |
| Pages | `anime4k-upscale-denoise-L` | `waifu2x-art-noise1` |
| Video | `anime4k-restore-M` + `anime4k-upscale-M`, then `anime4k-upscale-S` if the device falls behind | `waifu2x-art-noise1` up to 960×544, Anime4K for bigger videos |

## Where things are

- `Sources/TVCore/AIUpscaleModels.swift` handles the catalog, downloads and the on-device store (`Application Support/AIUpscale`). Every file is checked against its SHA-256. Core ML packages are compiled on the device.
- `Sources/TVCore/AIUpscaleEngine.swift` runs the models on `CGImage`s (pages) and on `CVPixelBuffer`s (video frames, BGRA out).
- `App/AIUpscaling.swift` holds the settings, the reader's `MangaPageEnhancer` and the pickers.
- `App/VideoEnhancement.swift` (`AIScaler`) puts it in the video pipeline, before Apple's scaler. It needs OS 26 on a real device.
- `TVBoxProbe --upscale <out.png> <picture> <model>...` runs one picture through the engine and times the second run.

## The CDN

`https://download.getmegaportal.com/yingxia/models/v1/` is in the R2 bucket `megaportal-downloads`, under `yingxia/models/v1/`.

- `models.json` lists each model: `{id, kind: "anime4k"|"coreml"|"onnx", files: [{path, name, size, sha256, mirrors?}]}`. It is cached for 10 minutes.
- `mirrors` are the same file at absolute HTTPS addresses elsewhere (the maker's own release page): the CDN is
  tried first, then each mirror, every source checked against the same size and SHA-256. One link serves where
  the other is blocked — GitHub/Hugging Face in mainland China, the CDN elsewhere. Settings › Local Cache ›
  AI Models lists every model to download ahead or delete; none is bundled.
- Model files are immutable and cached for 1 year. To change a model, add a new file name; never overwrite one.
- `anime4k/<name>.a4k` is one file per Anime4K model.
- `waifu2x/<id>/…` holds a Core ML package's files (`Manifest.json`, `Data/com.apple.CoreML/model.mlmodel`, `…/weights/weight.bin`).
- `manga/manga-colorizer-int8.onnx` is AI Coloring's network, copied unchanged from [lookx2/manga-colorization](https://huggingface.co/lookx2/manga-colorization) (revision `9b421e3e`), as Hugging Face is blocked in mainland China. Its author states no license.
- `manga/text/` holds what Translate Page reads comic pages with (`Sources/TVCore/MangaTextModel.swift`): PaddleOCR's reader, its text finder and its list of characters, copied unchanged from [lookx2/cbook-manga-ocr](https://huggingface.co/lookx2/cbook-manga-ocr) (revision `f3b843b2`; PaddleOCR is Apache-2.0). A model's first file is its network; the others are kept beside it under their own names.
- Each other folder has a `LICENSE` file.
- `audio/audioreconstructor-v2.0.2.onnx` is Music AI Enhance's network (112,608,277 bytes, SHA-256
  `b08db07825ebb164a927e9ef50dc5e566d1c13c0515af039fc2350b7a523c379`), copied unchanged from
  [rohan-prasen/audioreconstruction](https://github.com/rohan-prasen/audioreconstruction) release
  `audioreconstructor-v2.0.2` (MIT), with that release URL as its mirror. To publish it, upload the file and add
  to `models.json`: `{"id": "audioreconstructor-v2.0.2", "kind": "onnx", "files": [{"path":
  "audio/audioreconstructor-v2.0.2.onnx", "name": "model.onnx", "size": 112608277, "sha256":
  "b08db07825ebb164a927e9ef50dc5e566d1c13c0515af039fc2350b7a523c379", "mirrors":
  ["https://github.com/rohan-prasen/audioreconstruction/releases/download/audioreconstructor-v2.0.2/model.onnx"]}]}`.
  It hears stereo 44.1 kHz in 131072-sample segments (`audio` → `audio_out`); `AudioEnhanceModel` enhances a
  kept lossy song whole, off the playback path, into a derived file. Its benchmark does not beat 256 kbps MP3,
  so lossless is never enhanced and the switch is off by default.

Cloudflare refuses Python's default user agent (403). Check with `curl`.

## Making the models

The scripts are in `Scripts/ai-upscaling/`. They need a Python 3.12 venv with `coremltools numpy pillow`.

1. `a4k_convert.py <shader.glsl> <out.a4k>` turns an Anime4K mpv shader into `.a4k`:
   - The file starts with `"A4K1"`, then the UInt32 length of a JSON header `{name, scale, maps, passes[{out, terms, offset}], final{kind, maps}}`, then float32 weights.
   - Each term is 20 floats: the map index, the activation (1 = ReLU, −1 = ReLU of the negated value, 0 = none), dx, dy, then a column-major mat4.
   - Each pass ends with a bias of 4 floats.
2. `a4k_ref.py <model.a4k> <in.png> <app.png>` runs the same model in numpy and prints the app's PSNR against it. The app should score about 57–60 dB, with a largest difference of 2 levels.
3. `w2x_convert.py` builds the Waifu2x mlprogram:
   - Input: an RGB image of 270×270 (a 256 tile and a 7 px margin).
   - Output: an fp16 multiarray of shape (1, 3, 512, 512), values 0–255. The cast to fp16 is in the program itself, because otherwise Core ML returns fp32.
4. `w2x_check.py` checks the mlprogram against a numpy run (about 69 dB).
5. `package.py` writes `cdn/v1/` and `models.json`.
6. Upload each file:

   ```
   wrangler r2 object put megaportal-downloads/yingxia/models/v1/<path> --file <f> --remote --cache-control "public, max-age=31536000, immutable"
   ```

   For `models.json`, use `max-age=600` instead.

`Tests/TVCoreTests/AIUpscaleTests.swift` checks the `.a4k` reader and runs the Metal passes against a CPU run of `anime4k-upscale-S`.

## Measured (M5 Mac)

- Waifu2x: 5.5 ms per 270 px tile on the Neural Engine, about 75 ms per 720p frame. Smaller (142) and larger (526) tiles cost more per pixel.
- Anime4K: 400×279 → 800×558 in 21–24 ms. In the player, a 400×300 HLS stream took 4.4 ms per frame with restore-M + upscale-M. Waifu2x took 20.6 ms per frame at a steady 30 fps.
- A comic page of 1125×1600 → 2250×3200 took 69–315 ms with Anime4K L in the iOS Simulator.

## Known

- In the Simulator, Waifu2x returns a black picture. The reader's `looksAlike` check rejects any result whose average colour is far from the page's, so the page stays as it was. Video upscaling with AI is off in the Simulator.
- Changing Upscale Pages shows pages again with the new choice. Decoded pages are kept separately for each choice.
