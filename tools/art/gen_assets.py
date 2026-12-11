"""TheArtifact 素材流水线：贴图后处理 + 音效合成。

用途
----
1. 把 AI 生成的三张 2048 贴图（ground / wall / hull）右下角的水印抹掉，
   再降到 1024 转成 PNG，落到 `assets/tex/`。
2. 用标准库合成五类音效，落到 `assets/sfx/`：
   开火（轻/重）、命中、爆炸、引擎循环。

依赖：Pillow（贴图）；音效只用标准库。

用法
----
    python tools/art/gen_assets.py

注意：贴图源文件是 `assets/tex/*.jpg`，本脚本会覆盖生成 `assets/tex/*.png`，
不改动源图；重跑是幂等的。
"""

from __future__ import annotations

import math
import os
import random
import struct
import wave

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TEX_DIR = os.path.join(ROOT, "assets", "tex")
SFX_DIR = os.path.join(ROOT, "assets", "sfx")

TEX_NAMES = ["ground", "wall", "hull"]
SRC_SIZE = 2048
OUT_SIZE = 1024
# 水印占据右下角这一块；用左上方向平移的图块覆盖它，保持可平铺
PATCH_BOX = (1690, 1690, SRC_SIZE, SRC_SIZE)
PATCH_SHIFT = 430
FEATHER = 48


def patch_watermark(img: Image.Image) -> Image.Image:
    x0, y0, x1, y1 = PATCH_BOX
    w, h = x1 - x0, y1 - y0
    src = img.crop((x0 - PATCH_SHIFT, y0 - PATCH_SHIFT, x1 - PATCH_SHIFT, y1 - PATCH_SHIFT))
    mask = Image.new("L", (w, h), 0)
    px = mask.load()
    for j in range(h):
        for i in range(w):
            edge = min(i, w - 1 - i, j, h - 1 - j)
            px[i, j] = 255 if edge >= FEATHER else int(255 * edge / FEATHER)
    img = img.copy()
    img.paste(src, (x0, y0), mask)
    return img


def bake_textures() -> None:
    if not os.path.isdir(TEX_DIR):
        print("[tex] 缺少目录:", TEX_DIR)
        return
    for name in TEX_NAMES:
        src_path = os.path.join(TEX_DIR, name + ".jpg")
        if not os.path.isfile(src_path):
            print("[tex] 跳过（没有源图）:", src_path)
            continue
        img = Image.open(src_path).convert("RGB")
        if img.size != (SRC_SIZE, SRC_SIZE):
            img = img.resize((SRC_SIZE, SRC_SIZE), Image.LANCZOS)
        img = patch_watermark(img)
        img = img.resize((OUT_SIZE, OUT_SIZE), Image.LANCZOS)
        out_path = os.path.join(TEX_DIR, name + ".png")
        img.save(out_path, "PNG", optimize=True)
        print("[tex] 写出", out_path, img.size)


# ---------------------------------------------------------------- 模块材质
#
# 六类材质各生成一张 256² 可平铺灰度图，运行时由模块配色染成最终颜色。
# 形体仍由模块多边形决定，纹理只负责"这一块是什么功能"：
#   装甲（筋板+铆钉）/ 武器（炮钢沟槽）/ 骨架（斜撑）/ 机械（齿轮）
#   / 电路（走线网格）/ 发动机（散热格栅）
MAT_NAMES = ["armor", "weapon", "frame", "machine", "electric", "engine"]
MAT_SIZE = 256
MAT_GAIN = {
    "armor": 1.0,
    "weapon": 0.80,
    "frame": 0.95,
    "machine": 1.0,
    "electric": 0.90,
    "engine": 0.95,
}


def _noise_base(size: int, seed: int) -> Image.Image:
    rnd = random.Random(seed)
    img = Image.new("L", (size, size))
    px = img.load()
    for y in range(size):
        for x in range(size):
            px[x, y] = 205 + rnd.randint(-26, 26)
    return img.filter(ImageFilter.GaussianBlur(1.1))


