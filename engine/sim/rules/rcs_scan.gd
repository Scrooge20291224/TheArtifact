extends RefCounted
class_name RcsScan

## RCS 射线扫描器——形状系数的烘焙算法（补充设计第 12 条，2026-12-27 冻结）。
##
## 复活 v0.0.2 Pygame RadarSim.py 的口径，改成 Godot 纯静态几何：
##   装配体多边形每条边 = 一面镜；质心包围圆上均匀布观测方位；
##   每个方位向目标发一束扇形射线，最多反弹 10 次；
##   **只统计恰好一次镜面反弹、且穿出观测环的方向落在照射方位 ±2 档内
##   （±10°，相当于雷达主瓣宽度）的射线**——单站雷达语义：回波回到照射
##   方向才算数。5° 步长下镜面反射只有法线 ±2.5° 锥内的射线原路返回，
##   窗宽必须覆盖两档步长，否则平板正对的回波也会被窗吃掉。斜面/锯齿把
##   能量散射到别的方位（原版口径：一次反弹变 RED 才被接收器计数，
##   直穿 GREEN 不算）；二次反弹起不再计数（原版 BLUE 不计数，提前终止）。
##   回波按**离开方位角**入账（双基地语义：A 站照射、B 站接收，补充设计第 6 条）。
## 输出：按方位角的回波计数曲线——RCS 按朝向分布，不是单一数值。
##
## 烘焙节奏（冻结版裁决③）：装配体多边形变化 → **完整重扫**，不做角度增量
## （丢失外部模块暴露的形状会反射到更多角度）；实时路径只剩按方位角查本曲线。
## 与原版的三处偏差（确定性等价简化，均有注释）：
##   1. 原版回波后射线继续传播可重复计数；本版记首回波即终止；
##   2. 原版接收器是环上的离散短线段（10px），间隙会漏波；本版按离开角
##      就近吸附到方位档——环连续覆盖，语义等价且无间隙噪声；
##   3. 原版依赖 RayTracer submodule 的 FlatMirror；本版用 Geometry2D 原语重写。

const DEFAULT_ASPECTS := 72        # 360° / 5°（原版口径）
const DEFAULT_RAYS := 37           # 180° 扇形 / 5°（原版口径）
const DEFAULT_MAX_BOUNCE := 10     # 原版口径


## 主入口：返回长度 = aspects 的回波计数曲线（下标 i = 方位角 i·TAU/aspects，0 = +x）。
static func scan(poly: PackedVector2Array, aspects := DEFAULT_ASPECTS,
		rays_per_aspect := DEFAULT_RAYS, max_bounce := DEFAULT_MAX_BOUNCE) -> PackedFloat32Array:
	var counts := PackedFloat32Array()
	counts.resize(aspects)
	counts.fill(0.0)
	var n := poly.size()
	if n < 3:
		return counts

	var centroid := _centroid(poly)
	# 包围半径：最远顶点到质心的距离，再加安全边距——发射点必须在形外，
	# 否则（如尖角恰在 +x 轴上的三角）发射点会落在顶点上，贴边命中全被
	# t>1e-4 过滤，射线穿进多边形内部在内壁间乱弹。
	var radius := 0.0
	for v in poly:
		radius = maxf(radius, v.distance_to(centroid))
	radius = maxf(radius, 1.0) + 20.0

	# 镜面组：每条边一段线段（原版 FlatMirror 展开成端点对）。
	var mirrors: Array = []   # PackedVector2Array([a, b]) × n
	for i in n:
		mirrors.append(PackedVector2Array([poly[i], poly[(i + 1) % n]]))

	var max_travel := radius * 2.0 + 10.0
	for a in aspects:
		var theta := TAU * float(a) / float(aspects)
		var receiver := centroid + Vector2(cos(theta), sin(theta)) * radius
		var inward := (centroid - receiver).normalized()
		var half_fan := PI * 0.5
		for r in rays_per_aspect:
			# ±90° 扇形（原版 180°/5°），中心对准目标。
			var t := -half_fan + PI * float(r) / float(rays_per_aspect - 1)
			var hit_aspect := _trace_ray(receiver, inward.rotated(t),
				centroid, radius, mirrors, max_travel, max_bounce, aspects, a)
			if hit_aspect >= 0:
				counts[hit_aspect] += 1.0
	return counts


