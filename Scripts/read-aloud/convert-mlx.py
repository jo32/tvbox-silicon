"""Converts hexgrad's Kokoro PyTorch checkpoint (kokoro-v1_1-zh.pth) to the safetensors file the app's MLX Kokoro
(Sources/KokoroMLX) loads, plus its config.json. Keys keep PyTorch's names; KokoroModel.sanitize renames and
transposes them on load, as for mlx-community's conversions.

Usage: convert-mlx.py <kokoro .pth> <config.json> <out folder> [float16|float32|bfloat16]
"""
import json, os, sys
import torch
from safetensors.torch import save_file

pth, config, out = sys.argv[1:4]
dtype = {'float16': torch.float16, 'float32': torch.float32, 'bfloat16': torch.bfloat16}[sys.argv[4] if len(sys.argv) > 4 else 'float16']
checkpoint = torch.load(pth, map_location='cpu', weights_only=True)
weights = {}
for part, state in checkpoint.items():
    for key, value in state.items():
        key = key[len('module.'):] if key.startswith('module.') else key
        if 'position_ids' in key:
            continue
        weights[f'{part}.{key}'] = value.to(dtype if value.is_floating_point() else value.dtype).contiguous()
os.makedirs(out, exist_ok=True)
save_file(weights, os.path.join(out, 'model.safetensors'))
json.dump(json.load(open(config)), open(os.path.join(out, 'config.json'), 'w'), ensure_ascii=False, indent=1)
print(len(weights), 'tensors', sum(v.numel() for v in weights.values()), 'parameters')
