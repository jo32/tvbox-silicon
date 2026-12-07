# Fits split.py's layers for the app: each layer cropped to what it draws (its box, in shares of the canvas, is the one
# StudioTurntable.layers has; keep the two in step), and the iPhone/iPad copies scaled to what a phone draws at most (the
# 296 pt deck at 1.15x, 3x pixels: about 1060 px across the canvas). Decoded, the full-size layers held ~52 MB while shown.
# Run from the repo root after split.py: uv run --with pillow python3 Design/vinyl/fit.py <dir with split.py's PNGs>
import pathlib, sys
from PIL import Image
source = pathlib.Path(sys.argv[1])
W, H = 1722, 1737
# Pixel boxes on the 3x canvas (left, top, right, bottom), 2 px clear of what's drawn.
boxes = {'arm': (851, 191, 1544, 1212), 'overlay': (410, 419, 1306, 1315), 'spindle': (814, 821, 902, 909), 'base': (0, 0, W, H)}
phone = 1060 / W
for platform in ['iOS', 'macOS', 'tvOS']:
    for name, box in boxes.items():
        image = Image.open(source / f'vinyl-{name}.png').convert('RGBA')
        assert image.size == (W, H), image.size
        image = image.crop(box)
        if platform == 'iOS':
            image = image.resize((round(image.width * phone), round(image.height * phone)), Image.LANCZOS)
        image.save(f'Config/{platform}/Assets.xcassets/Vinyl{name.capitalize()}.imageset/vinyl-{name}.png', optimize=True)
    noise = Image.open(source / 'vinyl-noise.png')
    if platform == 'iOS':
        # Drawn 306 of the design's 563 points across the deck: ~560 px on a phone.
        noise = noise.resize((560, 560), Image.LANCZOS)
    noise.save(f'Config/{platform}/Assets.xcassets/VinylNoise.imageset/vinyl-noise.png', optimize=True)
for name, (l, t, r, b) in boxes.items():
    print(f'{name}: CGRect(x: {l / W:.5f}, y: {t / H:.5f}, width: {(r - l) / W:.5f}, height: {(b - t) / H:.5f})')
