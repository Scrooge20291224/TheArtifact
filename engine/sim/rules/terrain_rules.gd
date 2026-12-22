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
		var rp: PackedVector2Array = rect_poly(r)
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


## 矩形 → 四角多边形（世界系）。公开工具：墙区域层、砖块通行区域、
## 高度区域层都在用（2026-12-22 重复逻辑审计：原来三处各写一遍）。
static func rect_poly(r: Rect2) -> PackedVector2Array:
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


## ---- 观察（批 C，DESIGN §813-851：视线 vs 分段剖面，兵棋 LOS 规则）----
## 眼高与近距豁免（待拍数值 §851：EYE_H 建议 20 / NEAR_SIGHT 建议 120）。
const EYE_H := 20.0
const NEAR_SIGHT := 120.0

## 载具 z 轴身高（2026-12-21，用户定义）：视线起点 = 车心地面高 + 身高——
## **视线不从地面出发**，从"驾驶舱"出发。悬浮最高 / 机甲次之 / 履带与轮式
## 一致最矮（= EYE_H）。这张表同时决定两件事：
## ① 谁看得更远（站得高越过墙顶）；② 谁更容易暴露（车顶高出遮挡面的部分
## 会被看见，见 assembly 暴露挖洞 / Radar 索敌 eye_b 语义）。
## 未知/无底盘保守取 EYE_H（与旧判据无缝衔接）。
const EYE_HOVER := 34.0
const EYE_WALKER := 26.0


## 按底盘类型取载具身高。terrain_rules 不依赖 ModuleDef（规则层零交叉引用），
## 字面量与 ModuleDef.CHASSIS_* 的字符串值一一对应。
static func chassis_eye(c: StringName) -> float:
	match c:
		&"hover":
			return EYE_HOVER
		&"walker":
			return EYE_WALKER
		_:
			return EYE_H


## 可见性判据（DESIGN §815-832，兵棋 LOS）：可见(a,b) ⟺ 全程没有钻入遮挡面之下。
## 委托 los_block_t——"挡没挡"与"挡在哪"是同一套分段端点比较的两个出口，
## AI 索敌（los_ok）与玩家黑幕（los_block_t 截断射线）永远同源。
## eye_a / eye_b：两端载具身高（z 轴，2026-12-21）——视线从车心地面高 + 身高
## 出发到对方车心地面高 + 身高；默认 EYE_H 即"站在地上的单位眼"，旧调用零变化。
static func los_ok(nature, a: Vector2, b: Vector2,
		eye_a := EYE_H, eye_b := EYE_H) -> bool:
	return los_block_t(nature, a, b, eye_a, eye_b) < 0.0


## 宽相位（broad-phase）层筛选：返回 area 包围盒与线段包围盒相交的
## 高度层。业界视野/光照优化同款第一步——先按包围盒剪掉"几何上根本
## 碰不到"的遮挡物，窄相位（逐边求交 + is_point_in_polygon）只对剩下
## 的层做。保守测试：段盒沾层盒才通过，不漏任何真相交。
## 层的 AABB 由 NatureStack.Layer.aabb() 缓存（area 加载期定型，只读）。
static func _layers_touching(nature, a: Vector2, b: Vector2) -> Array:
	var out: Array = []
	var lo := a.min(b)
	var hi := a.max(b)
	for layer in nature.height_layers():
		var ab: Rect2 = layer.aabb()
		if ab.position.x > hi.x or ab.end.x < lo.x \
				or ab.position.y > hi.y or ab.end.y < lo.y:
			continue
		out.append(layer)
	return out


