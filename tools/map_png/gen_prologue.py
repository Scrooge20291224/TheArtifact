# 序章地图生成：高台横向填满地图最左/最右两侧，中路纵贯南北，
# 两侧崖南北端各有斜坡，玩家直接出生在左侧高台台面上。
# v2 布局（2026-12-30 用户手改定稿）：左台 px 0..38、右台 px 117..149、
# 台面 y 29..120、北坡 y 20..28（R 10..90）、南坡 y 121..129（R 90..10）、
# 出生点 px 7..9 / 74..76（左台台面上）。中路加宽到 78px（1560 世界 px），
# 用户意图：路宽则敌人不易卡进视野盲区。转换器把 R10..90 台阶归一成 0→100 连续 ramp。
# 规则：黑=平地；R=高度；G=血量(0=无敌)；B=0；纯白=出生点；比例 1px=20 世界 px。
from PIL import Image

W = H = 150
img = Image.new("RGB", (W, H), (0, 0, 0))
px = img.load()

PLATFORM_H = 100   # 台面高度 R=100

def fill(x0, y0, x1, y1, r, g=0):
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            px[x, y] = (r, g, 0)

# 左右高台主体：填满地图最左/最右两侧——左台 x 0..38、右台 x 117..149，y 29..120
for x0, x1 in ((0, 38), (117, 149)):
    fill(x0, 29, x1, 120, PLATFORM_H)
    for y in range(20, 29):          # 北坡：R 10..90 递增
        fill(x0, y, x1, y, 10 * (y - 19))
    for y in range(121, 130):        # 南坡：R 90..10 递减
        fill(x0, y, x1, y, 100 - (y - 120) * 10)

# 玩家出生点：左侧高台台面上（用户手改位置），3×3 纯白
# （px 7..9, y 74..76 → 世界中心约 (-1330,10)）
for y in range(74, 77):
    for x in range(7, 10):
        px[x, y] = (255, 255, 255)

img.save(r"C:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\map_png\prologue.png")
print("saved 150x150 -> tools/map_png/prologue.png")
