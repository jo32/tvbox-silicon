# sherpa-onnx and ONNX Runtime

Nothing of these libraries is committed. `Scripts/build-apple-sherpa-onnx.sh` clones sherpa-onnx's tag, checks its
commit, downloads ONNX Runtime's static iOS build, and builds one static library per platform (iOS, the iOS
simulator on arm64, macOS arm64 + x86_64). `SherpaOnnx.xcframework` here is a link to the build in
`build/SherpaOnnx/`; only sherpa-onnx's C API header (`c-api.h`, module `SherpaOnnxC`) is exported. There is no
tvOS build: ONNX Runtime has none, so Apple TV reads aloud with the system voice.

| Library | Upstream | Version | License |
| --- | --- | --- | --- |
| sherpa-onnx | https://github.com/k2-fsa/sherpa-onnx | v2.0.4, `4d40f91e0ddedf4bc7937aee5a2ca5862785a745` | Apache-2.0 (`LICENSE.sherpa-onnx`) |
| ONNX Runtime | https://github.com/microsoft/onnxruntime (static builds from https://github.com/csukuangfj/onnxruntime-libs) | 1.28.2 | MIT (`LICENSE.onnxruntime`, `ThirdPartyNotices.onnxruntime.txt`) |
| kaldi-native-fbank, kaldi-native-io, kaldi-decoder, kaldi-hmm-gmm, kaldifst | https://github.com/csukuangfj | as pinned by sherpa-onnx's CMake | Apache-2.0 (`LICENSE.kaldi*`) |
| OpenFst | https://www.openfst.org (sherpa-onnx's copy) | as pinned | Apache-2.0 (`LICENSE.openfst`) |
| simple-sentencepiece | https://github.com/pkufool/simple-sentencepiece | as pinned | Apache-2.0 (`LICENSE.simple-sentencepiece`) |
| KISS FFT | https://github.com/mborgerding/kissfft | as pinned | BSD-3-Clause (`LICENSE.kissfft`) |
| utf8proc | https://github.com/JuliaStrings/utf8proc | as pinned | MIT + Unicode (`LICENSE.utf8proc`) |
| hclust-cpp | https://github.com/cdalitz/hclust-cpp | as pinned | BSD-2-Clause (`LICENSE.hclust_cpp`) |
| nlohmann/json | https://github.com/nlohmann/json | as pinned | MIT (`LICENSE.nlohmann-json`) |
| Eigen (headers) | https://gitlab.com/libeigen/eigen | as pinned | MPL-2.0 (`LICENSE.eigen`), unmodified |

The voice itself is not in the app: [Kokoro-82M v1.1-zh](https://huggingface.co/hexgrad/Kokoro-82M-v1.1-zh)
(Apache-2.0, `LICENSE.kokoro-model`), as packaged by sherpa-onnx (`kokoro-multi-lang-v1_1`), downloads on demand from
the app's CDN; see `Docs/novel-read-aloud.md`.