def _paint_armor(d: ImageDraw.ImageDraw, size: int) -> None:
    for k in range(0, size + 1, 64):
        d.line([(k, 0), (k, size)], fill=150, width=2)
        d.line([(0, k), (size, k)], fill=150, width=2)
    for j in range(8, size, 64):
        for i in range(8, size, 64):
            d.ellipse([i - 2, j - 2, i + 2, j + 2], fill=238)
            d.ellipse([i + 20, j - 3, i + 24, j + 1], fill=160)


def _paint_weapon(d: ImageDraw.ImageDraw, size: int) -> None:
    for y in range(0, size, 16):
        d.line([(0, y), (size, y)], fill=118, width=3)
        d.line([(0, y + 6), (size, y + 6)], fill=212, width=1)
    rnd = random.Random(31)
    for _ in range(12):
        y = rnd.randrange(size)
        x = rnd.randrange(size)
        d.line([(x, y), (min(size, x + 40), y)], fill=228, width=1)


def _paint_frame(d: ImageDraw.ImageDraw, size: int) -> None:
    for k in range(-size, size * 2, 40):
        d.line([(k, 0), (k + size, size)], fill=148, width=4)
        d.line([(k + size, 0), (k, size)], fill=168, width=2)


def _paint_machine(d: ImageDraw.ImageDraw, size: int) -> None:
    for y in range(22, size, 48):
        for x in range(22, size, 48):
            d.ellipse([x - 14, y - 14, x + 14, y + 14], outline=128, width=4)
            d.ellipse([x - 4, y - 4, x + 4, y + 4], fill=242)
            for a in range(0, 360, 60):
                px = x + int(17 * math.cos(math.radians(a)))
                py = y + int(17 * math.sin(math.radians(a)))
                d.ellipse([px - 2, py - 2, px + 2, py + 2], fill=160)


def _paint_electric(d: ImageDraw.ImageDraw, size: int) -> None:
    for k in range(0, size, 32):
        d.line([(k, 0), (k, size)], fill=108, width=1)
        d.line([(0, k), (size, k)], fill=108, width=1)
    rnd = random.Random(21)
    for _ in range(9):
        x = rnd.randrange(size)
        y = rnd.randrange(size)
        pts = [(x, y)]
        for _ in range(4):
            x = max(0, min(size - 1, x + rnd.choice([-32, 32])))
            y = max(0, min(size - 1, y + rnd.choice([-32, 32])))
            pts.append((x, y))
        d.line(pts, fill=235, width=2)
        d.ellipse([x - 3, y - 3, x + 3, y + 3], fill=250)


def _paint_engine(d: ImageDraw.ImageDraw, size: int) -> None:
    for x in range(10, size, 26):
        d.rounded_rectangle([x, 0, x + 14, size], radius=6, fill=116, outline=222, width=2)
        for y in range(14, size, 28):
            d.line([(x + 4, y), (x + 10, y)], fill=188, width=2)


MAT_PAINTERS = {
    "armor": _paint_armor,
    "weapon": _paint_weapon,
    "frame": _paint_frame,
    "machine": _paint_machine,
    "electric": _paint_electric,
    "engine": _paint_engine,
}


def bake_materials() -> None:
    os.makedirs(TEX_DIR, exist_ok=True)
    for idx, name in enumerate(MAT_NAMES):
        img = _noise_base(MAT_SIZE, seed=7 + idx)
        d = ImageDraw.Draw(img)
        MAT_PAINTERS[name](d, MAT_SIZE)
        gain = MAT_GAIN[name]
        img = img.point(lambda v, g=gain: max(0, min(255, int(v * g))))
        out_path = os.path.join(TEX_DIR, "mat_%s.png" % name)
        img.save(out_path, "PNG", optimize=True)
        print("[mat] 写出", out_path, img.size)


SAMPLE_RATE = 44100