## 玩家黑幕的地表可见距离（2026-12-21 二修，用户"台上台下视野差距很大"）：
## 沿 dir 前进，返回地表可见的最远距离——第一个"看不到该处地面"的位置，
## 没有失效点则返回 reach。与 los_ok（单位眼高判据）的分工：黑幕问的是
## "这块地面亮不亮"，视线终点落在地表本身（不带 EYE_H 的目标眼高）。
## 旧黑幕直接复用 los_block_t（终点 = 虚拟单位眼）在台上系统性缩圈：
## 从台中央向外投，终点落在台下平地 → 目标眼 20 → 视线在台面上钻到
## 台面之下 → 每条射线被自己的台面截到 ~150px，台上台下视野差距巨大。
## 地表判据下台面恒可见（平弦恒在地表之上），阴影只在崖/坑沿之外，
## 贴到崖沿时崖下平地亮起（探头看到崖下）。
##
## 剖面扫线（精确解）：剖面 = 全层边界并集分段（同 los_block_t），段内
## 线性。地表点 s 可见 ⟺ 从眼到 (s, h(s)) 的弦全程在剖面之上；同源点弦
## 的清障条件等价于"弦斜率 ≥ 之前所有地形顶点的弦斜率"（线性差值的极值
## 只在端点）。段起点顶点加入约束集后，段内弦斜率 S(u)=k+C/u 相对它单调：
## C>0（S 递减）⟹ 整段被起点顶点压住，失效就在段起点；C≤0 ⟹ 全段可见。
##
## 近距豁免（§831 黑幕版）双条件：失效点距眼 < NEAR_SIGHT **且**眼下的
## 地形高于失效边界另一侧（站在崖/坑沿探头——向下的落差不遮自己的脚边）。
## 任一条不满足就保留阴影：缺前者，站坑沿/崖沿脚下永远一圈黑；
## 缺后者，坑底往外看会连台面一起被点亮（失效点 100px<120 但那是大片
## 抬升遮挡的起点，不是脚边的落差）。
## 豁免的作用域（2026-12-21 二修，用户"眼高 88 为何看得见 180 区域"实锤）：
## 只豁免**这一个**失效点，扫线继续、约束集保留——豁免曾直接 return reach，
## 把失效点之后整片更高的地形一并点亮（楔面近距下落台阶触发豁免，
## 身后 180 高台跟着全亮，而单位眼判据正确判不可见——两读数打架实锤）。
static func los_ground_reach(nature, a: Vector2, dir: Vector2, reach: float,
		eye_a := EYE_H) -> float:
	if reach < NEAR_SIGHT:
		return reach
	var b := a + dir * reach
	# 宽相位剔除（2026-12-21 性能批，业界 broad-phase 同款）：
	# 每条射线先拿"段包围盒 × 层 AABB"筛一遍，不沾边的层连分段求交都
	# 不进——平地射线（占多数）整条没有分段点，走快路径直接返回 reach。
	# AABB 相交是保守测试：段包围盒沾层盒才做窄相位，不会漏。
	var layers := _layers_touching(nature, a, b)
	if layers.is_empty():
		return reach
	var eye_a_h := height_at(nature, a) + eye_a
	var ts := PackedFloat32Array()
	ts.append(0.0)
	ts.append(1.0)
	for layer in layers:
		_segment_poly_ts(ts, a, b, layer.area)
		_ramp_internal_ts(ts, layer, a, b)
	ts.sort()
	var m := 0.0
	var has_m := false
	var fail_t := -1.0
	var fail_h0 := 0.0
	# 有序数组上原地去重（前移写回），不再为去重建第二个数组。
	var uniq := ts
	var w := 0
	for i in uniq.size():
		var tv := uniq[i]
		if w == 0 or absf(tv - uniq[w - 1]) > 1e-6:
			uniq[w] = tv
			w += 1
	uniq.resize(w)
	for i in w - 1:
		var t0: float = uniq[i]
		var t1: float = uniq[i + 1]
		if t1 - t0 < 1e-6:
			continue
		# 段归属由段中点决定（段内无边界穿过 → 顶层不变），端点高度向
		# 所属层取闭式解——端点跨在边界上时不被邻层边界带劫持。
		# 空隙段（所有层外）h=0，**不能跳过**：扫线的段起点 s0 失效检查
		# 正是"台上望向崖下平地"在崖沿截断的机制（2026-12-21 回归实证）。
		var seg_layer = nature.height_layer_at(a.lerp(b, (t0 + t1) * 0.5))
		var p0 := a.lerp(b, minf(t0 + 1e-4, t1))
		var p1 := a.lerp(b, maxf(t1 - 1e-4, t0))
		var h0: float = 0.0
		var h1: float = 0.0
		if seg_layer != null:
			h0 = nature.height_in_layer(seg_layer, p0)
			h1 = nature.height_in_layer(seg_layer, p1)
		if t0 > 1e-6:
			# 段起点右顶点（跨边界后的地面点）：用既有约束集判可见
			var s0 := (h0 - eye_a_h) / t0
			var fail := has_m and s0 < m
			if not fail:
				m = s0
				has_m = true
				# 段内弦斜率 S(u)=k+C/u 单调；起点顶点已占住 m：
				# C>0（S 递减）⟹ 整段被起点顶点压住，失效就在段起点
				var k := (h1 - h0) / (t1 - t0)
				var c := h0 - eye_a_h - k * t0
				fail = c > 0.0
			if fail:
				# 探头豁免：脚边（< NEAR_SIGHT）的向下落差只豁免**这一个**
				# 失效点，扫线与约束集原样继续——后面的地形照常参与判决。
				# （2026-12-21 二修：豁免曾直接 return reach，楔面近距下落
				# 台阶触发豁免后，身后 180 高台整片跟着全亮。）
				if t0 * reach >= NEAR_SIGHT or height_at(nature, a) <= h0:
					fail_t = t0
					fail_h0 = h0
					break
		# 段终点左顶点进入约束集（下一段的弦必须掠过它）
		var s1 := (h1 - eye_a_h) / t1
		if not has_m or s1 > m:
			m = s1
			has_m = true
	if fail_t < 0.0:
		return reach
	return fail_t * reach


