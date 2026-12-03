"""Turns a waifu2x upconv_7 model (nagadomi/waifu2x JSON weights) into a Core ML model the app runs on tiles.

upconv_7: six 3x3 valid convolutions with leaky ReLU (0.1), then a 4x4 transposed convolution, stride 2, padding 3.
An input tile of T px gives 2T - 28 px: the tile carries 7 px of its neighbours on each side, and the result is
exactly twice the tile's middle. With T = 270 the output is 512 x 512 for a 256 x 256 middle.

Input and output are RGB images (Core ML scales 0-255 <-> 0-1), so the app hands it pixel buffers.
Usage: w2x_convert.py <model.json> <out.mlpackage> [tile]
"""
import json, sys
import numpy as np
import coremltools as ct
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types

src, dst = sys.argv[1], sys.argv[2]
tile = int(sys.argv[3]) if len(sys.argv) > 3 else 270
layers = json.load(open(src))

@mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, tile, tile), dtype=types.fp32)],
            opset_version=ct.target.iOS16)
def prog(image):
    x = image
    for i, layer in enumerate(layers):
        w = np.array(layer["weight"], dtype=np.float32)
        b = np.array(layer["bias"], dtype=np.float32)
        if layer["class_name"] == "nn.SpatialFullConvolution":
            # Torch keeps transposed convolution weights as (in, out, kh, kw), as MIL does.
            w = w.reshape(layer["nInputPlane"], layer["nOutputPlane"], layer["kH"], layer["kW"])
            pad = layer["padH"]
            x = mb.conv_transpose(x=x, weight=w, bias=b, strides=[layer["dH"], layer["dW"]],
                                  pad_type="custom", pad=[pad, pad, pad, pad])
        else:
            w = w.reshape(layer["nOutputPlane"], layer["nInputPlane"], layer["kH"], layer["kW"])
            x = mb.conv(x=x, weight=w, bias=b, strides=[1, 1], pad_type="valid")
            x = mb.leaky_relu(x=x, alpha=0.1)
    x = mb.clip(x=x, alpha=0.0, beta=1.0)
    # float16 out: half the bytes to copy back per tile, and what the app's GPU pass reads.
    return mb.cast(x=mb.mul(x=x, y=255.0), dtype="fp16", name="output")

model = ct.convert(prog, convert_to="mlprogram", compute_precision=ct.precision.FLOAT16,
                   minimum_deployment_target=ct.target.iOS16,
                   inputs=[ct.ImageType(name="image", shape=(1, 3, tile, tile), scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
                   outputs=[ct.TensorType(name="output", dtype=np.float16)])
model.short_description = "waifu2x upconv_7 2x (" + src.split("/")[-1] + "), MIT, nagadomi/waifu2x"
model.save(dst)
spec = model.get_spec()
print(dst, [str(o.type.imageType.width) + "x" + str(o.type.imageType.height) for o in spec.description.output])
