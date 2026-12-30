# 序章地图生成：双高台夹中路，两侧崖南北端各有斜坡，玩家正西出生。
# 规则：黑=平地；R=高度；G=血量(0=无敌)；B=0；纯白=出生点；比例 1px=20 世界 px。
from PIL import Image

W = H = 150
img = Image.new("RGB", (W, H), (0, 0, 0))
px = img.load()

PLATFORM_H = 100   # 台面高度 R=100（=2000 世界 px 里的 100 高？R 直接当高度）

def fill(x0, y0, x1, y1, r, g=0):
    for y in range(y0, y1 + 1):
        for x in range(x0, x1 + 1):
            px[x, y] = (r, g, 0)

# 左右高台主体：x 12..59 / 90..137，y 30..119，R=100
fill(12, 30, 59, 119, PLATFORM_H)
fill(90, 30, 137, 119, PLATFORM_H)

# 每座高台的南北斜坡：y 20..29（R 10..100 递增）、y 120..129（R 100..10 递减）
# R=100 的行与台面同色，剖面自然并成「坡-台-坡」，坡脚渐到黑并入平地。
for x0, x1 in ((12, 59), (90, 137)):
    for y in range(20, 30):          # 北坡：向南爬升
        fill(x0, y, x1, y, 10 * (y - 19))
    for y in range(120, 130):        # 南坡：向北爬升（R 递减）
        fill(x0, y, x1, y, 100 - (y - 120) * 10)

# 玩家出生点：正西侧地面带中央，3×3 纯白
for y in range(73, 76):
    for x in range(2, 5):
        px[x, y] = (255, 255, 255)

img.save(r"C:\Users\Scrooge\Documents\GitHub\TheArtifact\tools\map_png\prologue.png")
print("saved 150x150 -> tools/map_png/prologue.png")