## 直射可达距离（平飞判据，2026-12-21 用户定）：直射武器（激光/直射实弹）
## 以**恒定高度** z = height_at(from) + eye 平飞——不沿掠弦下潜、不抬头。
##   * 地形**高于** z 的第一点 = 撞上面（截断/引爆）；
##   * 地形**低于** z 的一段 = 取消碰撞（从头顶飞过）——黑幕阴影不截断
##     直射，阴影后的目标照常被命中；
##   * 齐眼（h == z）：顶面≤视线判据（C 批）→ 越过。
## 与 los_ground_reach（黑幕掠弦判据）的分野：黑幕问"地面亮不亮"（弦贴
## 地表扫线，下潜即阴影），直射问"弹道撞不撞"（平飞高度线 vs 地形顶面，
## 只看谁高）。激光与直射实弹共用本判据（实弹接线在弹体侧，D2）。
static func direct_fire_reach(nature, from: Vector2, dir: Vector2, length: float,
		eye_a := EYE_H) -> float:
	if nature == null:
		return length
	var z := height_at(nature, from) + eye_a
	var b := from + dir * length
	var layers := _layers_touching(nature, from, b)
	if layers.is_empty():
		return length
	# 全层边界并集分段（同 los_block_t），段内高度线性。
	var ts := PackedFloat32Array()
	ts.append(0.0)
	ts.append(1.0)
	for layer in layers:
		_segment_poly_ts(ts, from, b, layer.area)
		_ramp_internal_ts(ts, layer, from, b)
	ts.sort()
	# 有序数组原地去重（前移写回）。
	var w := 0
	for i in ts.size():
		var tv := ts[i]
		if w == 0 or absf(tv - ts[w - 1]) > 1e-6:
			ts[w] = tv
			w += 1
	ts.resize(w)
	for i in w - 1:
		var t0: float = ts[i]
		var t1: float = ts[i + 1]
		if t1 - t0 < 1e-6:
			continue
		var seg_layer = nature.height_layer_at(from.lerp(b, (t0 + t1) * 0.5))
		if seg_layer == null:
			continue  # 空隙段（所有层外）h=0：低于平飞高度 → 飞过
		var h0: float = nature.height_in_layer(seg_layer, from.lerp(b, t0))
		if h0 > z and t0 > 1e-6:
			return t0 * length  # 入段即撞面（崖面/坡面/墙面）
		var h1: float = nature.height_in_layer(seg_layer, from.lerp(b, t1))
		if h1 > z:
			# 段内线性爬升越过 z：解析零点（不采样）
			var tc: float = t0 + (t1 - t0) * (z - h0) / (h1 - h0)
			return clampf(tc, 0.0, 1.0) * length
	return length


