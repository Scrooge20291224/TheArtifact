class_name Perception
extends RefCounted

const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

## 视野感知（DESIGN §19）。**玩家黑幕与 AI 感知读同一份结果**：
## 一帧算一次"可见区间表"，玩家看到的黑幕边界 = AI 判断能不能看见的边界。
## 这是"AI 不偷看墙后"的结构保证：没有第二套判定可以作弊。
##
## 本类只做两件事：**距离/方向衰减**（视野半径与正面朝向）和**转发**。
## "看得见吗"的唯一答案在 `Visibility`（视线全程不低于地形顶面），
## 这里不解释地形、不认识墙，也不做任何豁免。
##
## 2026-12-23 重写：删掉第二套可见性模型（射线 × 墙段阴影投射 + 物理射线
## 回退 + 星形可见多边形）。星形多边形每个角度只存一个距离，**从结构上**
## 表达不了"近处被崖沿挡住、远处又亮起"；遮挡也不再由 2D 线段表达——
## 墙和台地都是高度场的一部分，不存在 2D / 高度两套墙规则。

## 地形高度场（NatureStack）。null = 平地（h 恒 0，只剩判据本身）。
var nature = null

## 粗扇面射线条数：只决定**没有地形顶点**的方向上的角分辨率。
## 7.5°/条 = 1500 半径上弦高约 3px，肉眼无感。地形顶点另有补射线，
## 阴影边界不靠把扇面加密来逼近。
var rays := 48
## 顶点射线偏移（弧度）：墙角/崖沿两侧各补一条，阴影边界精确切在角上。
const VERTEX_EPS := 0.0006


## 视野环：以 `from` 为眼，逐条射线给出**地表可见区间**（黑幕直接消费）。
## `reach` 是方向衰减后的射程（正面最远、侧面中等、背面最短）：
##   ratio(θ) = back + (1 − back) × ((1 + cosθ) / 2)^curve
## `facing = Vector2.ZERO` 退化成全向圆（炮塔传感器、调试用）。
## 返回 {"dirs": PackedVector2Array, "reach": PackedFloat32Array,
##       "spans": Array[PackedFloat32Array]}，三条并行。
func rings(from: Vector2, radius: float, facing := Vector2.ZERO,
		back_ratio := 0.2, curve := 1.5,
		eye_h := TerrainRulesScript.EYE_H) -> Dictionary:
	var dirs := PackedVector2Array()
	var reachs := PackedFloat32Array()
	var spans: Array = []
	var directional := facing.length_squared() > 0.000001
	var face_ang := facing.angle() if directional else 0.0
	var angles := PackedFloat32Array()
	var step := TAU / float(maxi(rays, 1))
	for i in rays:
		# 与 atan2 同量纲（-π…π）：混进顶点角度后排序才是一个环，不会在
		# 0/2π 处断开——断开会把相邻扇区配错对，黑幕糊到空地上。
		angles.append(wrapf(step * float(i), -PI, PI))
	if nature != null:
		# 地形顶点也投射线：阴影边界必须精确切在崖角/墙角上。
		# 只靠扇面时阴影边缘的角误差可达百像素级（7.5°/条太粗）。
		# 顶点/折痕表在 NatureStack 烘焙（层增删置脏，其余时刻只读）——
		# 没有该接口的自定义 nature（测试桩）回退到逐层枚举。
		var lim := (radius + 8.0) * (radius + 8.0)
		if nature.has_method("vision_bake"):
			var bake: Dictionary = nature.vision_bake()
			for v in bake["verts"]:
				var dv: Vector2 = v - from
				if dv.length_squared() <= lim:
					var ta := atan2(dv.y, dv.x)
					angles.append(ta - VERTEX_EPS)
					angles.append(ta)
					angles.append(ta + VERTEX_EPS)
			# 坡体内部折痕（路堤肩线/交叠脊线）端点：凸高度棱投出的阴影
			# 同样需要补射线锚定，否则坡侧面的影子只能靠扇面插值。
			for cp in bake["creases"]:
				var dv2: Vector2 = cp - from
				if dv2.length_squared() <= lim:
					var ta2 := atan2(dv2.y, dv2.x)
					angles.append(ta2 - VERTEX_EPS)
					angles.append(ta2)
					angles.append(ta2 + VERTEX_EPS)
		else:
			for layer in nature.height_layers():
				for v in layer.area:
					var dv3: Vector2 = v - from
					if dv3.length_squared() <= lim:
						var ta3 := atan2(dv3.y, dv3.x)
						angles.append(ta3 - VERTEX_EPS)
						angles.append(ta3)
						angles.append(ta3 + VERTEX_EPS)
				for cp in TerrainRulesScript.ramp_crease_points(layer):
					var dv4: Vector2 = cp - from
					if dv4.length_squared() <= lim:
						var ta4 := atan2(dv4.y, dv4.x)
						angles.append(ta4 - VERTEX_EPS)
						angles.append(ta4)
						angles.append(ta4 + VERTEX_EPS)
	angles.sort()
	# 环级宽相位（2026-12-29 性能批）：先算每层相对眼的角度弧（AABB 四角，
	# 严格保守外扩）。不落进任何弧的方向 = 射线段必然错过所有高度层多边形
	# （凸 AABB 内任意点的方位角都在其四角弧内），ground_spans 答案解析可知
	# [0, r]——整个 profile/弦斜率解算跳过，这正是探针里的大头。
	var layer_arcs: Variant = _layer_arcs(from)
	var prev := -INF
	for ang in angles:
		# 去重：同一角度（共享顶点的两条边、端点与扇面重合）只留一条。
		if ang - prev < 0.00001:
			continue
		prev = ang
		var d := Vector2(cos(ang), sin(ang))
		var r := radius
		if directional:
			var cos_t := cos(ang - face_ang)
			r = radius * (back_ratio + (1.0 - back_ratio) * pow((1.0 + cos_t) * 0.5, curve))
		dirs.append(d)
		reachs.append(r)
		if layer_arcs != null and not _angle_in_arcs(ang, layer_arcs):
			# 平地方向：无层可碰，全程可见到 r（与 ground_spans 扁平剖面同解）。
			spans.append(PackedFloat32Array([0.0, r]))
		else:
			spans.append(VisibilityScript.ground_spans(nature, from, d, r, eye_h))
	return {"dirs": dirs, "reach": reachs, "spans": spans}


