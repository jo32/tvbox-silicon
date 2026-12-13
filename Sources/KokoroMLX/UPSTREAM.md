# KokoroMLX

Kokoro's network (StyleTTS 2 + iSTFTNet) on MLX, from [mlx-audio-swift](https://github.com/Neywa-Labs/mlx-audio-swift)
(MIT, `LICENSE.mlx-audio-swift`), commit `ea001a1087a813abd1d73d7267fb9f807bddb319`:

- `Albert.swift`, `SharedConfigs.swift`, `Blocks/*`, `KokoroConfig.swift`, `KokoroDecoder.swift`, `KokoroModules.swift`:
  from `Sources/MLXAudioTTS/Models/StyleTTS2/`, unchanged except the `MLXAudioCore` import and quantization config.
- `KokoroMLXModel.swift`: `Kokoro/KokoroModel.swift`'s forward pass and weight renaming, unchanged; loading from a
  folder, `synthesize(tokens:style:speed:)` and `limitMemoryCache(bytes:)` are this app's.

Changed to bound memory on phones (a ten-second sentence peaked at 2.7 GB as published, about 1 GB now; each file's
header says what changed):

- `KokoroDecoder.swift`: the generator evaluates after each upsampling stage and each residual block.
- `Blocks/ResidualBlocks.swift`: Snake is one compiled, shapeless kernel (`kokoroSnake`), not four temporaries.
- `Blocks/WeightNormedConv.swift`: transposed convolutions with kernel = 2 × stride (the upsampling layers) are a
  matrix multiply plus an overlap-add (`upsampled`), equal to MLX's within 2e-5.

Not taken: mlx-audio-swift's text processors (its Chinese is a per-character ByT5 G2P) and Hugging Face loading. The
app tokenizes with sherpa-onnx's Kokoro v1.1-zh front end ported to Swift (`Sources/TVCore/KokoroTokenizer.swift`)
and loads hexgrad/Kokoro-82M-v1.1-zh converted by `Scripts/read-aloud/convert-mlx.py`.
