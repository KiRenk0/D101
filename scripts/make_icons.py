"""生成应用图标：黄铜色二十面骰，中央一只眼。用法：python scripts/make_icons.py"""
import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
BG = (28, 38, 34, 255)
BRASS = (201, 162, 84, 255)
DARK = (120, 90, 40, 255)
PAPER = (238, 226, 198, 255)
S = 1024


def die(scale: float, bg) -> Image.Image:
    im = Image.new("RGBA", (S, S), bg)
    d = ImageDraw.Draw(im)
    c, r = S / 2, S / 2 * scale
    hexa = [(c + r * math.sin(math.radians(60 * i)), c - r * math.cos(math.radians(60 * i))) for i in range(6)]
    tri = [(c + r * 0.62 * math.sin(math.radians(120 * i)), c - r * 0.62 * math.cos(math.radians(120 * i))) for i in range(3)]
    w = int(r * 0.05)
    d.polygon(hexa, fill=(52, 66, 58, 255))
    d.polygon(tri, fill=(70, 86, 74, 255))
    for i, t in enumerate(tri):
        for k in (-1, 0, 1):
            d.line([t, hexa[(2 * i + k) % 6]], fill=DARK, width=w)
    d.line(tri + [tri[0], tri[1]], fill=BRASS, width=w, joint="curve")
    d.line(hexa + [hexa[0], hexa[1]], fill=BRASS, width=int(w * 1.6), joint="curve")
    # 眼：两段圆弧
    cy, ew, eh = c + r * 0.06, r * 0.30, r * 0.17
    pts = [(c - ew + 2 * ew * t / 40, cy - eh * math.sin(math.pi * t / 40)) for t in range(41)]
    pts += [(c + ew - 2 * ew * t / 40, cy + eh * math.sin(math.pi * t / 40)) for t in range(41)]
    d.polygon(pts, fill=PAPER)
    d.ellipse([c - eh * 0.72, cy - eh * 0.72, c + eh * 0.72, cy + eh * 0.72], fill=(46, 92, 70, 255))
    d.ellipse([c - eh * 0.2, cy - eh * 0.66, c + eh * 0.2, cy + eh * 0.66], fill=(12, 16, 14, 255))
    return im


def rounded(im: Image.Image, radius: float) -> Image.Image:
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle([0, 0, S - 1, S - 1], radius=int(S * radius), fill=255)
    out = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    out.paste(im, mask=m)
    return out


(ROOT / "build").mkdir(exist_ok=True)
rounded(die(0.8, BG), 0.2).resize((512, 512), Image.LANCZOS).save(ROOT / "build/icon.png")

res = ROOT / "android/app/src/main/res"
full, fore = die(0.78, BG), die(0.56, (0, 0, 0, 0))
for name, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
    d = res / f"mipmap-{name}"
    rounded(full, 0.2).resize((px, px), Image.LANCZOS).save(d / "ic_launcher.png")
    rounded(full, 0.5).resize((px, px), Image.LANCZOS).save(d / "ic_launcher_round.png")
    fg = px * 108 // 48
    fore.resize((fg, fg), Image.LANCZOS).save(d / "ic_launcher_foreground.png")
for f in res.glob("drawable*/splash.png"):
    w, h = Image.open(f).size
    im = Image.new("RGB", (w, h), BG[:3])
    k = min(w, h) // 3
    logo = die(0.9, (0, 0, 0, 0)).resize((k, k), Image.LANCZOS)
    im.paste(logo, ((w - k) // 2, (h - k) // 2), logo)
    im.save(f)
print("ok")
