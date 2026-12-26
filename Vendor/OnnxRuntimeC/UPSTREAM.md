# ONNX Runtime's C API

`onnxruntime/` holds the unmodified C headers of [ONNX Runtime](https://github.com/microsoft/onnxruntime) 1.28.2 (MIT, see
`Vendor/SherpaOnnx/LICENSE.onnxruntime`), the version `Scripts/build-apple-sherpa-onnx.sh` builds into
`SherpaOnnx.xcframework`. Update them together. `ImageModel.c` runs a picture model with one float tensor in and one out
(`Sources/TVCore/MangaColorModel.swift`). Apple TV has no ONNX Runtime, so there it always fails to open.
