// Yingxia's addition to the sherpa-onnx build (Scripts/build-apple-sherpa-onnx.sh): one ONNX Runtime session
// for the manga colorizer model (PianoNic/ColorUNet-Manga-61M, MIT; downloaded on demand, never bundled),
// behind a small C API like the text normalizer's. The runtime is already in the archive for Read Aloud's
// Kokoro voice; this only exports a way to run a second model on it. No Apple TV: ONNX Runtime has no tvOS
// build, so the colorizer is offered on iPhone, iPad and Mac only.
#ifndef YINGXIA_COLORIZER_H_
#define YINGXIA_COLORIZER_H_
#ifdef __cplusplus
extern "C" {
#endif

/// Loads the colorizer model at `model_path`; NULL when it can't be read or the graph doesn't take the
/// inputs below. `error` (when given) receives a short reason, truncated to `error_size` bytes.
void *YingxiaColorizerCreate(const char *model_path, char *error, int error_size);

/// Colorizes one page. `gray` is the page's lightness at full size, `width` x `height` floats in [0, 1];
/// `small` is the same page shrunk to a 768 px long side and padded to a multiple of 32, `small_width` x
/// `small_height` floats in [0, 1]. The model predicts colour from `small` and merges it onto `gray`'s own
/// lightness, so line art and lettering stay as drawn. `rgb` receives `3 * width * height` floats in [0, 1],
/// planar (all of red, then green, then blue). Returns 0, or non-zero with the reason in `error`.
int YingxiaColorizerRun(void *colorizer, const float *gray, int width, int height,
                        const float *small, int small_width, int small_height,
                        float *rgb, char *error, int error_size);

void YingxiaColorizerDestroy(void *colorizer);

#ifdef __cplusplus
}
#endif
#endif
