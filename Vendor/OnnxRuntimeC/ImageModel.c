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

/// `value` as floats in `output`.
static int taken(const OrtApi *api, OrtValue *value, YXOutput *output, char *error, size_t errorSize) {
    OrtTensorTypeAndShapeInfo *info = NULL;
    ONNXTensorElementDataType type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    size_t count = 0;
    void *data = NULL;
    int bad = failed(api, api->GetTensorTypeAndShape(value, &info), error, errorSize)
        || failed(api, api->GetTensorElementType(info, &type), error, errorSize)
        || failed(api, api->GetTensorShapeElementCount(info, &count), error, errorSize)
        || failed(api, api->GetDimensionsCount(info, &output->rank), error, errorSize);
    if (!bad && output->rank > 4) { snprintf(error, errorSize, "an answer of %zu dimensions", output->rank); bad = 1; }
    bad = bad || failed(api, api->GetDimensions(info, output->shape, output->rank), error, errorSize)
        || failed(api, api->GetTensorMutableData(value, &data), error, errorSize);
    if (info) api->ReleaseTensorTypeAndShapeInfo(info);
    if (bad) return 1;
    output->data = malloc((count ? count : 1) * sizeof(float));
    if (!output->data) { snprintf(error, errorSize, "out of memory"); return 1; }
    switch (type) {
    case ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT: memcpy(output->data, data, count * sizeof(float)); return 0;
    case ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT8: for (size_t at = 0; at < count; at++) output->data[at] = ((const uint8_t *)data)[at]; return 0;
    case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64: for (size_t at = 0; at < count; at++) output->data[at] = (float)((const int64_t *)data)[at]; return 0;
    default: snprintf(error, errorSize, "an answer of type %d", (int)type); return 1;
    }
}

int YXImageModelRead(YXImageModel *model, const char *inputName, const float *input, int64_t inputChannels, int64_t height, int64_t width, YXOutput *outputs,
                     size_t outputCount, char *error, size_t errorSize) {
    const OrtApi *api = model->api;
    if (outputCount > YX_OUTPUTS_MAX) { snprintf(error, errorSize, "too many answers"); return 1; }
    int64_t shape[4] = {1, inputChannels, height, width};
    const char *names[YX_OUTPUTS_MAX] = {NULL};
    OrtValue *in = NULL, *values[YX_OUTPUTS_MAX] = {NULL};
    for (size_t at = 0; at < outputCount; at++) names[at] = outputs[at].name;
    int bad = failed(api, api->CreateTensorWithDataAsOrtValue(model->memory, (void *)input, (size_t)(inputChannels * height * width) * sizeof(float), shape, 4,
                                                              ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in), error, errorSize)
        || failed(api, api->Run(model->session, NULL, &inputName, (const OrtValue *const *)&in, 1, names, outputCount, values), error, errorSize);
    for (size_t at = 0; at < outputCount; at++) {
        bad = bad || taken(api, values[at], &outputs[at], error, errorSize);
        if (values[at]) api->ReleaseValue(values[at]);
    }
    if (in) api->ReleaseValue(in);
    return bad;
}

void YXImageModelClose(YXImageModel *model) {
    if (!model) return;
    if (model->memory) model->api->ReleaseMemoryInfo(model->memory);
    if (model->session) model->api->ReleaseSession(model->session);
    if (model->env) model->api->ReleaseEnv(model->env);
    free(model);
}