## 视线第一遮挡点（单位眼语义，los_ok 的引擎）：沿 ab 的参数 t ∈ [0,1]，
## 视线在该处钻入遮挡面之下；-1.0 = 全程可见。分段点 = 全层多边形边界的
## 并集——凹坑嵌在高台层内部，单层分段拿不到层内嵌套边界，坑壁不进比较
## （2026-12-21 用户坑形高台场景）。近距豁免、边界微收与 los_ok 一致。
## 注意：玩家黑幕不消费本函数（单位眼语义在台上会系统性缩圈），用
## los_ground_reach（地表判据）——两个出口共用同一套分段原语。
## eye_a / eye_b：两端载具身高（z 轴，2026-12-21），默认 EYE_H = 旧单位眼。
static func los_block_t(nature, a: Vector2, b: Vector2,
		eye_a := EYE_H, eye_b := EYE_H) -> float:
	if a.distance_to(b) < NEAR_SIGHT:
		return -1.0
	# 宽相位剔除（与 los_ground_reach 同款，见彼处注释）。
	var layers := _layers_touching(nature, a, b)
	if layers.is_empty():
		return -1.0
	var eye_a_h := height_at(nature, a) + eye_a
	var eye_b_h := height_at(nature, b) + eye_b
	var ts := PackedFloat32Array()
	ts.append(0.0)
	ts.append(1.0)
	for layer in layers:
		_segment_poly_ts(ts, a, b, layer.area)
		_ramp_internal_ts(ts, layer, a, b)
	ts.sort()
	# 有序数组原地去重（前移写回），不建第二个数组。
	var w := 0
	for i in ts.size():
		var tv := ts[i]
		if w == 0 or absf(tv - ts[w - 1]) > 1e-6:
			ts[w] = tv
			w += 1
	ts.resize(w)
	var best := -1.0
	for i in w - 1:
		var t0: float = ts[i]
		var t1: float = ts[i + 1]
		if t1 - t0 < 1e-6:
			continue
		# 段归属由段中点决定，端点高度向所属层取闭式解（不被邻层
		# 边界带劫持）；空隙段（所有层外）地面 0，不可能遮挡 → continue。
		var seg_layer = nature.height_layer_at(a.lerp(b, (t0 + t1) * 0.5))
		if seg_layer == null:
			continue
		# 端点向段内微收：端点恰在边界上时取层内延拓值而非层外
		var p0 := a.lerp(b, minf(t0 + 1e-4, t1))
		var p1 := a.lerp(b, maxf(t1 - 1e-4, t0))
		var d0: float = lerpf(eye_a_h, eye_b_h, t0) - nature.height_in_layer(seg_layer, p0)
		var d1: float = lerpf(eye_a_h, eye_b_h, t1) - nature.height_in_layer(seg_layer, p1)
		if d0 < 0.0:
			# 入段即钻到遮挡面之下：遮挡点就是段起点（竖直壁沿/陡坎）
			if best < 0.0 or t0 < best:
				best = t0
		elif d1 < 0.0:
			# 段内由可见转不可见：差值线性，零点是解析解（不采样）
			var tc := t0 + (t1 - t0) * d0 / (d0 - d1)
			if best < 0.0 or tc < best:
				best = tc
	return best