## 单射线追踪。返回计入的方位档（-1 = 散射丢失 / 回波没回到照射方向）。
## 口径（对照原版 ray_trace 的颜色规则 + 单站收紧）：
## 直穿（0 反弹，GREEN）不计数；恰好一次反弹（RED）且回到照射方位 ±1 档
## 才计数；二次反弹起（BLUE）不再计数。
static func _trace_ray(pos: Vector2, dir: Vector2, centroid: Vector2, radius: float,
		mirrors: Array, max_travel: float, budget: int, aspects: int, emit_aspect: int) -> int:
	var p := pos
	var d := dir.normalized()
	var bounces := 0
	while bounces <= budget:
		var end_p := p + d * max_travel
		# 最近镜面交点
		var best_t := INF
		var best_mirror := -1
		var best_point := Vector2.ZERO
		for m in mirrors.size():
			var seg: PackedVector2Array = mirrors[m]
			var hit = Geometry2D.segment_intersects_segment(p, end_p, seg[0], seg[1])
			if hit != null:
				var t: float = p.distance_to(hit)
				if t > 1e-4 and t < best_t:
					best_t = t
					best_mirror = m
					best_point = hit
		# 观测环（质心为圆心）：从环内穿出的位置即回波落点。
		var ring_p := _circle_exit(p, d, centroid, radius)
		if ring_p != Vector2.INF and bounces == 1:
			var ring_t := p.distance_to(ring_p)
			if ring_t < best_t:
				# 单站收紧：回波要回到照射方位 ±2 档（±10°，主瓣宽度）内才计入
				# 原方位；散射到别的方位 = 能量丢失（隐身外形的扣分来源）。
				var ang := wrapf((ring_p - centroid).angle(), 0.0, TAU)
				var exit_aspect := int(round(ang / TAU * float(aspects))) % aspects
				var da := absi(exit_aspect - emit_aspect)
				da = mini(da, aspects - da)
				return exit_aspect if da <= 2 else -1
		if best_mirror < 0:
			return -1
		# 镜面反射（补充设计第 12 条：原版 FlatMirror.reflect 等价几何）。
		var seg: PackedVector2Array = mirrors[best_mirror]
		var edge := (seg[1] - seg[0]).normalized()
		var nrm := edge.orthogonal()
		if nrm.dot(d) > 0.0:
			nrm = -nrm
		d = (d - 2.0 * d.dot(nrm) * nrm).normalized()
		p = best_point + d * 1e-3
		bounces += 1
		# 二次反弹起不再可能计数（原版 BLUE 不被接收器统计）→ 提前终止。
		if bounces >= 2:
			return -1
	return -1


## 射线从 p 沿 d 与圆（圆心 c、半径 r）的离开交点；p 在圆外或切向飞失 → INF。
static func _circle_exit(p: Vector2, d: Vector2, c: Vector2, r: float) -> Vector2:
	var f := p - c
	var b := f.dot(d)
	var disc := b * b - (f.length_squared() - r * r)
	if disc < 0.0:
		return Vector2.INF
	var sq := sqrt(disc)
	var t := -b + sq
	var t_in := -b - sq
	# p 已在圆外（t_in < 0 且 t > 0）：不再算"穿出"——环只接收从内部返回的波。
	if t_in > 1e-4:
		return Vector2.INF
	if t <= 1e-4:
		return Vector2.INF
	return p + d * t


static func _centroid(poly: PackedVector2Array) -> Vector2:
	var acc := Vector2.ZERO
	for v in poly:
		acc += v
	return acc / maxf(poly.size(), 1)
