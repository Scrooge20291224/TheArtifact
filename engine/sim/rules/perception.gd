class_name Perception
extends RefCounted

const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

## 视野感知（DESIGN §19）。**玩家黑幕与 AI 感知读同一份结果**：
## 一帧算一次"可见多边形"，玩家看到的黑幕边界 = AI 判断能不能看见的边界。
##
## 这是"AI 不偷看墙后"的结构保证：没有第二套判定可以作弊，
## AI 想知道某块模块在不在"屏幕上"，就是把它的位置丢进 `sees()`。
##
## 与炮塔传感器（`Abilities.TurretAI`）的区别：那套是"无人兵器装了传感器"，
## 只给它自己用；这一套是"这个单位像人一样看着屏幕"，玩家与敌人同构。

## 地形高度 LOS（批 C，DESIGN §835）：可用时单点判定（line_blocked /
## sees_point）直接走 `TerrainRules.los_ok`——墙顶高度（矮墙豁免）、地形遮挡、
## 近距豁免统一在同一个判据里，不另写第二套墙规则。
## null = 无地形关，退化为纯墙段/物理射线判定（旧行为）。
var nature = null

## 物理空间（`_physics_process` 里取 `get_world_2d().direct_space_state`）。
var space: PhysicsDirectSpaceState2D = null
## 粗扇面射线条数（保证射程边界是弧而不是弦）。墙体端点会再额外补射线，
## 所以这里不需要密：48 条 = 7.5°/条，1500 半径上的弦高只有约 3px，肉眼无感。
var rays := 48
## 遮挡只认 Nature 层（墙、障碍）。车体不挡视线——否则自己车身上挂的模块会把视野切碎。
## **只在没有解析遮挡表时用于物理回退**。
var occluder_mask := 0
## 静态遮挡（世界坐标线段表）。
## 有这张表就**完全不碰物理**：每帧只做"射线 × 线段"的解析求交。
## 内部用三条并行 PackedVector2Array（端点 a、端点 b、b−a）：
## 热循环里只访问打包数组，不装箱、不建对象，也不走函数调用——
## 实测这套改法把每帧计算从 4.4 ms 压到 1 ms 量级（见 DESIGN §19.3）。
var segments: Array = []
var _sa := PackedVector2Array()
var _sb := PackedVector2Array()
var _sv := PackedVector2Array()
## 每段的包围盒（预计算，宽相位快筛）：射线求交循环先按
## "射线包围盒 × 段包围盒"剪掉不相交的段，再进解析求交——
## 边界墙/长墙离射线方向很远时整个内层循环变成一次比较（2026-12-21 性能批）。
var _sminx := PackedFloat32Array()
var _sminy := PackedFloat32Array()
var _smaxx := PackedFloat32Array()
var _smaxy := PackedFloat32Array()


func _init(p_space: PhysicsDirectSpaceState2D = null) -> void:
	space = p_space
	occluder_mask = Types.LAYER_NATURE


## 用一组世界坐标线段（`[a, b]`）替换解析遮挡表。墙增删后由上层重新灌一次。
## 灌进并行打包数组，热循环里不再碰嵌套 Array。
func set_segments(list: Array) -> void:
	segments = list
	var n := list.size()
	_sa.resize(n)
	_sb.resize(n)
	_sv.resize(n)
	_sminx.resize(n)
	_sminy.resize(n)
	_smaxx.resize(n)
	_smaxy.resize(n)
	for i in n:
		var a: Vector2 = list[i][0]
		var b: Vector2 = list[i][1]
		_sa[i] = a
		_sb[i] = b
		_sv[i] = b - a
		_sminx[i] = minf(a.x, b.x)
		_sminy[i] = minf(a.y, b.y)
		_smaxx[i] = maxf(a.x, b.x)
		_smaxy[i] = maxf(a.y, b.y)


## 由矩形生成 4 条边界线段（墙、甲板这类轴对齐块）。上层刷新时调一次。
static func rect_segments(r: Rect2) -> Array:
	return [
		[r.position, Vector2(r.end.x, r.position.y)],
		[Vector2(r.end.x, r.position.y), r.end],
		[r.end, Vector2(r.position.x, r.end.y)],
		[Vector2(r.position.x, r.end.y), r.position],
	]


## 射线与线段求交的推导（热循环里是内联的，这里留作说明）：
##   origin + t·dir = a + u·(b−a)，设 v1 = origin − a、v2 = b − a、den = dir×v2
##   t = −(v1×v2)/den      u = −(v1×dir)/den
## 负号来自 v1 的方向（端点 → 眼睛）。漏掉会让"正前方的墙"算出负距离被丢掉，
## 表现为墙完全不挡视线。


