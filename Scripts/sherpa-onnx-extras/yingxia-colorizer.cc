// See yingxia-colorizer.h. Written against ONNX Runtime's C API (onnxruntime_c_api.h, from the same static
// build sherpa-onnx links), so no second runtime is added to the app.
#include "yingxia-colorizer.h"

#include <cstdio>
#include <cstring>
#include <mutex>
#include <thread>

#include "onnxruntime_c_api.h"

namespace {

const OrtApi *api() { return OrtGetApiBase()->GetApi(ORT_API_VERSION); }

void note(char *error, int error_size, const char *message) {
  if (error && error_size > 0) std::snprintf(error, error_size, "%s", message ? message : "unknown error");
}

/// Takes ownership of a status: copies its message out and releases it. True when there was one.
bool failed(OrtStatus *status, char *error, int error_size) {
  if (!status) return false;
  note(error, error_size, api()->GetErrorMessage(status));
  api()->ReleaseStatus(status);
  return true;
}

struct Colorizer {
  OrtEnv *env = nullptr;
  OrtSession *session = nullptr;
  // One page at a time: the reader's enhancement queue already runs one at a time, and a second run
  // beside it would only contend for the same cores.
  std::mutex lock;

  ~Colorizer() {
    if (session) api()->ReleaseSession(session);
    if (env) api()->ReleaseEnv(env);
  }
};

}  // namespace

void *YingxiaColorizerCreate(const char *model_path, char *error, int error_size) {
  auto *colorizer = new Colorizer();
  OrtSessionOptions *options = nullptr;
  auto bail = [&]() {
    if (options) api()->ReleaseSessionOptions(options);
    delete colorizer;
    return nullptr;
  };
  if (failed(api()->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "yingxia-colorizer", &colorizer->env), error, error_size)) return bail();
  if (failed(api()->CreateSessionOptions(&options), error, error_size)) return bail();
  // A page is one big graph; a few threads help, more just heat the phone while reading.
  unsigned cores = std::thread::hardware_concurrency();
  int threads = cores == 0 ? 2 : (cores > 4 ? 4 : static_cast<int>(cores));
  api()->SetIntraOpNumThreads(options, threads);
  api()->SetInterOpNumThreads(options, 1);
  api()->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL);
  // The model path is UTF-8, as CreateSession takes on Apple platforms.
  OrtStatus *status = api()->CreateSession(colorizer->env, model_path, options, &colorizer->session);
  if (failed(status, error, error_size)) return bail();
  api()->ReleaseSessionOptions(options);
  return colorizer;
}

int YingxiaColorizerRun(void *handle, const float *gray, int width, int height,
                        const float *small, int small_width, int small_height,
                        float *rgb, char *error, int error_size) {
  auto *colorizer = static_cast<Colorizer *>(handle);
  if (!colorizer || !colorizer->session || !gray || !small || !rgb ||
      width <= 0 || height <= 0 || small_width <= 0 || small_height <= 0) {
    note(error, error_size, "bad arguments");
    return 1;
  }
  std::lock_guard<std::mutex> guard(colorizer->lock);
  OrtMemoryInfo *memory = nullptr;
  OrtValue *inputs[2] = {nullptr, nullptr};
  OrtValue *output = nullptr;
  auto done = [&](int code) {
    if (output) api()->ReleaseValue(output);
    for (OrtValue *input : inputs) if (input) api()->ReleaseValue(input);
    if (memory) api()->ReleaseMemoryInfo(memory);
    return code;
  };
  if (failed(api()->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory), error, error_size)) return done(1);
  const int64_t gray_shape[4] = {1, 1, height, width};
  const int64_t small_shape[4] = {1, 1, small_height, small_width};
  // The buffers are the caller's and outlive the run; the runtime reads them in place.
  if (failed(api()->CreateTensorWithDataAsOrtValue(memory, const_cast<float *>(gray),
                                                   static_cast<size_t>(width) * height * sizeof(float),
                                                   gray_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[0]),
             error, error_size)) return done(1);
  if (failed(api()->CreateTensorWithDataAsOrtValue(memory, const_cast<float *>(small),
                                                   static_cast<size_t>(small_width) * small_height * sizeof(float),
                                                   small_shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[1]),
             error, error_size)) return done(1);
  const char *input_names[2] = {"gray", "small"};
  const char *output_names[1] = {"rgb"};
  if (failed(api()->Run(colorizer->session, nullptr, input_names, inputs, 2, output_names, 1, &output),
             error, error_size)) return done(1);
  float *result = nullptr;
  if (failed(api()->GetTensorMutableData(output, reinterpret_cast<void **>(&result)), error, error_size)) return done(1);
  OrtTensorTypeAndShapeInfo *info = nullptr;
  if (failed(api()->GetTensorTypeAndShape(output, &info), error, error_size)) return done(1);
  size_t count = 0;
  OrtStatus *status = api()->GetTensorShapeElementCount(info, &count);
  api()->ReleaseTensorTypeAndShapeInfo(info);
  if (failed(status, error, error_size)) return done(1);
  const size_t expected = static_cast<size_t>(3) * width * height;
  if (!result || count != expected) {
    note(error, error_size, "the model answered with a different size");
    return done(1);
  }
  std::memcpy(rgb, result, expected * sizeof(float));
  return done(0);
}

void YingxiaColorizerDestroy(void *handle) { delete static_cast<Colorizer *>(handle); }
