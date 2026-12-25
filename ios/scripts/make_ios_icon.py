"""生成 iOS 1024x1024 应用图标（无透明通道，圆角由系统自动裁切）。用法：python -X utf8 ios/scripts/make_ios_icon.py"""
import json
import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent.parent
OUT = ROOT / "ios/D101App/Resources/Assets.xcassets/AppIcon.appiconset"
BG = (28, 38, 34)
BRASS = (201, 162, 84)
DARK = (120, 90, 40)
PAPER = (238, 226, 198)
S = 1024


def render() -> Image.Image:
    im = Image.new("RGB", (S, S), BG)
    d = ImageDraw.Draw(im)
    c, r = S / 2, S / 2 * 0.78
    hexa = [(c + r * math.sin(math.radians(60 * i)), c - r * math.cos(math.radians(60 * i))) for i in range(6)]
    tri = [(c + r * 0.62 * math.sin(math.radians(120 * i)), c - r * 0.62 * math.cos(math.radians(120 * i))) for i in range(3)]
    w = int(r * 0.05)
    d.polygon(hexa, fill=(52, 66, 58))
    d.polygon(tri, fill=(70, 86, 74))
    for i, t in enumerate(tri):
        for k in (-1, 0, 1):
            d.line([t, hexa[(2 * i + k) % 6]], fill=DARK, width=w)
    d.line(tri + [tri[0], tri[1]], fill=BRASS, width=w, joint="curve")
    d.line(hexa + [hexa[0], hexa[1]], fill=BRASS, width=int(w * 1.6), joint="curve")
    cy, ew, eh = c + r * 0.06, r * 0.30, r * 0.17
    pts = [(c - ew + 2 * ew * t / 40, cy - eh * math.sin(math.pi * t / 40)) for t in range(41)]
    pts += [(c + ew - 2 * ew * t / 40, cy + eh * math.sin(math.pi * t / 40)) for t in range(41)]
    d.polygon(pts, fill=PAPER)
    d.ellipse([c - eh * 0.72, cy - eh * 0.72, c + eh * 0.72, cy + eh * 0.72], fill=(46, 92, 70))
    d.ellipse([c - eh * 0.2, cy - eh * 0.66, c + eh * 0.2, cy + eh * 0.66], fill=(12, 16, 14))
    return im


OUT.mkdir(parents=True, exist_ok=True)
render().save(OUT / "AppIcon.png", format="PNG")
contents = {
    "images": [
        {
            "filename": "AppIcon.png",
            "idiom": "universal",
            "platform": "ios",
            "size": "1024x1024",
        }
    ],
    "info": {"author": "xcode", "version": 1},
}
(OUT / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")
(OUT.parent / "Contents.json").write_text(json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n", encoding="utf-8")
print("已生成", OUT / "AppIcon.png")
