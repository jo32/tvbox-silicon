# AI upscaling (Anime4K, Waifu2x) and colorizing (ColorUNet-Manga)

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

- `models.json` lists each model: `{id, kind: "anime4k"|"coreml", files: [{path, name, size, sha256}]}`. It is cached for 10 minutes.
- Model files are immutable and cached for 1 year. To change a model, add a new file name; never overwrite one.
- `anime4k/<name>.a4k` is one file per Anime4K model.
- `waifu2x/<id>/…` holds a Core ML package's files (`Manifest.json`, `Data/com.apple.CoreML/model.mlmodel`, `…/weights/weight.bin`).
- Each folder has a `LICENSE` file.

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

## Colorizing pages

The reader menu's **Colorize Pages** switch (under Upscale Pages, iPhone/iPad/Mac; Apple TV has no ONNX
Runtime) colours black-and-white pages with PianoNic/ColorUNet-Manga-61M (MIT). It is not on the CDN: the
fp16 graph (66,146,262 bytes) downloads from its Hugging Face repository the first time the switch is turned
on, is checked against its pinned SHA-256, and is kept in `Application Support/MangaColorize`
(`Sources/TVCore/MangaColorizer.swift`). It runs on the ONNX Runtime already linked for Read Aloud, through
`Scripts/sherpa-onnx-extras/yingxia-colorizer.*`, on the same one-at-a-time enhancement queue as upscaling:
smoothing, then colour at the decoded size, then upscaling. Inputs are the page's lightness at full size
(`gray`) and shrunk to a 768 px long side padded to a multiple of 32 (`small`), both float32 in [0, 1]; the
graph predicts colour from the small page and merges it onto the full-size lightness, so line art and
lettering stay as drawn. The cover-reference graphs upstream (`ref-encoder`, `colorizer-ref`) are not used
yet, so colours can drift between pages. Decoded pages are kept separately while the switch is on
(`cacheTag` gains `-color`).
