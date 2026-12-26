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
		for layer in nature.height_layers():
			for v in layer.area:
				var dv: Vector2 = v - from
				if dv.length_squared() <= (radius + 8.0) * (radius + 8.0):
					var ta := atan2(dv.y, dv.x)
					angles.append(ta - VERTEX_EPS)
					angles.append(ta)
					angles.append(ta + VERTEX_EPS)
			# 坡体内部折痕（路堤肩线/交叠脊线）端点：凸高度棱投出的阴影
			# 同样需要补射线锚定，否则坡侧面的影子只能靠扇面插值。
			for cp in TerrainRulesScript.ramp_crease_points(layer):
				var dv2: Vector2 = cp - from
				if dv2.length_squared() <= (radius + 8.0) * (radius + 8.0):
					var ta2 := atan2(dv2.y, dv2.x)
					angles.append(ta2 - VERTEX_EPS)
					angles.append(ta2)
					angles.append(ta2 + VERTEX_EPS)
	angles.sort()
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
		spans.append(VisibilityScript.ground_spans(nature, from, d, r, eye_h))
	return {"dirs": dirs, "reach": reachs, "spans": spans}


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
