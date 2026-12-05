# Splits the Figma community "Vinyl player component" SVG export (vinyl.svg beside this script, not in the repo) into layers on one canvas (the body's shadow box), rendered by Chrome at 3x:
# base (body, seams, record shadow, tonearm base, knob), overlay (record rings + red label, drawn multiply),
# spindle, arm (tonearm + needle dot), and the record's noise texture.
import base64, re, subprocess, pathlib, sys
here = pathlib.Path(__file__).resolve().parent
lines = (here / 'vinyl.svg').read_text().split('\n')
X, Y, W, H = 278.376, 301.19, 574.394, 578.847
head = f'<svg width="{W}" height="{H}" viewBox="{X} {Y} {W} {H}" fill="none" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">'
defs_start = next(i for i, l in enumerate(lines) if l.startswith('<defs>'))
defs = '\n'.join(lines[defs_start:])  # through </svg>
L = lambda a, b: lines[a - 1:b]  # 1-based, inclusive

def svg(body):
    return head + '\n' + '\n'.join(body) + '\n' + defs

base = L(3, 13) + ['<rect x="415.972" y="431.665" width="315.79" height="315.79" fill="#777777"/>'] + L(15, 15) + L(50, 53) + L(61, 66) + L(74, 75)  # the knob's ticks are drawn by the app, lit to the volume
unblend = lambda ls: [l.replace(' style="mix-blend-mode:multiply"', '') for l in ls]
overlay = unblend(L(32, 46))
spindle = L(47, 49)
arm = L(54, 57)
layers = {'base': base, 'overlay': overlay, 'spindle': spindle, 'arm': arm}
chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
for name, body in layers.items():
    (here / f'{name}.svg').write_text(svg(body))
    out = here / f'vinyl-{name}.png'
    subprocess.run([chrome, '--headless=new', '--disable-gpu', '--hide-scrollbars', '--force-device-scale-factor=3',
                    '--default-background-color=00000000', f'--window-size={round(W)},{round(H)}',
                    f'--screenshot={out}', f'file://{here}/{name}.svg'], check=True, capture_output=True)
    print(name, out.stat().st_size)
# The noise texture, as the design has it.
m = re.search(r'<image id="image1_1_2"[^>]*href="data:image/(\w+);base64,([^"]+)"', '\n'.join(lines))
ext = m.group(1)
(here / f'vinyl-noise.{ext}').write_bytes(base64.b64decode(m.group(2)))
print('noise', ext)
