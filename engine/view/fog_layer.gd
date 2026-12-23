extends Node2D

## 视野黑幕（DESIGN §19）：把"看不见"的地方整块涂黑。
## 输入不是"可见多边形"，而是**逐条射线的地表可见区间**（`Visibility.ground_spans`）：
## 一条射线可以有多段可见（坑/崖之后重新亮起），所以黑幕由"每两个相邻射线之间的
## 不可见区间"拼出——每个不可见区间一个四边形，区间之间天然互不重叠。
##
## 为什么不画"星形多边形 + 径向补集"（2026-12-23 重写的直接原因）：那种画法
## 每个角度只能有一个距离，**从结构上**表达不了"近处黑、越过崖沿又亮"，
## 也表达不了隔坑的对岸——用户截图里两个错误都是它的必然结果。
##
## 眼睛周围留一圈 `min_radius` 不被涂黑：自己车身上挂的模块会伸出可见区之外，
## 不留这一圈的话，自己的车会被切掉一半。
##
## **暴露挖洞（2026-12-21，用户定义）**：车心在阴影里、但车顶高出遮挡面被看见的
## 载具，在其外接圆处挖一块亮区——"太高了反而暴露位置"。洞的判据是同一个
## `Visibility.los_ok`，不是另一套规则；这里只负责把它从黑幕里挖掉：
## 与洞相交的四边形按角度细分成窄条，每条解析求与洞圆的径向交区间并跳过。

const DrawLayers = preload("res://engine/view/draw_layers.gd")

## false = 这一关不做视野限制（全图可见）。
var enabled := true
## 射线方向（世界系单位向量，按角度升序；最后一个与第一个相邻）。
var dirs := PackedVector2Array()
## 每条射线的有效射程（方向衰减后的最远距离）。
var reach := PackedFloat32Array()
## 每条射线的地表可见区间，`[d0, d1, d0, d1, …]`（世界像素）。
var spans: Array = []
## 眼睛位置（世界坐标）。
var eye := Vector2.ZERO
## 涂黑半径（要盖满屏幕）/ 内圈保留半径
var radius := 1600.0
var min_radius := 58.0
## 暴露挖洞列表：每项 {"pos": Vector2 圆心, "radius": float 外接圆}。
## 由上层（vision_view）按同一个 LOS 判据（车顶可见）逐敌计算后灌入。
var holes: Array = []
## 黑幕颜色与边缘宽度
## **必须不透明**：半透明整屏填充要让 GPU 先读一次目标像素再混合，
## 在填充率吃紧的机器上这一读就是纯亏；0.97 和 1.0 肉眼分不出来（下面那层本来就要全黑）。
var shade := Color(0.02, 0.02, 0.03, 1.0)
var edge := Color(0.10, 0.12, 0.16, 0.85)

## 性能诊断：上一次 _draw 的耗时与三角形数。
var last_draw_usec := 0
var last_tri_count := 0

## 挖洞条宽（弧度）。≈1.7°：600px 处条间弧矢差约 0.07px，肉眼无感。
const HOLE_STRIP := 0.03


func _ready() -> void:
	z_index = DrawLayers.FOG


func _draw() -> void:
	if not enabled or dirs.size() < 2:
		return
	var t0 := Time.get_ticks_usec()
	var n := dirs.size()
	# **一次性提交**：所有四边形拼进同一个三角形数组，只发一个绘制命令。
	var verts := PackedVector2Array()
	var indices := PackedInt32Array()
	var colors := PackedColorArray()
	var tri := 0
	for i in n:
		var j := (i + 1) % n
		var di: Vector2 = dirs[i]
		var dj: Vector2 = dirs[j]
		var sp: PackedFloat32Array = spans[i]
		var r: float = reach[i]
		var cur := 0.0
		for k in range(0, sp.size(), 2):
			var a0 := clampf(sp[k], 0.0, r)
			var a1 := clampf(sp[k + 1], 0.0, r)
			# 两段可见之间的空档 = 阴影（坑底近侧、崖外……）
			if a0 > cur + 0.01:
				tri += _paint_gap(di, dj, cur, a0, verts, indices, colors, true)
			cur = maxf(cur, a1)
		# 射程之外一律不可见：涂到屏幕半径，镜头拉远时不会在黑幕边缘露出地形。
		if cur < radius - 0.01:
			tri += _paint_gap(di, dj, cur, radius, verts, indices, colors, true)
	if tri > 0:
		RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), indices, verts, colors)
	last_tri_count = tri
	last_draw_usec = Time.get_ticks_usec() - t0


