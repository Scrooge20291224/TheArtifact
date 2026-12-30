#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""MapEditorTest.png → 地图 JSON 转换脚本（2026-12-29 规则，用户口述+确认）。

像素规则（1 像素 = --scale 世界像素，默认 20；R 直接当地形高度）：
  黑 (0,0,0)           平地。整张图输出一张覆盖全图的 ground 大 rect（现有
                       关卡惯例：地面垫底，地形叠在上面）。
  纯白 (255,255,255)   出生点 → player_spawn 区域（连通块逐个输出）。
  纯蓝 (0,0,255)       描边标记。画在地形矩形外圈 1px。它"算地形内部的一
                       部分"（用户原话）：转换时并入所包围的地形 rect——
                       即每像素按 20 世界像素计入区域尺寸。
  R>0, G=0, B=0        无敌地形，高度 = R → material "ground" + height。
                       （对齐 fall_damage.json 的"无敌常数台"写法：地形
                       本身不可破坏，车经斜坡/邻差门控可爬。）
  R>0, G>0, B=0        可破坏砖，高度 = R、每砖血量 = G → material "wall"
                       + height + brick(=--brick，默认 200) + hp=G
                       （region 级 hp 覆盖字段，level_loader 已支持）。
  R 渐变到 0 的条带    斜坡：亮端=坡顶，暗端(渐到黑)=坡脚 → material
                       "ground" + height {kind:"ramp", a, dir, L, H}。
                       渐变必须渐到黑（底端 R=0），否则报错。
  其他任何带 B>0 的颜色 非法（B 通道已被描边占用），报错并给出坐标。

斜坡 a/dir 语义（对齐 nature_stack._ramp_height）：
  t = clamp(dot(p-a, dir)/L, 0, 1)，h = t*H。a = 坡脚点（h=0），
  dir = 上坡方向（指向亮端），L = 坡长，H = 坡顶高（= 亮端 R 值）。
  斜坡亮端与同高常数块相连（描边同色互吸）时自动拆成
  「斜坡 region + 常数高台 region」，接缝高度连续。

连通块：按 G（血量）4-连通——斜坡每列 R 都不同，按精确 (R,G) 分会把
渐变切碎。块内 R 恒定 → 矩形（非矩形自动横条分解）；R 变化 → 必须是
单向线性渐变（每列/每行单一 R 值）。

用法：
  python tools/map_png_to_json.py 输入.png -o 输出.json [--id xxx] [--label xxx]
      [--mode freeplay] [--scale 20] [--brick 200] [--offset X Y]
