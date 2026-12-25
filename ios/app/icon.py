"""iOS 图标：缝线皮革上放着一枚镶黄铜边的二十面骰，正面嵌一只眼。
系统不会给 /Applications 里的程序裁圆角，所以圆角直接画进图片。单独运行时输出预览：python icon.py 预览.png"""
import math
import sys

import numpy as np
from PIL import Image, ImageFilter

N = 912            # 114 的 8 倍
RADIUS = 20 / 114  # 与系统图标相同：57 点宽，圆角 10 点


def blur(a, r):
    im = Image.fromarray(np.uint8(np.clip(a, 0, 1) * 255))
    return np.asarray(im.filter(ImageFilter.GaussianBlur(r)), np.float32) / 255


def step(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def mix(a, b, m):
    return a * (1 - m[..., None]) + np.asarray(b, np.float32) * m[..., None]


def unit(v):
    v = np.asarray(v, np.float32)
    return v / np.linalg.norm(v, axis=-1, keepdims=True)


def noise(rng, cells):
    im = Image.fromarray(rng.random((cells, cells)).astype(np.float32), 'F')
    return np.asarray(im.resize((N, N), Image.Resampling.BICUBIC))


def box(x, y, half, r):
    """到圆角方框边缘的距离，内部为负"""
    qx, qy = np.abs(x) - half + r, np.abs(y) - half + r
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r


def grain(rng, cell):
    """皮革的颗粒：每个小格一个凸起，之间是细纹"""
    k = N // cell + 3
    px, py = rng.random((k, k)), rng.random((k, k))
    y, x = np.mgrid[0:N, 0:N].astype(np.float32) / cell + 1
    ix, iy = x.astype(int), y.astype(int)
    a = b = np.full((N, N), 9, np.float32)
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            jx, jy = np.clip(ix + dx, 0, k - 1), np.clip(iy + dy, 0, k - 1)
            d = np.hypot(jx + px[jy, jx] - x, jy + py[jy, jx] - y)
            a, b = np.minimum(a, d), np.minimum(np.maximum(a, d), b)
    return step(0, 0.45, b - a)


def leather(rng, x, y):
    h = blur(grain(rng, 19), 3.2) * 0.62 + noise(rng, 14) * 0.5
    gy, gx = np.gradient(h)
    light = np.clip(1 + (gx + gy) * 8, 0.55, 1.5)
    tone = 1.12 - 0.26 * (y + 1) / 2 - 0.34 * np.clip(np.hypot(x, y * 0.95 + 0.12) - 0.25, 0, 1.2)
    base = np.array([0.60, 0.315, 0.155], np.float32) * (0.93 + 0.14 * noise(rng, 7))[..., None]
    return base * (light * tone)[..., None]


def stitches(c, x, y):
    half, r = 0.872, 2 * RADIUS - 0.128
    d = box(x, y, half, r)
    c = c * (1 - 0.50 * np.exp(-(d / 0.030) ** 2))[..., None]                 # 压出的凹槽
    c = c * (1 + 0.16 * np.exp(-((d - 0.045) / 0.014) ** 2))[..., None]
    # 沿圆角方框走一圈的弧长，用来分针脚
    s, arc = half - r, math.pi / 2 * r
    ax, ay = np.abs(x), np.abs(y)
    corner = r * np.arctan2(np.maximum(ay - s, 1e-6), np.maximum(ax - s, 1e-6))
    along = np.where(ay <= s, ay, np.where(ax <= s, s + arc + (s - ax), s + corner))
    total = 2 * s + arc
    pitch = total / 7
    t = (np.mod(along, pitch) / pitch - 0.5) * pitch
    q = np.hypot(np.maximum(np.abs(t) - pitch * 0.25, 0), d) / 0.0235
    shade = np.sqrt(np.clip(1 - q ** 2, 0, 1))
    twist = 0.90 + 0.10 * np.sin((t + d) * 190)
    thread = np.array([0.95, 0.83, 0.60], np.float32) * ((0.50 + 0.55 * shade) * twist)[..., None]
    shadow = np.roll(step(1.5, 0.7, q), (7, 3), (0, 1))
    c = c * (1 - 0.45 * shadow)[..., None]
    return mix(c, thread, step(1.05, 0.90, q))


def turn(ax, ay):
    ca, sa, cb, sb = math.cos(ax), math.sin(ax), math.cos(ay), math.sin(ay)
    return np.array([[cb, 0, sb], [0, 1, 0], [-sb, 0, cb]]) @ np.array([[1, 0, 0], [0, ca, -sa], [0, sa, ca]])


def solid():
    """二十面体各面的法线，转到一个面正对前方、尖朝上"""
    g = (1 + 5 ** 0.5) / 2
    v = [p for a in (-1, 1) for b in (-g, g) for p in ((0, a, b), (a, b, 0), (b, 0, a))]
    v = unit(np.array(v))
    near = np.min([np.linalg.norm(v[0] - w) for w in v[1:]]) * 1.01
    k = range(len(v))
    faces = [(a, b, c) for a in k for b in k for c in k if a < b < c and max(np.linalg.norm(v[a] - v[b]), np.linalg.norm(v[b] - v[c]), np.linalg.norm(v[a] - v[c])) < near]
    z = unit(v[list(faces[0])].mean(0))
    up = unit(v[faces[0][0]] - z * (v[faces[0][0]] @ z))
    basis = np.array([np.cross(up, z), up, z])
    n = unit(np.array([v[list(f)].mean(0) for f in faces]) @ basis.T)
    return n, float(np.linalg.norm(v[list(faces[0])].mean(0)))


def die(c, rng, x, y):
    R, cy = 0.745, 0.004
    n, d = solid()
    front = int(np.argmax(n[:, 2]))
    m = turn(math.radians(7), math.radians(-6))
    n = n @ m.T
    X, Y = x / R, -(y - cy) / R
    up, down = [i for i in range(20) if n[i, 2] > 1e-3], [i for i in range(20) if n[i, 2] < -1e-3]
    zs = np.stack([(d - n[i, 0] * X - n[i, 1] * Y) / n[i, 2] for i in up])
    back = np.max(np.stack([(d - n[i, 0] * X - n[i, 1] * Y) / n[i, 2] for i in down]), 0)
    order = np.sort(zs, 0)
    top = order[0]
    inside = step(-0.004, 0.035, top - back)
    # 影子：贴着的一层深，散开的一层浅
    for dy, r, k in ((14, 9, 0.55), (46, 34, 0.62)):
        c = c * (1 - k * np.roll(blur(inside, r), dy, 0))[..., None]
    w = np.exp(-(zs - top) * 42)
    w /= w.sum(0)
    nn = unit(np.tensordot(np.moveaxis(w, 0, -1), n[up], 1))
    which = np.argmin(zs, 0)
    L = unit([-0.42, 0.80, 0.62])
    diffuse = np.clip(nn @ L, 0, 1)
    H = unit(L + np.array([0, 0, 1]))
    spec = np.clip(nn @ H, 0, 1)
    # 墨绿树脂，带一点云絮；朝上的面亮，朝下的面暗
    swirl = noise(rng, 9) * 0.6 + noise(rng, 21) * 0.4
    flat = np.clip(n[up] @ L, 0, 1)[which]
    tone = 0.31 + 0.90 * flat + 0.22 * (Y + 1) / 2 * flat
    body = np.array([0.085, 0.40, 0.285], np.float32) * (tone * (0.80 + 0.42 * swirl))[..., None]
    body = body + np.array([0.85, 1.0, 0.92], np.float32) * (0.75 * spec ** 38 + 0.16 * spec ** 6)[..., None]
    rim = np.clip(1 - nn[..., 2], 0, 1) ** 3
    body = body + np.array([0.75, 0.55, 0.30], np.float32) * (0.30 * rim * (Y < 0.2))[..., None]
    # 黄铜棱线：中间高两边低，按朝向上色
    ridge = order[1] - top
    edge = step(0.082, 0.050, ridge)
    outline = step(0.125, 0.070, top - back)
    metal = np.maximum(edge, outline)
    gy, gx = np.gradient(blur(np.maximum(step(0.085, 0.0, ridge), outline * 0.9), 3))
    slope = np.clip(0.50 + (gx * 0.55 + gy) * 13 + 0.36 * (diffuse - 0.5), 0, 1)
    dark, mid, lit = (np.array(v, np.float32) for v in ([0.36, 0.20, 0.06], [0.86, 0.62, 0.25], [1.0, 0.95, 0.72]))
    brass = np.where(slope[..., None] < 0.5, dark + (mid - dark) * (slope * 2)[..., None], mid + (lit - mid) * (slope * 2 - 1)[..., None])
    groove = np.maximum(step(0.115, 0.082, ridge), step(0.165, 0.125, top - back))
    body = body * (1 - 0.45 * groove)[..., None]
    body = mix(body, brass, metal)
    # 正面的眼：在那个面自己的平面上画
    P = np.stack([X, Y, top], -1) @ m
    body = eye(body, P[..., 0], P[..., 1] + 0.015, which == up.index(front))
    return mix(c, body, inside)


def eye(c, u, v, face):
    w, h = 0.335, 0.185
    k = (w * w + h * h) / (2 * h)
    almond = np.maximum(np.hypot(u, v + k - h), np.hypot(u, v - k + h)) - k
    face = face.astype(np.float32)
    c = c * (1 - 0.55 * face * step(0.055, 0.0, almond))[..., None]
    ring = step(0.034, 0.024, almond) * face
    c = mix(c, [0.90, 0.66, 0.28], ring)
    c = mix(c, [1.0, 0.92, 0.66], ring * step(-0.02, 0.10, v) * 0.8)
    white = step(0.004, -0.006, almond) * face
    ivory = np.array([0.97, 0.92, 0.79], np.float32) * (0.62 + 0.38 * step(0.0, -0.075, almond) - 0.22 * step(0.02, 0.17, v))[..., None]
    c = c * (1 - white[..., None]) + ivory * white[..., None]
    r = np.hypot(u, v)
    a = np.arctan2(v, u)
    iris = step(0.150, 0.140, r) * white
    glow = np.array([0.98, 0.56, 0.10], np.float32) * ((0.55 + 0.60 * step(0.13, 0.03, r) - 0.35 * v / 0.15) * (0.92 + 0.10 * np.sin(a * 23)))[..., None]
    c = c * (1 - iris[..., None]) + glow * iris[..., None]
    c = mix(c, [0.20, 0.08, 0.02], step(0.022, 0.006, np.abs(r - 0.146)) * white * 0.8)
    slit = np.maximum(np.hypot(u - 0.185, v), np.hypot(u + 0.185, v)) - 0.226
    c = mix(c, [0.05, 0.02, 0.01], step(0.006, -0.006, slit) * white)
    return mix(c, [1, 1, 1], step(0.042, 0.026, np.hypot(u + 0.062, v - 0.068)) * white * 0.95)


def icon():
    rng = np.random.default_rng(101)
    y, x = (np.mgrid[0:N, 0:N].astype(np.float32) + 0.5) / N * 2 - 1
    c = die(stitches(leather(rng, x, y), x, y), rng, x, y)
    d = box(x, y, 1, 2 * RADIUS)
    # 边缘倒角：上沿受光，下沿背光
    bevel = step(-0.045, -0.004, d)
    c = c * (1 - 0.50 * bevel * step(-0.5, 0.9, y))[..., None]
    c = mix(c, [1.0, 0.86, 0.66], bevel * step(-0.55, -0.97, y) * 0.62)
    a = np.clip(0.5 - d * N / 2, 0, 1)
    return Image.fromarray(np.uint8(np.clip(np.dstack([c, a]), 0, 1) * 255), 'RGBA')


if __name__ == '__main__':
    im = icon()
    sheet = Image.new('RGBA', (1180, 520), (92, 104, 120, 255))
    for size, at, show in ((114, (20, 20), 456), (114, (500, 20), 114), (57, (640, 20), 57), (58, (720, 20), 58), (29, (800, 20), 29)):
        s = im.resize((size, size), Image.Resampling.LANCZOS) if show != 456 else im.resize((456, 456), Image.Resampling.LANCZOS)
        sheet.paste(s, at, s)
    for k, size in enumerate((57, 29)):
        s = im.resize((size, size), Image.Resampling.LANCZOS).resize((size * 4, size * 4), Image.Resampling.NEAREST)
        sheet.paste(s, (500 + k * 250, 180), s)
    sheet.convert('RGB').save(sys.argv[1])