## 画一条"两射线之间、距离 d0…d1 的不可见环带"。
func _paint_gap(di: Vector2, dj: Vector2, d0: float, d1: float,
		verts: PackedVector2Array, indices: PackedInt32Array,
		colors: PackedColorArray, want_edge: bool) -> int:
	# 内圈保留：贴着车的那一小圈不涂黑（自己车身伸出去的部分）。
	var da := maxf(d0, min_radius)
	if d1 - da < 0.01:
		return 0
	var pa: Vector2 = eye + di * da
	var pb: Vector2 = eye + dj * da
	var pc: Vector2 = eye + dj * d1
	var pd: Vector2 = eye + di * d1
	var tri := 0
	var touched := _holes_touching(pa, pb, pc, pd)
	if touched.is_empty():
		_add_quad(pa, pb, pc, pd, shade, verts, indices, colors)
		tri += 2
	else:
		# 与暴露洞相交：细分窄条 + 解析径向挖除，碎块单独提交（洞很少，代价可忽略）
		tri += _draw_strips(pa, pb, d1, touched)
	# 可见/不可见边界那条淡线：沿环带内缘画 1px。
	if want_edge and da > min_radius + 0.1:
		var mid := (pa + pb) * 0.5
		var skip := false
		for h in holes:
			if mid.distance_to(h["pos"]) < float(h["radius"]):
				skip = true
				break
		var spanv: Vector2 = pb - pa
		if not skip and spanv.length_squared() > 0.0004:
			var nrm: Vector2 = spanv.normalized().orthogonal() * 0.5
			_add_quad(pa - nrm, pb - nrm, pb + nrm, pa + nrm, edge, verts, indices, colors)
			tri += 2
	return tri


## 把一个四边形拼进共享三角形数组（内边 a-b、外边 d-c 的环形四边形）。
static func _add_quad(a: Vector2, b: Vector2, c: Vector2, d: Vector2, col: Color,
		verts: PackedVector2Array, indices: PackedInt32Array,
		colors: PackedColorArray) -> void:
	var base := verts.size()
	verts.append(a)
	verts.append(b)
	verts.append(c)
	verts.append(d)
	for _k in 4:
		colors.append(col)
	indices.append(base)
	indices.append(base + 1)
	indices.append(base + 2)
	indices.append(base)
	indices.append(base + 2)
	indices.append(base + 3)


## 黑幕四边形（内边 a-b、外弧端点 c-d）与哪些暴露洞相交。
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
## `outer` = 四边形外缘到眼的距离（普通阴影带可能在中途，不一定是 radius）。
func _draw_strips(a: Vector2, b: Vector2, outer: float, touched: Array) -> int:
	var tri := 0
	var ang_a := (a - eye).angle()
	var span := angle_difference(ang_a, (b - eye).angle())
	var steps := maxi(int(ceil(absf(span) / HOLE_STRIP)), 1)
	var prev_in := a
	var prev_dir := (a - eye).normalized()
	for k in range(1, steps + 1):
		var ang := ang_a + span * float(k) / float(steps)
		var dir := Vector2.from_angle(ang)
		var in_pt := a
		var chord := b - a
		var den := dir.cross(chord)
		if absf(den) > 1e-9:
			var s := (a - eye).cross(chord) / den
			if s > 0.0:
				in_pt = eye + dir * s
		var cur_in := in_pt
		# 距离一律从眼睛量（世界坐标点的 length 是到原点的距离，眼睛不在原点时会错）。
		var segs: Array = [[cur_in.distance_to(eye), outer]]
		for h in touched:
			var m: Vector2 = h["pos"] - eye
			var r: float = float(h["radius"])
			var pm := dir.dot(m)
			var disc := pm * pm - m.length_squared() + r * r
			if disc <= 0.0:
				continue
			var sq := sqrt(disc)
			var tn := maxf(pm - sq, cur_in.distance_to(eye))
			var tf := minf(pm + sq, outer)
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
