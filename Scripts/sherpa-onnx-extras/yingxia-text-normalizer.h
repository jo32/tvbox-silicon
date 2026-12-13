// Yingxia's addition to the sherpa-onnx build (Scripts/build-apple-sherpa-onnx.sh): the text normalizer sherpa-onnx's
// Kokoro voice runs before tokenizing (numbers, dates and phone numbers read out in Chinese, from the model's rule
// FSTs), for the app's own Kokoro on the GPU (Sources/TVCore/KokoroTokenizer.swift), which tokenizes the same way.
#ifndef YINGXIA_TEXT_NORMALIZER_H_
#define YINGXIA_TEXT_NORMALIZER_H_
#ifdef __cplusplus
extern "C" {
#endif

/// Loads one rule FST (e.g. number-zh.fst); NULL when it can't be read.
void *YingxiaTextNormalizerCreate(const char *fst_path);
/// The text after the rule, as a malloc'd UTF-8 string the caller frees with YingxiaTextNormalizerFreeString.
char *YingxiaTextNormalizerNormalize(const void *normalizer, const char *text);
void YingxiaTextNormalizerFreeString(char *text);
void YingxiaTextNormalizerDestroy(void *normalizer);

#ifdef __cplusplus
}
#endif
#endif
