"""Reference Anime4K run of an .a4k model in numpy, to check the app's Metal kernels: a4k_ref.py model.a4k in.png app.png"""
import json, struct, sys
import numpy as np
from PIL import Image

model, picture, app = sys.argv[1:4]
raw = open(model, "rb").read()
n = struct.unpack("<I", raw[4:8])[0]
desc = json.loads(raw[8:8 + n])
w = np.frombuffer(raw[8 + n:], dtype="<f4")
img = np.asarray(Image.open(picture).convert("RGB"), np.float32) / 255.0
h, wd, _ = img.shape
main = np.concatenate([img, np.ones((h, wd, 1), np.float32)], axis=2)
maps = {0: main}

def shifted(a, dx, dy):
    ys = np.clip(np.arange(h) + int(dy), 0, h - 1)
    xs = np.clip(np.arange(wd) + int(dx), 0, wd - 1)
    return a[ys][:, xs]

for p in desc["passes"]:
    acc = np.zeros((h, wd, 4), np.float32)
    at = p["offset"]
    for t in range(p["terms"]):
        head = w[at:at + 4]
        m = w[at + 4:at + 20].reshape(4, 4)  # rows of this array are the GLSL columns
        v = shifted(maps[int(head[0])], head[2], head[3])
        if head[1] > 0.5: v = np.maximum(v, 0)
        elif head[1] < -0.5: v = np.maximum(-v, 0)
        acc += v @ m  # sum_j v_j * column_j
        at += 20
    acc += w[at:at + 4]
    maps[p["out"]] = acc.astype(np.float16).astype(np.float32)

final = desc["final"]
if final["kind"] == "depthToSpace":
    big = np.asarray(Image.fromarray((img * 255).round().astype(np.uint8)).resize((wd * 2, h * 2), Image.BILINEAR), np.float32) / 255.0
    ms = [maps[i] for i in final["maps"]]
    ms = ms + [ms[0]] * (3 - len(ms)) if len(ms) == 1 else ms
    out = np.zeros((h * 2, wd * 2, 3), np.float32)
    for c in range(3):
        d = ms[c]
        out[0::2, 0::2, c] = d[:, :, 0]; out[0::2, 1::2, c] = d[:, :, 1]
        out[1::2, 0::2, c] = d[:, :, 2]; out[1::2, 1::2, c] = d[:, :, 3]
    out += big
else:
    out = img + maps[final["maps"][0]][:, :, :3]
ref = np.clip(out, 0, 1) * 255
got = np.asarray(Image.open(app).convert("RGB"), np.float32)
mse = np.mean((got - ref) ** 2)
diff = np.abs(got - ref)
print(model.split("/")[-1], "PSNR app vs reference %.1f dB, max diff %.0f, mean diff %.2f" % (10 * np.log10(255 ** 2 / max(mse, 1e-9)), diff.max(), diff.mean()))
# against plain bilinear, to see the network did something
if final["kind"] == "depthToSpace":
    plain = big * 255
    print("  app vs bilinear: mean diff %.2f" % np.abs(got - plain).mean())