## 以 `from` 为眼、`radius` 为**正面**最远距离的可见多边形（顶点按角度升序，星形可三角化）。
##
## 视野是**方向性**的：正面最远、侧面中等、背面很短，用与朝向的夹角做平滑衰减
## （余弦连续，不会在 ±180° 处跳变）：
##   ratio(θ) = back + (1 - back) × ((1 + cosθ) / 2)^curve
## 默认 back=0.2、curve=1.5 → 正面 1.0、侧面约 0.36、背面 0.2（正面 1500 时约 1500/540/300）。
##
## `facing = Vector2.ZERO` 退化成全向圆（炮塔传感器、调试用）。
func polygon(
	from: Vector2, radius: float, facing := Vector2.ZERO,
	back_ratio := 0.2, curve := 1.5, eye_h := TerrainRulesScript.EYE_H
) -> PackedVector2Array:
	var use_segments := _sa.size() > 0
	var use_terrain := nature != null
	# 地形关的遮挡由 los_ground_reach 独占：2D 物理射线不认识高度，会把
	# 斜坡/台地的碰撞体 2D 投影当墙（射线被坡的侧缘截断，坡面错误进阴影
	# ——c11 复核实测：射线在坡东缘 x=50 被截于 326，而地表判据给 400）。
	# 物理回退只服务无地形关（旧行为零变化）。
	if not use_segments and space == null and not use_terrain:
		return PackedVector2Array([from, from + Vector2(radius, 0.0)])
	var nseg := _sa.size()
	var ox := from.x
	var oy := from.y
	var face_ang := facing.angle() if facing.length() > 0.001 else 0.0
	var directional := facing.length() > 0.001

	# ① 角度集合：粗扇面（射程弧）+ 墙体端点（阴影轮廓）。
	# 端点射线是"阴影边缘精确"的来源：只在墙角两侧多投两条，就能让阴影正好切在墙角上，
	# 而不是靠把扇面加密到 180 条去逼近。总条数反而更少。
	var angles := PackedFloat32Array()
	var fan_step := TAU / float(rays)
	for i in rays:
		# 必须和 `atan2` 同量纲：都落到 (-π, π]。
		# 扇面若留在 [0, 2π)，混进端点角度后排序会把"同一方向"排到列表两端，
		# 多边形顶点顺序错乱，补集四边形就会糊到本该通透的空地上（表现为空地发黑）。
		angles.append(wrapf(fan_step * float(i), -PI, PI))
	const EPS := 0.0006
	if use_terrain:
		# 地形/带高墙的遮挡层顶点也投端点射线：黑幕的阴影边界必须精确切在
		# 崖角/墙角上——只靠扇面射线时阴影边缘的角差可达百像素级（7.5°/条太粗）。
		for layer in nature.height_layers():
			for vi in layer.area.size():
				var tv: Vector2 = layer.area[vi]
				var tdv: Vector2 = tv - from
				if tdv.length_squared() <= (radius + 8.0) * (radius + 8.0):
					var ta := atan2(tdv.y, tdv.x)
					angles.append(ta - EPS)
					angles.append(ta)
					angles.append(ta + EPS)
	for k in nseg:
		# 每个端点投**三条**：端点本身 + 两侧 ±ε。
		# 端点那条是"窄缝能透光"的关键——只留 ±ε 时，缝隙很窄或墙很远，
		# 偏移不到半像素，穿过缝的射线会擦到墙角被判成撞墙，缝后面整块变黑。
		# 两侧两条负责把墙角夹出精确的阴影轮廓。
		var a := _sa[k]
		var da: Vector2 = a - from
		if da.length_squared() <= (radius + 8.0) * (radius + 8.0):
			var aa := atan2(da.y, da.x)
			angles.append(aa - EPS)
			angles.append(aa)
			angles.append(aa + EPS)
		var b := _sb[k]
		var db: Vector2 = b - from
		if db.length_squared() <= (radius + 8.0) * (radius + 8.0):
			var ab := atan2(db.y, db.x)
			angles.append(ab - EPS)
			angles.append(ab)
			angles.append(ab + EPS)
	angles.sort()

	var pts := PackedVector2Array()
	var prev_ang := -INF
	for ang in angles:
		# 去重：同一角度（共享墙角的两个线段、或端点与扇面重合）只留一条
		if ang - prev_ang < 0.00001:
			continue
		prev_ang = ang
		var dx := cos(ang)
		var dy := sin(ang)
		var reach := radius
		if directional:
			var cos_t := cos(ang - face_ang)
			reach = radius * (back_ratio + (1.0 - back_ratio) * pow((1.0 + cos_t) * 0.5, curve))
		var best := reach
		if use_segments:
			# 射线包围盒（原点 → 原点+dir×best）：先做"段盒 × 射线盒"宽相位快筛，
			# 方向相反/远处的段一次比较就跳掉，不再逐段进解析求交。
			var rx0 := ox
			var ry0 := oy
			var rx1 := ox + dx * reach
			var ry1 := oy + dy * reach
			if rx1 < rx0:
				var tmp := rx0
				rx0 = rx1
				rx1 = tmp
			if ry1 < ry0:
				var tmpy := ry0
				ry0 = ry1
				ry1 = tmpy
			# 解析求交，**内联**：这里是全帧最热的循环，
			# 每次调用一个函数、每次取嵌套数组都会付 GDScript 的装箱与调用开销。
			for k in nseg:
				if _sminx[k] > rx1 or _smaxx[k] < rx0 \
						or _sminy[k] > ry1 or _smaxy[k] < ry0:
					continue
				var v2 := _sv[k]
				var den := dx * v2.y - dy * v2.x
				if absf(den) < 0.000001:
					continue
				var a := _sa[k]
				var v1x := ox - a.x
				var v1y := oy - a.y
				var t := -(v1x * v2.y - v1y * v2.x) / den
				if t < 0.0 or t >= best:
					continue
				var u := -(v1x * dy - v1y * dx) / den
				if u < 0.0 or u > 1.0:
					continue
				best = t
		elif space != null and not use_terrain:
			var q := PhysicsRayQueryParameters2D.create(from, from + Vector2(dx, dy) * reach, occluder_mask)
			var hit := space.intersect_ray(q)
			if not hit.is_empty():
				best = from.distance_to(hit["position"])
		if use_terrain:
			# 地表可见距离（批 C 二修）：黑幕问"地面亮不亮"——视线终点落在
			# 地表本身，弦全程掠过地形剖面才可见。台面在台上恒可见（平弦），
			# 阴影只在崖/坑沿之外，贴沿探头时豁免——旧的 los_block_t 单位眼
			# 语义会让台上黑幕被自己的台面截到 ~150px（台上台下视野差距巨大）。
			var td: float = TerrainRulesScript.los_ground_reach(
				nature, from, Vector2(dx, dy), reach, eye_h)
			if td < best:
				best = td
		pts.append(Vector2(ox + dx * best, oy + dy * best))
	return pts