坐标映射：图像 (px,py) → 世界 (px*scale + offset_x, py*scale + offset_y)
（Godot y 向下，与图像行号同向，不翻转）。offset 默认 0,0。
"""

import argparse
import json
import os
import sys
from collections import deque

from PIL import Image

BLACK = (0, 0, 0)
WHITE = (255, 255, 255)
BLUE = (0, 0, 255)


class ConvertError(Exception):
    pass


def decompose_rects(cells, warns):
    """像素集合 → 不相交矩形列表（横条分解；矩形原样返回 bbox）。"""
    cells = set(cells)
    x0 = min(p[0] for p in cells)
    y0 = min(p[1] for p in cells)
    x1 = max(p[0] for p in cells)
    y1 = max(p[1] for p in cells)
    if len(cells) == (x1 - x0 + 1) * (y1 - y0 + 1):
        return [(x0, y0, x1, y1)]
    warns.append("同一血量连通块不是矩形，已按横条自动分解成多块。")
    out = []
    for (x, y) in sorted(cells, key=lambda p: (p[1], p[0])):
        if (x, y) not in cells:
            continue
        w = 1
        while (x + w, y) in cells:
            w += 1
        hgt = 1
        while all((x + i, y + hgt) in cells for i in range(w)):
            hgt += 1
        for dy in range(hgt):
            for dx in range(w):
                cells.discard((x + dx, y + dy))
        out.append((x, y, x + w - 1, y + hgt - 1))
    return out


def split_profile(vals, warns, where):
    """剖面拆分：常数剖面 → None；否则按轴正向切段，返回 [("ramp", asc, n) |
    ("const", n), ...]——支持「坡-台-坡」（山崖南北两端各一斜坡，序章地图标准画法）。
    线性段从低到高渐变；底端 R=0 的带画出来就是黑色（与平地同色），
    所以可见剖面最低端 >0 时按"渐变到黑"解释：坡脚在暗端相邻的黑带里，
    斜坡 rect 只包住可见渐变带（h 在暗端边缘为 0，接缝连续）。"""
    lo, hi = min(vals), max(vals)
    if lo == hi:
        return None
    if lo > 0:
        warns.append(
            f"{where} 剖面最低端 R={lo}（R=0 的坡脚带画出来是黑色，已并入"
            f"平地）：按渐变到黑处理，坡脚取暗端边缘。")
    # 按轴正向切段：hi 连续段 = 台面，其余 = 爬升带
    n = len(vals)
    runs = []  # (kind, start, length)
    i = 0
    while i < n:
        if vals[i] == hi:
            j = i
            while j < n and vals[j] == hi:
                j += 1
            runs.append(("const", i, j - i))
            i = j
        else:
            j = i
            while j < n and vals[j] != hi:
                j += 1
            runs.append(("ramp", i, j - i))
            i = j
    ramps = [r for r in runs if r[0] == "ramp"]
    if len(ramps) > 2:
        raise ConvertError(
            f"{where} 剖面出现 {len(ramps)} 段爬升带——最多支持两段斜坡"
            f"（山崖两端各一）。")
    for (_, start, ln) in ramps:
        if start != 0 and start + ln != n:
            raise ConvertError(
                f"{where} 剖面中部出现爬升带（坡-坡-台-坡之类），画法异常——"
                f"斜坡只能接在常数段两端。")
    # 每段爬升带线性校验（像素是连续斜坡的量化采样，容差随带数放大）
    out = []
    for (kind, start, ln) in runs:
        seg = vals[start:start + ln]
        if kind == "ramp":
            asc = seg[0] < seg[-1]
            m = ln
            s_lo, s_hi = min(seg), max(seg)
            tol = max(1.5, 0.9 * (s_hi - s_lo) / max(m - 1, 1))
            seq = seg if asc else seg[::-1]  # 归一成沿爬升方向的递增序列再校验
            for k in range(1, m):
                expect = s_lo + (s_hi - s_lo) * k / (m - 1)
                if abs(seq[k] - expect) > tol:
                    raise ConvertError(
                        f"{where} 渐变剖面第 {start + k} 采样 R={seg[k]} "
                        f"偏离线性值 {expect:.1f}，斜坡必须线性渐变。")
            out.append(("ramp", asc, ln))
        else:
            out.append(("const", True, ln))
    return out


def convert_image(path, args):
    img = Image.open(path).convert("RGB")
    w, h = img.size
    px = img.load()
    warns = []

    # --- 逐像素分类 ---
    spawn_px, outline_px = set(), set()
    terr_px = {}  # (x,y) -> (R,G)
    for y in range(h):
        for x in range(w):
            r, g, b = px[x, y]
            if (r, g, b) == WHITE:
                spawn_px.add((x, y))
            elif (r, g, b) == BLUE:
                outline_px.add((x, y))
            elif b != 0:
                raise ConvertError(
                    f"({x},{y}) 颜色 RGB({r},{g},{b}) 带蓝色但既不是纯蓝描边"
                    f"(0,0,255) 也不是纯白出生点。B 通道已被描边占用，地形色"
                    f"必须 B=0。")
            elif (r, g, b) != BLACK:
                terr_px[(x, y)] = (r, g)

    # --- 描边吸收（迭代：拐角描边可能第一轮贴不到地形）---
    absorbed = set()
    for _ in range(max(w, h)):
        progress = False
        for (x, y) in outline_px - absorbed:
            ns = [(x + dx, y + dy) for dx, dy in
                  ((1, 0), (-1, 0), (0, 1), (0, -1),
                   (1, 1), (-1, -1), (1, -1), (-1, 1))]
            terr = [p for p in ns if p in terr_px]
            if terr:
                colors = {terr_px[p] for p in terr}
                if len(colors) > 1:
                    warns.append(f"描边像素 ({x},{y}) 贴着多种地形色 "
                                 f"{sorted(colors)}，取第一个。")
                terr_px[(x, y)] = sorted(colors)[0]
                absorbed.add((x, y))
                progress = True
        if not progress:
            break
    for (x, y) in outline_px - absorbed:
        warns.append(f"描边像素 ({x},{y}) 周围没有地形，已忽略。")

    # --- 出生点继承地形高度 ---
    # 纯白像素默认归出生点、不参与地形；若出生点画在地形（如高台）上，
    # 会留下一个平地坑。这里让出生点像素按 4-邻居多数票继承地形色，
    # 既保持 player_spawn 输出，又让它并入周围地形。邻居全是黑（平地
    # 出生）时什么都不做——垫底平地本来就是 0 高，行为与旧版一致。
    for (x, y) in sorted(spawn_px):
        ns = [(x + dx, y + dy) for dx, dy in
              ((1, 0), (-1, 0), (0, 1), (0, -1))]
        terr = [terr_px[p] for p in ns if p in terr_px]
        if terr:
            counts = {}
            for c in terr:
                counts[c] = counts.get(c, 0) + 1
            best = max(counts, key=counts.get)
            terr_px[(x, y)] = best
            if len(counts) > 1:
                warns.append(f"出生点像素 ({x},{y}) 贴着多种地形色 "
                             f"{sorted(counts)}，取多数 {best}。")

    s = args.scale
    off_x, off_y = args.offset

    def world_rect(rx0, ry0, rx1, ry1):
        """像素闭区间 bbox → 世界 rect [x, y, w, h]"""
        return [rx0 * s + off_x, ry0 * s + off_y,
                (rx1 - rx0 + 1) * s, (ry1 - ry0 + 1) * s]

    # --- 地形连通块：按 G（血量）4-连通 ---
    seen = set()
    regions = []
    for start in sorted(terr_px):
        if start in seen:
            continue
        hp_g = terr_px[start][1]
        comp = []
        q = deque([start])
        seen.add(start)
        while q:
            cx, cy = q.popleft()
            comp.append((cx, cy))
            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                nx, ny = cx + dx, cy + dy
                if ((nx, ny) in terr_px and (nx, ny) not in seen
                        and terr_px[(nx, ny)][1] == hp_g):
                    seen.add((nx, ny))
                    q.append((nx, ny))

        rs = {terr_px[p][0] for p in comp}
        if len(rs) == 1:
            # 常数高度：矩形/横条分解
            for (rx0, ry0, rx1, ry1) in decompose_rects(comp, warns):
                rect = world_rect(rx0, ry0, rx1, ry1)
                if hp_g > 0:
                    regions.append({"material": "wall", "rect": rect,
                                    "height": next(iter(rs)),
                                    "brick": float(args.brick), "hp": hp_g})
                else:
                    regions.append({"material": "ground", "rect": rect,
                                    "height": next(iter(rs))})
            continue

        # R 变化 → 渐变斜坡（可带同值常数尾）
        x0, y0 = min(p[0] for p in comp), min(p[1] for p in comp)
        x1, y1 = max(p[0] for p in comp), max(p[1] for p in comp)

        def bands(axis):
            d = {}
            for (x, y) in comp:
                d.setdefault(x if axis == "x" else y, set()).add(terr_px[(x, y)][0])
            return d

        bx, by = bands("x"), bands("y")
        if all(len(v) == 1 for v in bx.values()) and len(bx) > 1:
            axis, bmap = "x", bx
        elif all(len(v) == 1 for v in by.values()) and len(by) > 1:
            axis, bmap = "y", by
        else:
            raise ConvertError(
                f"块 ({x0},{y0})-({x1},{y1}) 的 R 不是纯沿单一轴变化"
                f"（存在列内/行内多值），斜坡必须是单向渐变条带。")
        ks = sorted(bmap)
        vals = [next(iter(bmap[k])) for k in ks]
        segs = split_profile(vals, warns,
                             f"块 ({x0},{y0})-({x1},{y1})")
        if segs is None:  # 理论不可达（rs 已判常数），保险
            raise ConvertError("内部错误：渐变块剖面为常数。")
        hi = max(vals)
        kpos = 0
        for (kind, asc, ln) in segs:
            seg_ks = set(ks[kpos:kpos + ln])
            kpos += ln
            cells = {p for p in comp if (p[0] if axis == "x" else p[1]) in seg_ks}
            for (rx0, ry0, rx1, ry1) in decompose_rects(cells, warns):
                rect = world_rect(rx0, ry0, rx1, ry1)
                if kind == "ramp":
                    # 斜坡 region：a 在暗端边缘，dir 指向亮端（爬升方向）
                    if axis == "x":
                        a = ([rx0 * s + off_x, (ry0 + ry1 + 1) * s // 2 + off_y] if asc
                             else [(rx1 + 1) * s + off_x, (ry0 + ry1 + 1) * s // 2 + off_y])
                        d = [1, 0] if asc else [-1, 0]
                        L = float((rx1 - rx0 + 1) * s)
                    else:
                        a = ([(rx0 + rx1 + 1) * s // 2 + off_x, ry0 * s + off_y] if asc
                             else [(rx0 + rx1 + 1) * s // 2 + off_x, (ry1 + 1) * s + off_y])
                        d = [0, 1] if asc else [0, -1]
                        L = float((ry1 - ry0 + 1) * s)
                    if hp_g > 0:
                        warns.append(
                            f"斜坡 ({rx0},{ry0})-({rx1},{ry1}) 带血量 G={hp_g}：斜坡按"
                            f"无敌地形输出（现有 ramp 只挂 ground），G 已忽略。")
                    regions.append({
                        "material": "ground", "rect": rect,
                        "height": {"kind": "ramp", "a": list(a), "dir": d,
                                   "L": L, "H": float(hi)},
                    })
                else:
                    # 台面/墙 region（斜坡两侧接的同高常数段）
                    if hp_g > 0:
                        regions.append({"material": "wall", "rect": rect,
                                        "height": hi, "brick": float(args.brick),
                                        "hp": hp_g})
                    else:
                        regions.append({"material": "ground", "rect": rect,
                                        "height": hi})

    # --- 出生点 ---
    for (rx0, ry0, rx1, ry1) in decompose_rects(spawn_px, warns) if spawn_px else []:
        regions.append({"material": "player_spawn",
                        "rect": world_rect(rx0, ry0, rx1, ry1)})

    # --- 平地垫底 ---
    if not args.no_ground:
        regions.insert(0, {"material": "ground",
                           "rect": [off_x, off_y, w * s, h * s]})

    doc = {
        "comment": (f"由 {os.path.basename(path)} 转换（tools/map_png_to_json.py，"
                    f"{s}px/像素，R=高度，G=砖血量，B=描边已并入区域）。"),
        "id": args.id,
        "mode": args.mode,
        "regions": regions,
        "npcs": [],
        "label": args.label,
    }
    return doc, warns


def main():
    ap = argparse.ArgumentParser(description="PNG 地图 → 关卡 JSON")
    ap.add_argument("input")
    ap.add_argument("-o", "--output", required=True)
    ap.add_argument("--id", default=None, help="关卡 id（默认取文件名）")
    ap.add_argument("--label", default=None, help="关卡显示名")
    ap.add_argument("--mode", default="freeplay")
    ap.add_argument("--scale", type=int, default=20, help="1 像素 = 多少世界 px")
    ap.add_argument("--brick", type=int, default=200, help="可破坏砖边长")
    ap.add_argument("--offset", nargs=2, type=int, default=[0, 0], metavar=("X", "Y"))
    ap.add_argument("--no-ground", action="store_true", help="不输出全图 ground 垫底")
    args = ap.parse_args()
    if args.id is None:
        args.id = os.path.splitext(os.path.basename(args.input))[0]
    if args.label is None:
        args.label = args.id

    try:
        doc, warns = convert_image(args.input, args)
    except ConvertError as e:
        print(f"[转换失败] {e}", file=sys.stderr)
        sys.exit(1)
    for wtext in warns:
        print(f"[警告] {wtext}", file=sys.stderr)

    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False, indent=1)
    n_wall = sum(1 for r in doc["regions"] if r["material"] == "wall")
    n_terr = sum(1 for r in doc["regions"] if r["material"] == "ground" and "height" in r)
    n_spawn = sum(1 for r in doc["regions"] if r["material"] == "player_spawn")
    print(f"[完成] {args.output}：地形 {n_terr} + 墙 {n_wall} + 出生点 {n_spawn}"
          f" + 平地垫底（共 {len(doc['regions'])} 条 region）")
    for r in doc["regions"]:
        print("   ", json.dumps(r, ensure_ascii=False))


if __name__ == "__main__":
    main()
