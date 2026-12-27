"""Converts Apollo (CC BY-SA 4.0) to the Core ML package MusicEnhanceModel.swift runs, and lays it out for the CDN.

    python convert.py <Apollo checkout> <pytorch_model.bin> <out folder>

Needs torch, coremltools, numpy, omegaconf and huggingface_hub, on a Mac with Apple silicon (tracing on the CPU never finishes). The
checkpoint loads with weights_only: a file with anything but tensors and plain settings in it is refused.
Out: Apollo.mlpackage, and cdn/ with the package's files and entry.json, the model's entry for models.json.

The network without its transform, so Core ML takes it: the app does the transform (882 samples, half overlapping, Hann).
Input  spec  [2, 2, 442, 201]: channel; real, imaginary; bin; frame. Each band at unit power.
       level [2, 80, 201]: the logarithm of each band's level (both overflow half precision as plain numbers).
Output clean, the same shape as spec, at the sound's own level."""
import hashlib, importlib.util, json, pathlib, shutil, sys, types
import numpy as np, torch, torch.nn as nn, torch.nn.functional as F
import coremltools as ct

SRC, CKPT, OUT = map(pathlib.Path, sys.argv[1:4])
FRAMES = 201

def safe(path):
    # Only tensors and plain omegaconf containers; any other global stops the load.
    import omegaconf, typing, collections
    from omegaconf import DictConfig, ListConfig
    from omegaconf.base import ContainerMetadata, Metadata
    from omegaconf import nodes
    ok = [DictConfig, ListConfig, ContainerMetadata, Metadata, typing.Any, torch.torch_version.TorchVersion, dict, list, int, float, str, bool, collections.defaultdict, collections.OrderedDict,
          nodes.AnyNode, nodes.IntegerNode, nodes.StringNode, nodes.FloatNode, nodes.BooleanNode]
    with torch.serialization.safe_globals(ok):
        return torch.load(path, map_location='cpu', weights_only=True)

def apollo():
    pkg = types.ModuleType('ap'); pkg.__path__ = [str(SRC / 'look2hear/models')]; sys.modules['ap'] = pkg
    for name in ('base_model', 'apollo'):
        spec = importlib.util.spec_from_file_location('ap.' + name, SRC / 'look2hear/models' / (name + '.py'))
        m = importlib.util.module_from_spec(spec); sys.modules['ap.' + name] = m; spec.loader.exec_module(m)
    d = safe(CKPT)
    net = sys.modules['ap.apollo'].Apollo(sr=44100, win=20, feature_dim=256, layer=6)
    net.load_state_dict(d['state_dict'], strict=True)
    return net.eval()

class Attn(nn.Module):
    def __init__(s, r, bands):
        super().__init__(); s.r = r; s.h = r.num_head; s.n = r.hidden_size
        c = r.cos_freq[:bands].clone(); d = r.sin_freq[:bands].clone(); s.register_buffer('c', c[None, None]); s.register_buffer('d', d[None, None])
    def rope(s, x):
        a = x[..., 0::2]; b = x[..., 1::2]
        neg = torch.stack([-b, a], -1).flatten(-2)
        return x * s.c + neg * s.d
    def forward(s, x):  # B, N, bands
        B, N, T = map(int, x.shape)
        w = s.r.weight(s.r.input_norm(x)).reshape(B, s.h, s.n * 3, T).transpose(2, 3)
        q, k, v = w[..., :s.n], w[..., s.n:2 * s.n], w[..., 2 * s.n:]
        a = torch.softmax(s.rope(q) @ s.rope(k).transpose(2, 3) / s.n ** 0.5, -1) @ v
        o = s.r.output(a.transpose(2, 3).reshape(B, N, T)) + x
        m = s.r.MLP(o); half = 4 * N; g, z = m[:, :half], m[:, half:]
        return o + s.r.MLP_output(F.silu(g) * z)

class Norm(nn.Module):
    def __init__(s, m): super().__init__(); s.w = nn.Parameter(m.weight.data.reshape(1, -1, 1)); s.eps = m.eps
    def forward(s, x): return x * torch.rsqrt(x.pow(2).mean(1, keepdim=True) + s.eps) * s.w