def _write_wav(path: str, samples: list[float], peak: float = 0.9) -> None:
    top = max(1e-6, max(abs(s) for s in samples))
    gain = peak / top
    data = bytearray()
    for s in samples:
        v = int(max(-1.0, min(1.0, s * gain)) * 32767)
        data += struct.pack("<h", v)
    with wave.open(path, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(SAMPLE_RATE)
        f.writeframes(bytes(data))
    print("[sfx] 写出", path, "%.2fs" % (len(samples) / SAMPLE_RATE))


def _lowpass(samples: list[float], alpha: float) -> list[float]:
    out = []
    prev = 0.0
    for s in samples:
        prev += alpha * (s - prev)
        out.append(prev)
    return out


def _highpass(samples: list[float], alpha: float) -> list[float]:
    low = _lowpass(samples, alpha)
    return [s - l for s, l in zip(samples, low)]


def fire_light() -> list[float]:
    random.seed(11)
    n = int(0.16 * SAMPLE_RATE)
    noise = [random.uniform(-1.0, 1.0) for _ in range(n)]
    noise = _highpass(noise, 0.35)
    out = []
    for i in range(n):
        t = i / SAMPLE_RATE
        env = math.exp(-t * 42.0)
        body = math.sin(2.0 * math.pi * 96.0 * t) * math.exp(-t * 26.0) * 0.9
        out.append(noise[i] * env * 0.75 + body)
    return out


def fire_heavy() -> list[float]:
    random.seed(23)
    n = int(0.5 * SAMPLE_RATE)
    noise = [random.uniform(-1.0, 1.0) for _ in range(n)]
    noise = _lowpass(noise, 0.22)
    out = []
    for i in range(n):
        t = i / SAMPLE_RATE
        env = math.exp(-t * 11.0)
        sub = math.sin(2.0 * math.pi * 58.0 * t) * math.exp(-t * 6.0)
        click = math.sin(2.0 * math.pi * 320.0 * t) * math.exp(-t * 60.0) * 0.5
        out.append(noise[i] * env * 0.9 + sub * 0.8 + click)
    return out


def impact() -> list[float]:
    random.seed(37)
    n = int(0.12 * SAMPLE_RATE)
    noise = [random.uniform(-1.0, 1.0) for _ in range(n)]
    noise = _highpass(noise, 0.6)
    out = []
    for i in range(n):
        t = i / SAMPLE_RATE
        env = math.exp(-t * 60.0)
        ring = math.sin(2.0 * math.pi * 1450.0 * t) * math.exp(-t * 32.0)
        out.append(noise[i] * env * 0.6 + ring * 0.5)
    return out


def explosion() -> list[float]:
    random.seed(53)
    n = int(1.15 * SAMPLE_RATE)
    noise = [random.uniform(-1.0, 1.0) for _ in range(n)]
    noise = _lowpass(noise, 0.08)
    out = []
    for i in range(n):
        t = i / SAMPLE_RATE
        env = math.exp(-t * 3.4) * (1.0 - math.exp(-t * 90.0))
        sub = math.sin(2.0 * math.pi * 44.0 * t) * math.exp(-t * 2.2)
        crack = math.sin(2.0 * math.pi * 180.0 * t) * math.exp(-t * 16.0) * 0.4
        out.append(noise[i] * env * 1.2 + sub * 0.9 + crack)
    return out


def engine_loop() -> list[float]:
    """1 秒整循环：所有分量都是整数周期，接回去听不出断点。"""
    n = SAMPLE_RATE
    out = []
    for i in range(n):
        t = i / SAMPLE_RATE
        a = math.sin(2.0 * math.pi * 55.0 * t)
        b = math.sin(2.0 * math.pi * 110.0 * t + 0.7) * 0.45
        c = math.sin(2.0 * math.pi * 165.0 * t + 1.9) * 0.18
        # 缓慢的抖动，也是整数周期（4 Hz）
        wob = 0.85 + 0.15 * math.sin(2.0 * math.pi * 4.0 * t)
        out.append((a + b + c) * wob)
    return out


def bake_sfx() -> None:
    os.makedirs(SFX_DIR, exist_ok=True)
    _write_wav(os.path.join(SFX_DIR, "fire_light.wav"), fire_light(), 0.55)
    _write_wav(os.path.join(SFX_DIR, "fire_heavy.wav"), fire_heavy(), 0.75)
    _write_wav(os.path.join(SFX_DIR, "impact.wav"), impact(), 0.45)
    _write_wav(os.path.join(SFX_DIR, "explosion.wav"), explosion(), 0.95)
    _write_wav(os.path.join(SFX_DIR, "engine_loop.wav"), engine_loop(), 0.35)


if __name__ == "__main__":
    bake_textures()
    bake_materials()
    bake_sfx()
