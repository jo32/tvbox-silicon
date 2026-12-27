#include "ImageModel.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "onnxruntime/onnxruntime_c_api.h"

struct YXImageModel {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
};

/// Whether `status` is a failure, whose message is kept.
static int failed(const OrtApi *api, OrtStatus *status, char *error, size_t errorSize) {
    if (!status) return 0;
    snprintf(error, errorSize, "%s", api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return 1;
}

YXImageModel *YXImageModelOpen(const char *path, int threads, char *error, size_t errorSize) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) { snprintf(error, errorSize, "another ONNX Runtime version"); return NULL; }
    YXImageModel *model = calloc(1, sizeof(YXImageModel));
    if (!model) return NULL;
    model->api = api;
    OrtSessionOptions *options = NULL;
    int bad = failed(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "yingxia", &model->env), error, errorSize)
        || failed(api, api->CreateSessionOptions(&options), error, errorSize)
        || failed(api, api->SetIntraOpNumThreads(options, threads), error, errorSize)
        || failed(api, api->SetInterOpNumThreads(options, 1), error, errorSize)
        || failed(api, api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL), error, errorSize)
        // The arena keeps the largest page's working memory for good; without it a page gives it all back.
        || failed(api, api->DisableCpuMemArena(options), error, errorSize)
        || failed(api, api->DisableMemPattern(options), error, errorSize)
        || failed(api, api->AddSessionConfigEntry(options, "session.intra_op.allow_spinning", "0"), error, errorSize)
        || failed(api, api->CreateSession(model->env, path, options, &model->session), error, errorSize)
        || failed(api, api->CreateCpuMemoryInfo(OrtDeviceAllocator, OrtMemTypeDefault, &model->memory), error, errorSize);
    if (options) api->ReleaseSessionOptions(options);
    if (bad) { YXImageModelClose(model); return NULL; }
    return model;
}

int YXAudioModelRun(YXImageModel *model, const char *inputName, const float *input, const char *outputName, float *output,
                    int64_t channels, int64_t samples, char *error, size_t errorSize) {
    const OrtApi *api = model->api;
    int64_t shape[3] = {1, channels, samples};
    size_t bytes = (size_t)(channels * samples) * sizeof(float);
    OrtValue *in = NULL, *out = NULL;
    int bad = failed(api, api->CreateTensorWithDataAsOrtValue(model->memory, (void *)input, bytes, shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in), error, errorSize)
        || failed(api, api->CreateTensorWithDataAsOrtValue(model->memory, output, bytes, shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &out), error, errorSize)
        || failed(api, api->Run(model->session, NULL, &inputName, (const OrtValue *const *)&in, 1, &outputName, 1, &out), error, errorSize);
    if (in) api->ReleaseValue(in);
    if (out) api->ReleaseValue(out);
    return bad;
}

int YXImageModelRun(YXImageModel *model, const char *inputName, const float *input, int64_t inputChannels, const char *outputName, float *output,
                    int64_t outputChannels, int64_t height, int64_t width, char *error, size_t errorSize) {
    const OrtApi *api = model->api;
    int64_t inShape[4] = {1, inputChannels, height, width}, outShape[4] = {1, outputChannels, height, width};
    size_t inBytes = (size_t)(inputChannels * height * width) * sizeof(float), outBytes = (size_t)(outputChannels * height * width) * sizeof(float);
    OrtValue *in = NULL, *out = NULL;
    // The answer goes straight into `output`; a model answering in another shape is an error, not an overrun.
    int bad = failed(api, api->CreateTensorWithDataAsOrtValue(model->memory, (void *)input, inBytes, inShape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in), error, errorSize)
        || failed(api, api->CreateTensorWithDataAsOrtValue(model->memory, output, outBytes, outShape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &out), error, errorSize)
        || failed(api, api->Run(model->session, NULL, &inputName, (const OrtValue *const *)&in, 1, &outputName, 1, &out), error, errorSize);
    if (in) api->ReleaseValue(in);
    if (out) api->ReleaseValue(out);
    return bad;
}

void YXImageModelClose(YXImageModel *model) {
    if (!model) return;
    if (model->memory) model->api->ReleaseMemoryInfo(model->memory);
    if (model->session) model->api->ReleaseSession(model->session);
    if (model->env) model->api->ReleaseEnv(model->env);
    free(model);
}
