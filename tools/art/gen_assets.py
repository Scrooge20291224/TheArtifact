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

from PIL import Image, ImageDraw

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
    bake_sfx()
