#ifndef YX_IMAGE_MODEL_H
#define YX_IMAGE_MODEL_H
#include <stddef.h>
#include <stdint.h>

/// A picture model run by ONNX Runtime on the CPU: one float tensor in, one out, both 1 x channels x height x width.
typedef struct YXImageModel YXImageModel;

/// NULL when it can't be opened, with why in `error`.
YXImageModel *_Nullable YXImageModelOpen(const char *_Nonnull path, int threads, char *_Nonnull error, size_t errorSize);
/// 0 when `output` was filled.
int YXImageModelRun(YXImageModel *_Nonnull model, const char *_Nonnull inputName, const float *_Nonnull input, int64_t inputChannels,
                    const char *_Nonnull outputName, float *_Nonnull output, int64_t outputChannels, int64_t height, int64_t width,
                    char *_Nonnull error, size_t errorSize);
/// A sound model: one float tensor in, one out, both 1 x channels x samples (the MP3 reconstruction network).
int YXAudioModelRun(YXImageModel *_Nonnull model, const char *_Nonnull inputName, const float *_Nonnull input,
                    const char *_Nonnull outputName, float *_Nonnull output, int64_t channels, int64_t samples,
                    char *_Nonnull error, size_t errorSize);
void YXImageModelClose(YXImageModel *_Nullable model);
#endif
