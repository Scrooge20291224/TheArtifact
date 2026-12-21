extends Node2D

## 真黑幕（DESIGN §19）：把"看不见"的地方整块涂黑，边界就是 `Perception` 算出的可见多边形。
##
## 画法：多边形是星形的（顶点按角度围绕眼睛排序），所以只要把每一对相邻顶点
## 沿径向拉到远处，得到一圈四边形——它们的并集正好是"多边形之外"的全部区域。
## 不需要对多边形做布尔运算，也不需要逐像素遮罩。
##
## 眼睛周围留一圈 `min_radius` 不被涂黑：自己车身上挂的模块会伸出可见多边形之外，
## 不留这一圈的话，自己的车会被切掉一半。
##
## **暴露挖洞（2026-12-21，用户定义）**：车心在阴影里、但车顶高出遮挡面被看见的
## 载具，在其外接圆处挖一块亮区——"太高了反而暴露位置"。实现：与洞相交的
## 黑幕四边形按角度细分成窄条，每条解析求与洞圆的径向交区间并跳过——
## 精确到条宽（≈1°，600px 处弧矢差 <0.1px），无布尔运算、无"圆完全在
## 多边形内"的退化情形。

## false = 这一关不做视野限制（全图可见）。
var enabled := true
## 可见多边形（世界坐标，顶点按角度升序）。
var poly := PackedVector2Array()
## 眼睛位置（世界坐标）。
var eye := Vector2.ZERO
## 视野半径 / 内圈保留半径
var radius := 1600.0
var min_radius := 58.0
## 暴露挖洞列表：每项 {"pos": Vector2 圆心, "radius": float 外接圆}。
## 由上层（arena）按 LOS 判据（车顶可见）逐敌计算后灌入。
var holes: Array = []
## 黑幕颜色与边缘宽度
## **必须不透明**：半透明整屏填充要让 GPU 先读一次目标像素再混合，
## 在填充率吃紧的机器上这一读就是纯亏；0.97 和 1.0 肉眼分不出来（下面那层本来就要全黑）。
var shade := Color(0.02, 0.02, 0.03, 1.0)
var edge := Color(0.10, 0.12, 0.16, 0.85)

## 性能诊断（临时）：上一次 _draw 的耗时与三角形数，交给 game 汇总打印。
var last_draw_usec := 0
var last_tri_count := 0

## 挖洞条宽（弧度）。≈1.7°：600px 处条间弧矢差约 0.07px，肉眼无感。
const HOLE_STRIP := 0.03


func _ready() -> void:
	# 压在所有装配体与特效之上，但低于 HUD（HUD 在 CanvasLayer 里）
	z_index = 90


func _draw() -> void:
	if not enabled or poly.size() < 3:
		return
	var t0 := Time.get_ticks_usec()
	var n := poly.size()
	var inner := PackedVector2Array()
	inner.resize(n)
	for i in n:
		var d: Vector2 = poly[i] - eye
		if d.length() < min_radius:
			inner[i] = eye + d.normalized() * min_radius if d.length() > 0.001 else eye
		else:
			inner[i] = poly[i]
	# **一次性提交**：把所有补集四边形拼进同一个三角形数组，
	# 只发一个绘制命令。逐块 draw_colored_polygon 等于每块都要单独三角化 + 一个命令，
	# 180 块就是 180 次——这是绘制侧最容易吃掉帧时间的地方。
	var verts := PackedVector2Array()
	var indices := PackedInt32Array()
	var colors := PackedColorArray()
	var tri := 0
	for i in n:
		var j := (i + 1) % n
		# 相邻两条射线打到同一个墙点时，这条"缝"的面积为零：跳过。
		# 不跳过会退化成四点重合的四边形，Godot 的三角化会直接报错。
		if inner[i].distance_to(inner[j]) < 0.5:
			continue
		var di: Vector2 = inner[i] - eye
		var dj: Vector2 = inner[j] - eye
		if di.length() < 0.001 or dj.length() < 0.001:
			continue
		if di.length() >= radius or dj.length() >= radius:
			continue
		var oi: Vector2 = eye + di.normalized() * radius
		var oj: Vector2 = eye + dj.normalized() * radius
		if oi.distance_to(oj) < 0.5:
			continue
		var touched := _holes_touching(inner[i], inner[j], oj, oi)
		if touched.is_empty():
			var base := verts.size()
			verts.append(inner[i])
			verts.append(inner[j])
			verts.append(oj)
			verts.append(oi)
			for _k in 4:
				colors.append(shade)
			indices.append(base)
			indices.append(base + 1)
			indices.append(base + 2)
			indices.append(base)
			indices.append(base + 2)
			indices.append(base + 3)
			tri += 2
		else:
			# 与暴露洞相交：细分窄条 + 解析径向挖除，碎块单独提交（洞很少，代价可忽略）
			tri += _draw_strips(inner[i], inner[j], touched)
	# 视野边缘那条淡线：也拼进同一个三角形数组。
	# 原来逐条 draw_line，48 条边就是 48 个独立绘制命令，每个都要单独提交——
	# 这是黑幕最贵的部分（绘制调用从 146 涨到 240 就是它），全部并进来只有 1 个命令。
	for i in n:
		var j := (i + 1) % n
		var a: Vector2 = inner[i]
		var b: Vector2 = inner[j]
		var span: Vector2 = b - a
		if span.length_squared() < 0.0004:
			continue
		# 穿过暴露洞的边线不画（否则亮区上会横一条淡线）
		var mid := (a + b) * 0.5
		var skip := false
		for h in holes:
			if mid.distance_to(h["pos"]) < float(h["radius"]):
				skip = true
				break
		if skip:
			continue
		var nrm: Vector2 = span.normalized().orthogonal() * 0.5
		var base := verts.size()
		verts.append(a - nrm)
		verts.append(b - nrm)
		verts.append(b + nrm)
		verts.append(a + nrm)
		for _k in 4:
			colors.append(edge)
		indices.append(base)
		indices.append(base + 1)
		indices.append(base + 2)
		indices.append(base)
		indices.append(base + 2)
		indices.append(base + 3)
		tri += 2
	if tri > 0:
		RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), indices, verts, colors)
	last_tri_count = tri
	last_draw_usec = Time.get_ticks_usec() - t0


