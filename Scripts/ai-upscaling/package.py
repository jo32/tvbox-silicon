"""Lays the converted models out as the CDN serves them (yingxia/models/v1/) with models.json listing each file's SHA-256."""
import hashlib, json, os, shutil
root = 'cdn/v1'
shutil.rmtree('cdn', ignore_errors=True)
models = []
def entry(path, name):
    data = open(os.path.join(root, path), 'rb').read()
    return {'path': path, 'name': name, 'size': len(data), 'sha256': hashlib.sha256(data).hexdigest()}
os.makedirs(root + '/anime4k')
for kind in ('upscale', 'restore', 'upscale-denoise'):
    for size in 'SML':
        name = f'{kind}-{size}.a4k'
        shutil.copy(f'out/{name}', f'{root}/anime4k/{name}')
        models.append({'id': f'anime4k-{kind}-{size}', 'kind': 'anime4k', 'license': 'MIT, bloc97/Anime4K', 'files': [entry(f'anime4k/{name}', name)]})
for level, src in (('scale2', 'scale2.0x'), ('noise0', 'noise0_scale2.0x'), ('noise1', 'noise1_scale2.0x'), ('noise2', 'noise2_scale2.0x'), ('noise3', 'noise3_scale2.0x')):
    mid = f'waifu2x-art-{level}'
    package = f'out/waifu2x-art-{src}.mlpackage'
    files = []
    for base, _, names in os.walk(package):
        for n in sorted(names):
            inner = os.path.relpath(os.path.join(base, n), package)
            dest = f'{root}/waifu2x/{mid}/{inner}'
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            shutil.copy(os.path.join(base, n), dest)
            files.append(entry(f'waifu2x/{mid}/{inner}', inner))
    models.append({'id': mid, 'kind': 'coreml', 'license': 'MIT, nagadomi/waifu2x', 'files': files})
shutil.copy('src/anime4k/LICENSE', f'{root}/anime4k/LICENSE')
json.dump({'version': 1, 'models': models}, open(f'{root}/models.json', 'w'), indent=1)
print(len(models), 'models')
