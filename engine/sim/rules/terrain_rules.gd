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
##   * cell<=0 → 整墙一块（向后兼容：不写 brick 字段的墙按 0 处理时的退化路径）；
##   * overlap：每块砖四边外扩的像素数（默认 0 = 贴边）。
##     贴边砖在相邻砖之间留下零宽缝，视线解析求交（Perception）里
##     擦着缝角投出的端点射线会因浮点同时擦过两块砖的边界而漏光——
##     少量重叠让相邻砖互相压住，缝在碰撞/视线/黑幕三个消费端一起闭合。
##     外扩量只需盖住端点射线的横向偏移（ε=0.0006 rad × 1500 射程 ≈ 0.9px），
##     2px 足够，且被墙体 3px 黑描边完全吞掉，肉眼无感。
static func wall_bricks(rect: Rect2, cell: float, overlap := 0.0) -> Array:
	var c := maxf(cell, 0.0)
	if c <= 0.0:
		return [rect]
	var cols := int(ceilf(rect.size.x / c))
	var rows := int(ceilf(rect.size.y / c))
	var out: Array = []
	for row in rows:
		for col in cols:
			out.append(Rect2(rect.position + Vector2(float(col) * c, float(row) * c),
				Vector2(c, c)).grow(maxf(overlap, 0.0)))
	return out


## 矩形集合 → 连通分量 → 每分量一个包络轮廓（线段表），视线遮挡专用。
##
## 为什么视线不能逐矩形灌边（用户 2026-12-20 定）：砖块化墙体每砖 4 条边，
## 分量内部全是缝角，擦缝射线有漏光机会；同一连通分量的砖归并成一个
## **并集多边形**，视线只看包络——分量内部砖缝根本不进遮挡表，
## 缝角从几何上消灭，重叠/贴边与否都不再影响视线。
## 连通判定：矩形相交或贴边（容差 1px，grows 后 intersects 对贴边返回 true）。
## 塌砖后剩余砖按同一规则重算：墙被打断成两截 = 两个分量各自包络；
## 打出一个洞 = 凹包络，洞缘自然成为新的遮挡边界。
## 不可破坏整墙（单矩形）天然是自己的包络；纯函数、无状态。
static func rect_envelopes(rects: Array) -> Array:
	var remaining: Array = rects.duplicate()
	var out: Array = []
	while remaining.size() > 0:
		var comp: Array = [remaining.pop_front()]
		# 吸收所有与分量相交/贴边的矩形，直到不再增长
		var changed := true
		while changed:
			changed = false
			var i := 0
			while i < remaining.size():
				var r: Rect2 = remaining[i]
				var touching := false
				for cr in comp:
					if r.grow(1.0).intersects(cr):
						touching = true
						break
				if touching:
					comp.append(remaining.pop_at(i))
					changed = true
				else:
					i += 1
		out.append_array(_outline_segments(comp))
	return out


## 分量内矩形的并集多边形 → 轮廓线段 [[a, b], ...]。
## 逐矩形 merge_polygons：有面积交则归并进当前包络（凹形自动正确），
## 无面积交（贴边/分离）保持各自。轮廓 = 多边形相邻顶点连线，
## Perception 的线段求交不挑方向与分组。
static func _outline_segments(comp: Array) -> Array:
	var polys: Array = []
	for r in comp:
		var rp: PackedVector2Array = _rect_poly(r)
		var kept: Array = []
		for pg in polys:
			var m := Geometry2D.merge_polygons(pg, rp)
			if m.size() == 1:
				rp = m[0]  # 并入当前包络，继续吸收后续矩形
			else:
				kept.append(pg)
		kept.append(rp)
		polys = kept
	var out: Array = []
	for pg in polys:
		var poly: PackedVector2Array = pg
		var n := poly.size()
		for i in n:
			out.append([poly[i], poly[(i + 1) % n]])
	return out


static func _rect_poly(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([
		r.position,
		Vector2(r.end.x, r.position.y),
		r.end,
		Vector2(r.position.x, r.end.y),
	])