## 单射线遮挡判定：从 `a` 到 `b` 之间有没有遮挡。
## nature 可用 → 直接走 `TerrainRules.los_ok`（地形高度维度的唯一判据）；
## eye_a / eye_b：两端载具身高（z 轴，2026-12-21）——AI 看目标是看它的
## **车顶**（target 身高）而不是地面点，高出遮挡面的车身自然暴露。
## 否则退化为墙段表 / 物理射线（旧行为，无地形关零变化）。
## 这是完整多边形算法的**极简版**——不排序、不建数组、命中即返回。
func line_blocked(a: Vector2, b: Vector2,
		eye_a := TerrainRulesScript.EYE_H,
		eye_b := TerrainRulesScript.EYE_H) -> bool:
	if nature != null:
		return not TerrainRulesScript.los_ok(nature, a, b, eye_a, eye_b)
	if _sa.is_empty():
		return _physics_blocked(a, b)
	var dx := b.x - a.x
	var dy := b.y - a.y
	var span := sqrt(dx * dx + dy * dy)
	if span < 0.0001:
		return false
	dx /= span
	dy /= span
	var nseg := _sa.size()
	for k in nseg:
		var v2 := _sv[k]
		var den := dx * v2.y - dy * v2.x
		if absf(den) < 0.000001:
			continue
		var pa := _sa[k]
		var v1x := a.x - pa.x
		var v1y := a.y - pa.y
		var t := -(v1x * v2.y - v1y * v2.x) / den
		if t < 0.0 or t >= span:
			continue
		var u := -(v1x * dy - v1y * dx) / den
		if u < 0.0 or u > 1.0:
			continue
		return true
	return false


func _physics_blocked(a: Vector2, b: Vector2) -> bool:
	if space == null:
		return false
	var q := PhysicsRayQueryParameters2D.create(a, b, occluder_mask)
	return not space.intersect_ray(q).is_empty()


## NPC 的"看得见这个点吗"：**方向衰减 + 单射线**。
## 方向公式与 `polygon()` 完全一致（radius / back_ratio / curve 同一组），
## 所以"AI 能看见的位置"和"玩家黑幕里亮着的位置"仍然是同一套语义，
## 只是 NPC 不再为了一次是/否判定去算整圈多边形。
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


## 把一块**世界坐标轮廓**裁进可见多边形，返回看得见的那几块（世界坐标，可能 0~N 块）。
## 这是"看见墙/看见车"的完整答案：不是中心点过不过得了判定，
## 而是**看得见的那部分轮廓与它的顶点坐标**——AI 靠这些顶点判断"墙到哪、缝多宽"。
func visible_parts(poly: PackedVector2Array, shape: PackedVector2Array) -> Array:
	if poly.size() < 3 or shape.size() < 3:
		return []
	return Geometry2D.intersect_polygons(shape, poly)


## "屏幕上看得见这个点"：点在可见多边形内即成立。
func sees(poly: PackedVector2Array, point: Vector2) -> bool:
	if poly.size() < 3:
		return false
	return Geometry2D.is_point_in_polygon(point, poly)


## 能不能看见某个装配体（按质心判，避免"只露出一角"的抖动）。
func sees_assembly(poly: PackedVector2Array, asm) -> bool:
	if asm == null or not is_instance_valid(asm):
		return false
	return sees(poly, asm.global_transform * asm.center_of_mass)