## 黑幕四边形（内边 a-b、外弧端点 d-c）与哪些暴露洞相交。
## 保守圆测试：洞圆碰到四条边任一条即算相交（多算无害，走细分路径仍正确）。
func _holes_touching(a: Vector2, b: Vector2, c: Vector2, d: Vector2) -> Array:
	var out: Array = []
	for h in holes:
		var p: Vector2 = h["pos"]
		var r: float = float(h["radius"])
		if p.distance_to(eye) - r > radius:
			continue
		if p.distance_to(_seg_closest(eye, a, b)) <= r \
				or p.distance_to(_seg_closest(eye, c, d)) <= r \
				or p.distance_to(_seg_closest(eye, a, d)) <= r \
				or p.distance_to(_seg_closest(eye, b, c)) <= r:
			out.append(h)
	return out


## 点 p 到线段 a-b 的最近点。
static func _seg_closest(p: Vector2, a: Vector2, b: Vector2) -> Vector2:
	var v := b - a
	var l2 := v.length_squared()
	if l2 < 1e-8:
		return a
	var t := clampf((p - a).dot(v) / l2, 0.0, 1.0)
	return a + v * t


## 四边形被暴露洞挖空：按角度细分窄条，逐条解析挖除后画碎块。
## `touched` 是外层已判定相交的洞列表（免重复求交）。返回生成的三角形数。
func _draw_strips(a: Vector2, b: Vector2, touched: Array) -> int:
	var tri := 0
	var ang_a := (a - eye).angle()
	var span := angle_difference(ang_a, (b - eye).angle())
	var steps := maxi(int(ceil(absf(span) / HOLE_STRIP)), 1)
	var prev_in := a
	var prev_dir := (a - eye).normalized()
	for k in range(1, steps + 1):
		var ang := ang_a + span * float(k) / float(steps)
		var dir := Vector2.from_angle(ang)
		# 内边交点：射线 eye→dir 与弦 a-b（解析，s = cross(a-eye, b-a)/cross(dir, b-a)）
		var in_pt := a
		var chord := b - a
		var den := dir.cross(chord)
		if absf(den) > 1e-9:
			var s := (a - eye).cross(chord) / den
			if s > 0.0:
				in_pt = eye + dir * s
		var cur_in := in_pt
		# 暗区径向区间 [ρin, radius]，减去每个洞的径向交区间后逐段画
		var segs: Array = [[cur_in.length(), radius]]
		for h in touched:
			var m: Vector2 = h["pos"] - eye
			var r: float = float(h["radius"])
			var pm := dir.dot(m)
			var disc := pm * pm - m.length_squared() + r * r
			if disc <= 0.0:
				continue
			var sq := sqrt(disc)
			var tn := maxf(pm - sq, cur_in.length())
			var tf := minf(pm + sq, radius)
			if tf <= tn:
				continue
			var next_segs: Array = []
			for seg in segs:
				if tf <= seg[0] or tn >= seg[1]:
					next_segs.append(seg)
					continue
				if tn > seg[0]:
					next_segs.append([seg[0], tn])
				if tf < seg[1]:
					next_segs.append([tf, seg[1]])
			segs = next_segs
		for seg in segs:
			var q0 := eye + prev_dir * float(seg[0])
			var q1 := eye + dir * float(seg[0])
			var q2 := eye + dir * float(seg[1])
			var q3 := eye + prev_dir * float(seg[1])
			draw_colored_polygon(PackedVector2Array([prev_in, q1, q2, q3])
				if seg[0] <= 0.001 else PackedVector2Array([q0, q1, q2, q3]), shade)
			tri += 2
		prev_in = cur_in
		prev_dir = dir
	return tri