## 视线线段与层 area 多边形相交的参数集合（升序去重）。
## 端点在多边形内补 t=0/1；逐边求交转 t。相邻边共享顶点的重复交点去重。
## （性能批）改为**追加进调用方的 PackedFloat32Array**：排序与去重统一在
## 调用方做（扫线本来就要一次全排序），每层不再各建一个临时数组。
static func _segment_poly_ts(ts: PackedFloat32Array, a: Vector2, b: Vector2,
		poly: PackedVector2Array) -> void:
	if Geometry2D.is_point_in_polygon(a, poly):
		ts.append(0.0)
	if Geometry2D.is_point_in_polygon(b, poly):
		ts.append(1.0)
	var ab := b - a
	var denom := ab.length_squared()
	if denom > 1e-8:
		var n := poly.size()
		for i in n:
			var hit = Geometry2D.segment_intersects_segment(
				a, b, poly[i], poly[(i + 1) % n])
			if hit != null:
				ts.append(clampf((Vector2(hit) - a).dot(ab) / denom, 0.0, 1.0))


## 斜坡层的内部折线（clamp 激活线）作为附加分段点。横向过渡带的脊线
## （side_falloff 的 f 到 1 处 / 两带交叠的中线）与纵向 t=0/1 线都不是层
## 多边形边界——不加分段的话，一条横穿坡的射线会落在一个两端高度都低、
## 中间却隆起的分段里，端点比较判"全程可见"，坡脊后面的整片被错误点亮
## （2026-12-21 用户"整个斜坡都可见了"实锤）。多加分段只会让端点比较
## 更精确，不会更错：段内剖面更接近线性，高度值永远走 height_at。
## 折线与多边形边重合时产生重复 τ，由调用方的去重吸收。
## （性能批）签名与 _segment_poly_ts 同款：追加进调用方的数组。
static func _ramp_internal_ts(ts: PackedFloat32Array, layer, a: Vector2,
		b: Vector2) -> void:
	var h = layer.height
	if not (h is Dictionary):
		return
	var r: Dictionary = h
	if String(r.get("kind", "")) != "ramp":
		return
	var a_arr: Array = r.get("a", [])
	var d_arr: Array = r.get("dir", [])
	if a_arr.size() < 2 or d_arr.size() < 2:
		return
	var o := Vector2(float(a_arr[0]), float(a_arr[1]))
	var d := Vector2(float(d_arr[0]), float(d_arr[1]))
	var L := float(r.get("L", 0.0))
	var w := float(r.get("side_falloff", 0.0))
	var ab := b - a
	# 纵向 t=0/1 线（多数关卡与多边形边重合，重复 τ 由去重吸收）
	var den_d := ab.dot(d)
	if absf(den_d) > 1e-9:
		var base := (a - o).dot(d)
		for c in [0.0, L]:
			var tau: float = (c - base) / den_d
			if tau > 1e-6 and tau < 1.0 - 1e-6:
				ts.append(tau)
	# 横向过渡带折线：w < 半宽 → 走廊两条 f=1 边缘；w ≥ 半宽 → 两带交叠的中线
	if w > 0.0 and not layer.area.is_empty():
		var n := Vector2(-d.y, d.x)
		var s_min := INF
		var s_max := -INF
		for v in layer.area:
			var sv: float = (Vector2(v) - o).dot(n)
			s_min = minf(s_min, sv)
			s_max = maxf(s_max, sv)
		var den_n := ab.dot(n)
		if absf(den_n) > 1e-9:
			var base_n := (a - o).dot(n)
			var lines: Array = []
			if w < (s_max - s_min) * 0.5:
				lines = [s_min + w, s_max - w]
			else:
				lines = [(s_min + s_max) * 0.5]
			for c in lines:
				var tau2: float = (c - base_n) / den_n
				if tau2 > 1e-6 and tau2 < 1.0 - 1e-6:
					ts.append(tau2)
	return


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
