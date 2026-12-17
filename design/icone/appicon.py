# L'icône de Sillon (piste E, Lissajous) en PNG à chaque taille, dessinée 4 fois plus grande puis réduite.
import math, os, sys, json
from PIL import Image, ImageDraw
out = sys.argv[1]
DARK, GRID, AXIS, CREAM, MAGENTA = (20, 20, 20), (43, 42, 39), (74, 71, 64), (243, 239, 226), (247, 37, 133)

def curve(shift):
    return [(512 + 300 * math.sin(3 * t + shift), 512 + 300 * math.sin(2 * t + math.pi / 4))
            for t in [i * 2 * math.pi / 1440 for i in range(1441)]]

def render(size):
    S = size * 4
    k = S / 1024
    img = Image.new('RGBA', (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([100 * k, 100 * k, 924 * k, 924 * k], radius=185 * k, fill=DARK)
    # Le détail suit la taille : quadrillage complet en grand, allégé en moyen, absent en tout petit.
    if size >= 128:
        divisions, grid_w, cream_w, magenta_w, ticks = 10, 4, 11, 9, True
    elif size >= 64:
        divisions, grid_w, cream_w, magenta_w, ticks = 5, 8, 22, 18, False
    else:
        divisions, grid_w, cream_w, magenta_w, ticks = 0, 0, 52 if size <= 16 else 40, 42 if size <= 16 else 32, False
    if divisions:
        for i in range(1, divisions):
            g = 112 + 800 * i / divisions
            d.line([(g * k, 112 * k), (g * k, 912 * k)], fill=GRID, width=max(1, round(grid_w * k)))
            d.line([(112 * k, g * k), (912 * k, g * k)], fill=GRID, width=max(1, round(grid_w * k)))
        d.line([(112 * k, 512 * k), (912 * k, 512 * k)], fill=AXIS, width=max(1, round(grid_w * k)))
        d.line([(512 * k, 112 * k), (512 * k, 912 * k)], fill=AXIS, width=max(1, round(grid_w * k)))
    if ticks:
        for t in range(-400, 401, 40):
            if t:
                d.line([((512 + t) * k, 500 * k), ((512 + t) * k, 524 * k)], fill=AXIS, width=round(4 * k))
                d.line([(500 * k, (512 + t) * k), (524 * k, (512 + t) * k)], fill=AXIS, width=round(4 * k))
    for points, color, width in [(curve(0.35), MAGENTA, magenta_w), (curve(0), CREAM, cream_w)]:
        d.line([(x * k, y * k) for x, y in points], fill=color, width=round(width * k), joint='curve')
    # Tout ce qui dépasse du carré arrondi disparaît.
    mask = Image.new('L', (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle([100 * k, 100 * k, 924 * k, 924 * k], radius=185 * k, fill=255)
    alpha = Image.composite(img.getchannel('A'), Image.new('L', (S, S), 0), mask)
    img.putalpha(alpha)
    return img.resize((size, size), Image.LANCZOS)

images = []
for points in [16, 32, 128, 256, 512]:
    for scale in [1, 2]:
        px = points * scale
        name = f'icon_{points}x{points}{"@2x" if scale == 2 else ""}.png'
        render(px).save(os.path.join(out, name))
        images.append({"filename": name, "idiom": "mac", "scale": f"{scale}x", "size": f"{points}x{points}"})
json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, open(os.path.join(out, 'Contents.json'), 'w'), indent=2)
print(len(images), 'images')