def swap(m):
    for n, c in m.named_children():
        if type(c).__name__ == 'RMSNorm': setattr(m, n, Norm(c))
        else: swap(c)

class Core(nn.Module):
    def __init__(s, a, T):
        super().__init__(); swap(a); s.a = a; s.T = T; s.n = a.nband; s.w = [int(x) for x in a.band_width]; s.eps = 1.1920929e-07
        s.att = nn.ModuleList([Attn(b.band_net, s.n) for b in a.net])
    def forward(s, spec, level):
        B, T = int(spec.shape[0]), int(s.T); at = 0; feats = []
        for i, w in enumerate(s.w):
            x = spec[:, :, at:at + w].reshape(B, 2 * w, T); at += w
            feats.append(s.a.BN[i](torch.cat([x, level[:, i:i + 1]], 1)))
        h = torch.stack(feats, 1)  # B, band, N, T
        for att, b in zip(s.att, s.a.net):
            N = int(h.shape[2])
            y = att(h.permute(0, 3, 2, 1).reshape(B * T, N, s.n)).reshape(B, T, N, s.n).permute(0, 3, 2, 1)
            h = b.seq_net(y.reshape(B * s.n, N, T)).reshape(B, s.n, N, T)
        out = [s.a.output[i](h[:, i]).reshape(B, 2, w, T) for i, w in enumerate(s.w)]
        return torch.cat(out, 2)

def bands(s, w):
    # The app's part: each band at unit power, its level as a logarithm (these overflow half precision).
    out, lev, at = [], [], 0
    for b in w:
        x = s[:, :, at:at + b]; at += b; p = (x.pow(2).sum((1, 2), keepdim=True) + 1.1920929e-07).sqrt(); out.append(x / p); lev.append(torch.log(p)[:, :, 0])
    return torch.cat(out, 2), torch.cat(lev, 1)

def stft(x): return torch.view_as_real(torch.stft(x, 882, 441, window=torch.hann_window(882), return_complex=True)).permute(0, 3, 1, 2)
def istft(s, n): return torch.istft(torch.view_as_complex(s.permute(0, 2, 3, 1).contiguous()), 882, 441, window=torch.hann_window(882), length=n)


core = Core(apollo().to('mps'), FRAMES).eval()
torch.manual_seed(1)
spec, level = bands(stft(torch.randn(2, 441 * (FRAMES - 1)) * 0.05), core.w)
traced = torch.jit.trace(core, (spec.to('mps'), level.to('mps')), check_trace=False)
OUT.mkdir(parents=True, exist_ok=True)
traced.save(OUT / 'traced.pt')
model = ct.convert(torch.jit.load(OUT / 'traced.pt', map_location='cpu'), inputs=[ct.TensorType('spec', spec.shape), ct.TensorType('level', level.shape)],
                   outputs=[ct.TensorType('clean')], convert_to='mlprogram', compute_precision=ct.precision.FLOAT16, minimum_deployment_target=ct.target.iOS17)
model.author = 'Kai Li and Yi Luo (Apollo); converted for Yingxia'
model.license = 'CC BY-SA 4.0'
package = OUT / 'Apollo.mlpackage'
model.save(str(package))
(OUT / 'traced.pt').unlink()

ID = 'music-enhance-apollo'
files = []
for file in sorted(f for f in package.rglob('*') if f.is_file()):
    name = file.relative_to(package).as_posix(); path = f'music/{ID}/{name}'
    (OUT / 'cdn' / path).parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(file, OUT / 'cdn' / path)
    data = file.read_bytes()
    files.append({'path': path, 'name': name, 'size': len(data), 'sha256': hashlib.sha256(data).hexdigest()})
(OUT / 'cdn/entry.json').write_text(json.dumps({'id': ID, 'kind': 'coreml', 'license': 'CC BY-SA 4.0, JusperLee/Apollo', 'files': files}, indent=1))
print(sum(f['size'] for f in files), 'bytes in', len(files), 'files')
