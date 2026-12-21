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


## 首触 Δ 量化为档位（DESIGN §766：Δ = nature 高度(接触点) − terrain_height_at(车心)）。
## 每档高度 tier_height 是待拍数值（DESIGN §810），由调用方/关卡配置；
## 负高差（下坡接触）恒档 0——下坡永不阻挡（B4 的阻力档在消费端另算）。
## tier_height<=0 是保守兜底：任何正高差都视为不可爬。
static func slope_tier(delta_h: float, tier_height: float) -> int:
	if tier_height <= 0.0:
		return 0 if delta_h <= 0.0 else 3
	return int(floorf(maxf(delta_h, 0.0) / tier_height))


## 首触多接触点判决（DESIGN §766-771：取最小 Δ）。
## 整车首触时多个接触点各有 Δ，取对通过最有利的接触点（最小 Δ）代表整车判决——
## 左轮撞 3 档台阶、右轮贴 1 档矮台时，整车按 1 档过。归约在前：min(deltas) → slope_tier。
## 空表兜底档 0：没有接触点就没有阻挡；负高差参与取最小（下坡永不阻挡）。
static func slope_tier_min(deltas: Array, tier_height: float) -> int:
	if deltas.is_empty():
		return 0
	var best := float(deltas[0])
	for d in deltas:
		var v := float(d)
		if v < best:
			best = v
	return slope_tier(best, tier_height)


## 下坡阻力档（DESIGN §766-771 表外语义：下坡永不阻挡；阻力只影响手感）。
## Δ<0 是下坡：按 |Δ| 用同一 tier_height 量化档位，档位只削库仑摩擦/阻力、
## 不碰推力——下坡的车永远能下去，高差越大阻力越小（顺坡越"滑"）。
## Δ>=0（平地/上坡）恒 1.0：上坡减速归通过系数 slope_pass_factor，不在这里重复。
static func slope_downhill_drag(delta_h: float, tier_height: float) -> float:
	if delta_h >= 0.0:
		return 1.0
	var tier := int(floorf(-delta_h / maxf(tier_height, 0.001)))
	match clampi(tier, 0, 3):
		1: return 0.75
		2: return 0.5
		3: return 0.25
		_: return 1.0


## ---- 首触状态机（B6，DESIGN §764-778；2026-12-21 用户设计修正）----
## 每车 × 每个 nature 一份登记。**判决实时跟随几何**，不再冻结首触判——
## 旧语义"登记存活期不改判"（§774）反直觉：车贴崖边横移到缓坡最低处，
## 几何早已可通行，判决还冻结在首触的"不能通行"，车明明能上却上不去。
## 防嵌墙改由不变式承担：翻"挡"（移除例外）只发生在车在层外接近时
## （贴面不重叠，引擎正常挡）；车进层后走"车心在层内强制放行"，不经过判决。
## 防抖用滞回灰带：tier==2（Δ∈[2·tier_height, 3·tier_height)）保持原判——
## 环点擦过崖角/坡缘时 Δ 在灰带内闪烁，判决不跟着闪。
##   ≥3 拉向挡：翻挡永远安全（挡不会嵌墙，挡住的是层外的车）；
##   ≤1 拉向放：解除阻挡（用户场景：高入挡后滑到低端必须放行）。
## 连续无接触 ≥ grace 撤销登记（§775），之后再接触按新接触点重判。
## 通过（判决 0-2）= 该 nature 对本车不碰撞；失败（≥3）= 碰撞照常生效。
const TOUCH_DISENGAGE_GRACE := 0.1
const TOUCH_RELEASE_TIER := 1  # 挡的解除线：接触档 ≤ 此档才解除（灰带 = RELEASE+1）

## 单步推进。prev_verdict: 既有判决（-1=无登记）；prev_touch_t: 上次接触时刻；
## contact_tier: 本帧接触档位（多点已取最小；-1=本帧无接触）；now: 当前时刻（秒）。
## 返回 [判决, 接触时刻]。纯函数：调用方持有状态，喂接触序列即可测。
static func first_touch_step(prev_verdict: int, prev_touch_t: float,
		contact_tier: int, now: float, grace := TOUCH_DISENGAGE_GRACE) -> Array:
	if contact_tier < 0:
		# 无接触：登记存活期保持判决；超过 grace 撤销
		if prev_verdict >= 0 and now - prev_touch_t >= grace:
			return [-1, prev_touch_t]
		return [prev_verdict, prev_touch_t]
	# 有接触：实时跟随几何 + 滞回。
	if prev_verdict == 3:
		# 挡着：只有接触档降到解除线以下（Δ<2·tier_height）才放行
		if contact_tier <= TOUCH_RELEASE_TIER:
			return [contact_tier, now]
		return [3, now]  # 灰带（2）或仍高档：保持挡
	if prev_verdict >= 0 and contact_tier == 2:
		return [prev_verdict, now]  # 灰带：保持原判（防环点擦缘抖动）
	return [contact_tier, now]


## 跌落伤害派生（DESIGN §786-788）：跌落伤害是上坡通过表的镜像——
## 能上去的坡（档 0-2）下来不扣血；上不去的坡（档 ≥3）硬下来才受伤。
## 每块模块受同样伤害（总伤害随模块数自然增长，等价于随质量增长）；
## 底盘减免由 ModuleDef.chassis_fall_factor 给出，本函数不认识底盘类型。
## base 是待拍数值（§810 建议每模块 20 HP），由调用方传入；超高档位不涨伤（钳底）。
static func fall_damage_per_module(tier: int, chassis_factor: float, base: float) -> float:
	if clampi(tier, 0, 3) < 3:
		return 0.0
	return maxf(base, 0.0) * clampf(chassis_factor, 0.0, 1.0)


## 首触 Δ 档位表（DESIGN §766-771）：0/1/2 档通过，速度系数 ×1.0/×0.75/×0.5。
## ≥3 档的"挡"由 B6 碰撞例外机制负责（引擎挡住，切向速度保留，转向/后退自然）——
## 系数不再归零推力（2026-12-21 用户反馈：贴崖时全向归零连倒车都没力，车僵死在崖前）。
## 系数只管 0-2 档的通过手感；本函数对 ≥3 档返回 1.0 = 不额外减速。
## 底盘维度（DESIGN §806"Δ 表 4 行 × 悬浮/非悬浮"）：悬浮 0-2 档恒 ×1.0（不减速）。
## 调用方传底盘是否悬浮，规则层不认识底盘类型（§687 告诫）。
static func slope_pass_factor(tier: int, hover := false) -> float:
	if hover:
		return 1.0
	match clampi(tier, 0, 3):
		0: return 1.0
		1: return 0.75
		2: return 0.5
		_: return 1.0


## 通过性显式判据：通过 = 本回合该 nature 对本车不碰撞（DESIGN §776）；
## 失败 = 碰撞照常生效，卡在接触点。
static func slope_passable(tier: int) -> bool:
	return tier <= 2