## 各高度层相对 `from` 的角度弧表：[[a0, a0+span], …]，span ≤ 2π。
## 眼落在某层 AABB（外扩 1px，与层边界带同量级——车停在层上是常态）上/内时
## 返回 null：全方向都可能穿过层，逐条真算（与旧行为一致，不剔除）。
## 没有任何高度层 → 空表：全环都是平地方向。
func _layer_arcs(from: Vector2):
	if nature == null:
		return []
	var out: Array = []
	for layer in nature.height_layers():
		var ab: Rect2 = layer.aabb()
		if ab.grow(1.0).has_point(from):
			return null
		# 四角方位角排序后找最大间隙：覆盖弧从间隙终点逆时针绕回间隙起点。
		# AABB 是凸的且不含眼 → 所有点的方位角都在这条弧内（保守成立）。
		var angs := PackedFloat32Array([
			atan2(ab.position.y - from.y, ab.position.x - from.x),
			atan2(ab.position.y - from.y, ab.end.x - from.x),
			atan2(ab.end.y - from.y, ab.end.x - from.x),
			atan2(ab.end.y - from.y, ab.position.x - from.x),
		])
		angs.sort()
		var gap := -1.0
		var a0 := 0.0
		for i in angs.size():
			var nxt: float = angs[(i + 1) % angs.size()] + (TAU if i == angs.size() - 1 else 0.0)
			var g := nxt - angs[i]
			if g > gap:
				gap = g
				a0 = angs[(i + 1) % angs.size()]
		out.append([a0, a0 + (TAU - gap)])
	return out


## 角 θ 是否落进任一弧（边界按覆盖处理，只保守不多剔）。
static func _angle_in_arcs(ang: float, arcs: Array) -> bool:
	for arc in arcs:
		if wrapf(ang - arc[0], 0.0, TAU) <= arc[1] - arc[0]:
			return true
	return false


## 单射线：从 `a` 到 `b` 之间看不看得见。判据只有一个（`Visibility.los_ok`）。
## eye_a / eye_b 是两端载具身高：视线从自己驾驶舱看对方的**车顶**，
## 车顶高出遮挡面的部分自然暴露——"太高了反而藏不住"。
func line_blocked(a: Vector2, b: Vector2,
		eye_a := TerrainRulesScript.EYE_H,
		eye_b := TerrainRulesScript.EYE_H) -> bool:
	return not VisibilityScript.los_ok(nature, a, b, eye_a, eye_b)


