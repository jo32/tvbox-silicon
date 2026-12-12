"""Lays the Kokoro voice out as the CDN serves it (yingxia/models/v1/kokoro/<version>/) and adds its entry to models.json.

Usage: package.py <sherpa kokoro-multi-lang-v1_1 folder> <out folder> <current models.json> [<MLX folder>]
With an MLX folder (convert-mlx.py's model.safetensors + config.json, float16) it packages the GPU model instead,
entry kokoro-zh-v1_1-mlx under kokoro/v1_1-mlx/: those two files plus the same voices and text files.
Files over 280 MiB are cut into parts (Wrangler uploads at most 300 MiB); the app joins entries that share a name.
"""
import hashlib, json, os, sys

source, out, catalog = sys.argv[1:4]
mlx = sys.argv[4] if len(sys.argv) > 4 else None
version = 'v1_1-mlx' if mlx else 'v1_1'
model_id = 'kokoro-zh-' + version
shared = ['voices.bin', 'tokens.txt', 'lexicon-zh.txt', 'lexicon-us-en.txt', 'number-zh.fst', 'date-zh.fst', 'phone-zh.fst']
names = (['model.safetensors', 'config.json'] if mlx else ['model.onnx']) + shared
limit = 280 << 20
folder = os.path.join(out, 'kokoro', version)
os.makedirs(folder, exist_ok=True)
files = []
for name in names:
    data = open(os.path.join(mlx if mlx and name in ('model.safetensors', 'config.json') else source, name), 'rb').read()
    pieces = [data] if len(data) <= limit else [data[i:i + (len(data) + 1) // 2] for i in range(0, len(data), (len(data) + 1) // 2)]
    for index, piece in enumerate(pieces):
        stored = name if len(pieces) == 1 else f'{name}.part{index + 1}'
        open(os.path.join(folder, stored), 'wb').write(piece)
        files.append({'path': f'kokoro/{version}/{stored}', 'name': name, 'size': len(piece), 'sha256': hashlib.sha256(piece).hexdigest()})
models = json.load(open(catalog))
models['models'] = [m for m in models['models'] if m['id'] != model_id]
models['models'].append({'id': model_id, 'kind': 'kokoro', 'license': 'Apache-2.0, hexgrad/Kokoro-82M (v1.1-zh); sherpa-onnx k2-fsa' + ('; MLX conversion' if mlx else ''), 'files': files})
json.dump(models, open(os.path.join(out, 'models.json'), 'w'), indent=1)
print(json.dumps(files, indent=1))
