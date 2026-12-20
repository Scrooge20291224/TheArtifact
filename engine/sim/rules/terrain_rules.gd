class_name TerrainRules
extends RefCounted

## 地形高度规则（纯函数，无状态，无副作用）。
## 地形三块的唯一原语都从这里出：height_at / los_ok / Δ 档位表。
## 内容层与测试都只调这些静态函数，不碰引擎内部状态。
##
## A1（本文件第一版）：height_at —— 平地恒 0，常数高度由 NatureStack 层提供。


## 地形高度查询：该点地面高度。
## 平地为 0.0；常数高度层返回该层高度。所有玩法统一读这一个入口。
static func height_at(nature, p: Vector2) -> float:
	if nature == null:
		return 0.0
	return nature.height_at(p)


## 墙高按血量（DESIGN §760）：可损墙 = max_height × hp/max_hp；
## 不可破坏墙（max_hp<=0）恒为满高；彻底摧毁（hp<=0）消失 → 地块变平 0。
## 纯函数、无状态——墙的 height layer 与视线/子弹都从这里取同一个高度，
## 保证"墙高"和"地形高度"用同一套顶面比较。
static func wall_height_at(max_height: float, hp: float, max_hp: float) -> float:
	if max_hp <= 0.0:
		return maxf(max_height, 0.0)  # 不可破坏墙：恒满高
	if hp <= 0.0:
		return 0.0  # 摧毁：地块变平
	return maxf(max_height, 0.0) * clampf(hp / max_hp, 0.0, 1.0)


## 墙砖网格化（用户 2026-12-20 定）：把一面墙区域切成等大的砖块，
## 打中一块只扣那块砖的血，塌一块留一个洞，整墙不消失。
## 规则：
##   * 向上取整：cols = ceil(宽/cell)，rows = ceil(高/cell)；
##   * 锚定 rect 左上角、每块整 cell 大小——footprint 允许略大于原区域
##     （用户原例：厚3长6、格5 → 两块5×5，footprint 5×10）；
##   * 行优先（外层 y 行、内层 x 列）：砖序号确定，持久化按序号对位恢复；
##   * cell<=0 → 整墙一块（向后兼容：不写 brick 字段的墙按 0 处理时的退化路径）。
## 纯函数、无状态：加载器消费它把 region 变成 N 个 NatureBlocker，
## 血量/装甲/高度/摧毁信号全部复用墙体既有能力，无新规则。
static func wall_bricks(rect: Rect2, cell: float) -> Array:
	var c := maxf(cell, 0.0)
	if c <= 0.0:
		return [rect]
	var cols := int(ceilf(rect.size.x / c))
	var rows := int(ceilf(rect.size.y / c))
	var out: Array = []
	for row in rows:
		for col in cols:
			out.append(Rect2(rect.position + Vector2(float(col) * c, float(row) * c),
				Vector2(c, c)))
	return out
