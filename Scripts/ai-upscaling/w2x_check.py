"""Checks a converted waifu2x model against a plain numpy run of the JSON weights on one tile, and times it."""
import json, sys, time
import numpy as np
import coremltools as ct
from PIL import Image
from numpy.lib.stride_tricks import sliding_window_view

model_json, package, picture = sys.argv[1:4]
layers = json.load(open(model_json))
img = Image.open(picture).convert("RGB")
tile = img.crop((0, 0, 270, 270))
x = np.asarray(tile, dtype=np.float32).transpose(2, 0, 1) / 255.0

def conv(x, w, b):
    win = sliding_window_view(x, (3, 3), axis=(1, 2))  # c, h, w, 3, 3
    return np.einsum("chwij,ocij->ohw", win, w, optimize=True) + b[:, None, None]

def deconv(x, w, b, stride=2, pad=3):
    cin, h, wd = x.shape
    k = w.shape[2]
    out = np.zeros((w.shape[1], (h - 1) * stride + k, (wd - 1) * stride + k), np.float32)
    for i in range(k):
        for j in range(k):
            out[:, i:i + (h - 1) * stride + 1:stride, j:j + (wd - 1) * stride + 1:stride] += np.einsum("chw,co->ohw", x, w[:, :, i, j])
    out = out[:, pad:out.shape[1] - pad, pad:out.shape[2] - pad]
    return out + b[:, None, None]

y = x
for layer in layers:
    w = np.array(layer["weight"], np.float32); b = np.array(layer["bias"], np.float32)
    if layer["class_name"] == "nn.SpatialFullConvolution":
        y = deconv(y, w.reshape(layer["nInputPlane"], layer["nOutputPlane"], 4, 4), b)
    else:
        y = conv(y, w.reshape(layer["nOutputPlane"], layer["nInputPlane"], 3, 3), b)
        y = np.where(y > 0, y, 0.1 * y)
ref = np.clip(y, 0, 1).transpose(1, 2, 0) * 255.0
print("reference", ref.shape)

for units in (ct.ComputeUnit.CPU_ONLY, ct.ComputeUnit.ALL):
    m = ct.models.MLModel(package, compute_units=units)
    out = m.predict({"image": tile})["output"]
    print(type(out), getattr(out, "shape", None), m.get_spec().description.output[0].type.WhichOneof("Type"))
    got = np.asarray(out.convert("RGB"), np.float32) if hasattr(out, "convert") else np.asarray(out, np.float32).reshape(3, 512, 512).transpose(1, 2, 0)
    mse = np.mean((got - ref) ** 2)
    start = time.time()
    for _ in range(10): m.predict({"image": tile})
    print(units, got.shape, "PSNR vs numpy %.1f dB" % (10 * np.log10(255 ** 2 / max(mse, 1e-9))), "%.1f ms/tile" % ((time.time() - start) * 100))
Image.fromarray(np.clip(ref, 0, 255).astype(np.uint8)).save("check-ref.png")
#
