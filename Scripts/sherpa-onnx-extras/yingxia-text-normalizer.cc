// See yingxia-text-normalizer.h. kaldifst::TextNormalizer is what sherpa-onnx's LoadTextNormalizers makes from
// `rule_fsts`, so the GPU voice normalizes text exactly as the CPU one does.
#include "yingxia-text-normalizer.h"

#include <cstdlib>
#include <cstring>
#include <string>

#include "kaldifst/csrc/text-normalizer.h"

void *YingxiaTextNormalizerCreate(const char *fst_path) {
  try {
    return new kaldifst::TextNormalizer(std::string(fst_path));
  } catch (...) {
    return nullptr;
  }
}

char *YingxiaTextNormalizerNormalize(const void *normalizer, const char *text) {
  std::string result = static_cast<const kaldifst::TextNormalizer *>(normalizer)->Normalize(text);
  char *out = static_cast<char *>(std::malloc(result.size() + 1));
  if (out) std::memcpy(out, result.c_str(), result.size() + 1);
  return out;
}

void YingxiaTextNormalizerFreeString(char *text) { std::free(text); }

void YingxiaTextNormalizerDestroy(void *normalizer) {
  delete static_cast<kaldifst::TextNormalizer *>(normalizer);
}