## NPC 的"看得见这个点吗"：距离 + 方向衰减 + 单射线。
## 方向公式与 `rings()` 完全一致（同一组参数），所以"AI 能看见的位置"
## 与"玩家黑幕里亮着的位置"是同一套语义，只是 NPC 不做整圈。
func sees_point(from: Vector2, facing: Vector2, point: Vector2,
		radius: float, back_ratio := 0.2, curve := 1.5,
		eye_a := TerrainRulesScript.EYE_H,
		eye_b := TerrainRulesScript.EYE_H) -> bool:
	var d: Vector2 = point - from
	var dist := d.length()
	if dist < 0.0001 or dist > radius:
		return false
	if facing.length_squared() > 0.0001:
		var cos_t := facing.normalized().dot(d / dist)
		var reach := radius * (back_ratio + (1.0 - back_ratio) * pow((1.0 + cos_t) * 0.5, curve))
		if dist > reach:
			return false
	return not line_blocked(from, point, eye_a, eye_b)


## ---- 视野环初值缓存（2026-12-31 用户定案）----
## 「雷达=视野但最远距离×2：先用视野算出一个初值，雷达直接复用这个初值做
## 修正，不要雷达和视野分别扫描。」view 层黑幕环（后台线程解算、主线程收割）
## 收割后 `feed()` 回灌 sim；sim 侧雷达回波的遮挡判定先查表（~0.1ms），
## 只有初值不置信（未回灌 / 过期 / 眼位漂移 / 目标贴着可见边界）才回落
## 单射线真算（修正路径）。
## 线程安全：feed 与查询都发生在主线程（收割点 / 物理帧）；任务体只写自己的
## 结果字典，收割前不碰缓存。
class RingCache extends RefCounted:
	## 回灌时的眼位 / 环半径 / 射线方向角表 / 逐射线可见区间表 / 物理帧号
	var eye := Vector2.ZERO
	var radius := 0.0
	var _angs := PackedFloat32Array()
	var spans: Array = []
	var frame := -1

	## 新鲜度：超过 6 个物理帧（100ms @60Hz）的环答案回落真算
	const MAX_AGE_FRAMES := 6
	## 眼位漂移超过这个距离就回落真算（阴影跟着旧眼位画会错位）
	const MAX_EYE_DRIFT := 24.0
	## 目标距离贴着可见区间边界这个范围内，初值不置信 → 回落真算（修正）
	const EDGE_MARGIN := 48.0

	func feed(p_eye: Vector2, p_radius: float,
			p_dirs: PackedVector2Array, p_spans: Array) -> void:
		eye = p_eye
		radius = p_radius
		spans = p_spans
		frame = Engine.get_physics_frames()
		# 方向角一次性烘焙：查询路径零三角函数（二分查最近射线）
		_angs = PackedFloat32Array()
		_angs.resize(p_dirs.size())
		for i in p_dirs.size():
			_angs[i] = p_dirs[i].angle()

	## 缓存对 `from` 处发起的判定是否可用
	func usable(from: Vector2) -> bool:
		if radius <= 0.0 or _angs.is_empty() or spans.size() != _angs.size():
			return false
		if Engine.get_physics_frames() - frame > MAX_AGE_FRAMES:
			return false
		return eye.distance_to(from) <= MAX_EYE_DRIFT

	## 遮挡初值：1 = 畅通 / 0 = 被挡 / -1 = 初值不置信（调用方回落真算）。
	## 判据与黑幕同源：目标距离落在该方向的可见区间内 = 玩家看得见 = 雷达照得到。
	## 角向不确定性也计入修正带：离最近射线越远、目标越远，横向误差越大
	## （dist·sin(半步角) 量级），贴近边界一律回落真算。
	func occlusion(from: Vector2, target: Vector2) -> int:
		if not usable(from):
			return -1
		var d := target - eye
		var dist := d.length()
		if dist < 0.001 or dist > radius:
			return -1
		var s: PackedFloat32Array = spans[_nearest_idx(d.angle())]
		var verdict := 0
		var near_edge := INF
		for j in range(0, s.size() - 1, 2):
			var a := float(s[j])
			var b := float(s[j + 1])
			if dist >= a and dist <= b:
				verdict = 1
			near_edge = minf(near_edge, minf(absf(dist - a), absf(dist - b)))
		if near_edge < maxf(EDGE_MARGIN, dist * 0.07):
			return -1
		return verdict

	## 角度的环形最近射线（_angs 升序且都在 [-π, π]，二分后比较相邻两个）
	func _nearest_idx(ang: float) -> int:
		var lo := 0
		var hi := _angs.size() - 1
		while lo < hi:
			var mid := (lo + hi) >> 1
			if float(_angs[mid]) < ang:
				lo = mid + 1
			else:
				hi = mid
		var best := lo
		if lo > 0 and absf(ang - float(_angs[lo - 1])) < absf(ang - float(_angs[lo])):
			best = lo - 1
		return best
