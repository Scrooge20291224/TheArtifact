"""程序化生成可平铺的工业贴图（无外部素材、无授权问题）。

用法（在仓库根目录）：
    python tools/gen_textures.py

输出：assets/textures/*.png，512×512，四边可无缝平铺。
所有随机数由固定种子驱动，重复运行结果一致。
"""
import os

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

SIZE = 512
RNG = np.random.default_rng(20261203)


def tileable_noise(size, cells, rng, octaves=3):
    """周期性值噪声：把低分辨率随机场平铺后放大，再裁中间，保证无缝。"""
    acc = np.zeros((size, size), dtype=np.float32)
    amp = 1.0
    total = 0.0
    for _ in range(octaves):
        low = max(2, cells)
        base = rng.random((low, low)).astype(np.float32)
        img = Image.fromarray((base * 255).astype(np.uint8), "L")
        big = Image.new("L", (low * 3, low * 3))
        for i in range(3):
            for j in range(3):
                big.paste(img, (i * low, j * low))
        big = big.resize((size * 3, size * 3), Image.BICUBIC)
        layer = np.asarray(big.crop((size, size, size * 2, size * 2)), dtype=np.float32) / 255.0
        acc += layer * amp
        total += amp
        amp *= 0.5
        cells *= 2
    return acc / total


def grain(size, rng, amount):
    return (rng.random((size, size)).astype(np.float32) - 0.5) * amount


def wrap_draw(draw_fn, size=SIZE):
    """把绘制动作按 3×3 偏移重复一遍，保证跨边界的线条在接缝处连续。"""
    for ox in (-size, 0, size):
        for oy in (-size, 0, size):
            draw_fn(ox, oy)


def cracks(layer, rng, count, color, width_range=(1, 2)):
    """裂缝：随机折线，带一圈分叉。"""
    draw = ImageDraw.Draw(layer)
    for _ in range(count):
        x, y = rng.integers(0, SIZE, 2)
        angle = rng.random() * np.pi * 2
        pts = [(int(x), int(y))]
        for _ in range(int(rng.integers(3, 7))):
            angle += (rng.random() - 0.5) * 1.4
            length = rng.integers(10, 36)
            x += int(np.cos(angle) * length)
            y += int(np.sin(angle) * length)
            pts.append((int(x), int(y)))
        w = int(rng.integers(width_range[0], width_range[1] + 1))

        def stroke(ox, oy, pts=pts, w=w):
            draw.line([(px + ox, py + oy) for px, py in pts], fill=color, width=w)

        wrap_draw(stroke)


def concrete():
    tex = tileable_noise(SIZE, 4, RNG) * 0.55 + 0.30
    tex += grain(SIZE, RNG, 0.06)
    tex = np.clip(tex, 0, 1)
    rgb = np.stack([tex * 1.00, tex * 0.99, tex * 0.95], axis=-1)
    img = Image.fromarray((rgb * 255).astype(np.uint8), "RGB")
    layer = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    cracks(layer, RNG, 7, (28, 27, 26, 150))
    img = Image.alpha_composite(img.convert("RGBA"), layer)
    # 油渍：低频噪声压暗
    stain = tileable_noise(SIZE, 3, RNG, octaves=2)
    arr = np.asarray(img, dtype=np.float32) / 255.0
    mask = np.clip((stain - 0.55) * 2.4, 0, 0.35)[..., None]
    arr[..., :3] *= (1.0 - mask)
    return Image.fromarray((np.clip(arr, 0, 1) * 255).astype(np.uint8), "RGBA")


def asphalt():
    tex = tileable_noise(SIZE, 6, RNG) * 0.25 + 0.13
    tex += grain(SIZE, RNG, 0.05)
    stones = (RNG.random((SIZE, SIZE)) > 0.985).astype(np.float32) * 0.12
    tex = np.clip(tex + stones, 0, 1)
    rgb = np.stack([tex * 1.00, tex * 0.98, tex * 0.96], axis=-1)
    img = Image.fromarray((rgb * 255).astype(np.uint8), "RGB").convert("RGBA")
    layer = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    cracks(layer, RNG, 5, (12, 12, 13, 170), (1, 2))
    return Image.alpha_composite(img, layer)


def steel_plate():
    """钢板：64px 面板、面板缝、铆钉、拉丝。"""
    base = tileable_noise(SIZE, 8, RNG) * 0.10 + 0.40
    brushed = (RNG.random((SIZE, 1)).astype(np.float32) - 0.5) * 0.05
    base = np.clip(base + brushed, 0, 1)
    rgb = np.stack([base * 0.92, base * 0.95, base * 1.00], axis=-1)
    img = Image.fromarray((rgb * 255).astype(np.uint8), "RGB").convert("RGBA")
    draw = ImageDraw.Draw(img)
    step = 64
    for x in range(0, SIZE, step):
        draw.line([(x, 0), (x, SIZE)], fill=(24, 27, 32, 220), width=3)
    for y in range(0, SIZE, step):
        draw.line([(0, y), (SIZE, y)], fill=(24, 27, 32, 220), width=3)
    for x in range(step // 2, SIZE, step):
        for y in range(step // 2, SIZE, step):
            draw.ellipse([x - 4, y - 4, x + 4, y + 4], fill=(96, 102, 112, 255))
            draw.ellipse([x - 3, y - 3, x + 1, y + 1], fill=(150, 158, 168, 255))
    arr = np.asarray(img, dtype=np.float32) / 255.0
    arr[..., :3] *= (1.0 - grain(SIZE, RNG, 0.10))[..., None]
    return Image.fromarray((np.clip(arr, 0, 1) * 255).astype(np.uint8), "RGBA")


def hazard():
    """黄黑斜纹：45°、周期 32，512 能被整除，四边天然对齐。"""
    yy, xx = np.mgrid[0:SIZE, 0:SIZE]
    band = ((xx + yy) // 32) % 2
    yellow = np.array([0.86, 0.70, 0.12], dtype=np.float32)
    black = np.array([0.10, 0.10, 0.11], dtype=np.float32)
    rgb = np.where(band[..., None] == 0, yellow, black)
    wear = tileable_noise(SIZE, 5, RNG)
    scratch = np.clip((wear - 0.62) * 1.8, 0, 0.55)[..., None]
    rgb = rgb * (1.0 - scratch) + np.array([0.35, 0.34, 0.33]) * scratch
    rgb += grain(SIZE, RNG, 0.05)[..., None]
    # 不画边框：平铺后会变成网格线，一眼看出是 Tile
    return Image.fromarray((np.clip(rgb, 0, 1) * 255).astype(np.uint8), "RGB").convert("RGBA")


def main():
    out = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "assets", "textures")
    os.makedirs(out, exist_ok=True)
    items = {
        "ground_concrete": concrete,
        "ground_asphalt": asphalt,
        "wall_steel_plate": steel_plate,
        "hazard_stripe": hazard,
    }
    for name, fn in items.items():
        img = fn()
        # 轻微锐化，避免放大后糊成一片
        img = img.filter(ImageFilter.UnsharpMask(radius=1.2, percent=55, threshold=2))
        path = os.path.join(out, name + ".png")
        img.save(path)
        print("wrote", path, img.size)


if __name__ == "__main__":
    main()
