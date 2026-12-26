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
## 黑幕颜色与边缘宽度
## **必须不透明**：半透明整屏填充要让 GPU 先读一次目标像素再混合，
## 在填充率吃紧的机器上这一读就是纯亏；0.97 和 1.0 肉眼分不出来（下面那层本来就要全黑）。
var shade := Color(0.02, 0.02, 0.03, 1.0)
var edge := Color(0.10, 0.12, 0.16, 0.85)

## 性能诊断：上一次 _draw 的耗时与三角形数。
var last_draw_usec := 0
var last_tri_count := 0


func _ready() -> void:
	z_index = DrawLayers.FOG


func _draw() -> void:
	if not enabled or dirs.size() < 2:
		return
	var t0 := Time.get_ticks_usec()
	var quads := build_shadow_quads(dirs, reach, spans, eye, radius, min_radius)
	# **一次性提交**：所有四边形拼进同一个三角形数组，只发一个绘制命令。
	var verts := PackedVector2Array()
	var indices := PackedInt32Array()
	var colors := PackedColorArray()
	var tri := 0
	for q in quads:
		_add_quad(q[0], q[1], q[2], q[3], shade, verts, indices, colors)
		tri += 2
		# 可见/不可见边界那条淡线：沿环带内缘画 1px（弦配对后内缘即遮挡边本身）。
		if (q[0] - eye).length() > min_radius + 0.1:
			var spanv: Vector2 = q[1] - q[0]
			if spanv.length_squared() > 0.0004:
				var nrm: Vector2 = spanv.normalized().orthogonal() * 0.5
				_add_quad(q[0] - nrm, q[1] - nrm, q[1] + nrm, q[0] + nrm, edge,
					verts, indices, colors)
				tri += 2
	if tri > 0:
		RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), indices, verts, colors)
	last_tri_count = tri
	last_draw_usec = Time.get_ticks_usec() - t0


## 把全部扇区的阴影四边形拼成一份（`_draw` 与测试工装共用，所见即所测）。
##
## 扇区 (i,j) 的阴影边界优先走**弦配对**：把两条射线各自的阴影区间按序配对，
## 四边形内缘/外缘连接两条射线**各自的**端点——两个端点落在同一条遮挡边
## （或 reach 衰减边界）上时，弦与边界重合，黑幕边界精确贴边。旧的等距弧扫
## 用前导射线一条射线的区间横扫整个扇区，在斜遮挡边上留下锯齿阶梯，掠射
## 顶点射线（区间全亮）引领的扇区还会把整块楔形漏亮（台面内侧的锯齿亮条）。
##
## 配对前提是两条射线"看到同一组遮挡物"（区间数相同且逐对相交）；不满足时
## 退回弧扫——保守、边界不超过半个扇区宽（顶点补射线已把这类扇区压到
## eps 级），待补的只有坡体内部折痕（路堤肩线）端点，量级一格以内。
static func build_shadow_quads(dirs: PackedVector2Array, reach: PackedFloat32Array,
		spans: Array, eye: Vector2, radius: float, min_radius: float) -> Array:
	var quads: Array = []
	var n := dirs.size()
	for i in n:
		var j := (i + 1) % n
		var di: Vector2 = dirs[i]
		var dj: Vector2 = dirs[j]
		var gi := _gaps(spans[i], reach[i], radius)
		var gj := _gaps(spans[j], reach[j], radius)
		if gi.size() == gj.size() and _pairs_overlap(gi, gj):
			for k in gi.size() / 2:
				_push_quad(quads, di, dj,
					gi[k * 2], gi[k * 2 + 1], gj[k * 2], gj[k * 2 + 1], eye, min_radius)
			continue
		# 回退：前导射线的阴影区间等距横扫（旧行为，保守）。
		for k in gi.size() / 2:
			_push_quad(quads, di, dj, gi[k * 2], gi[k * 2 + 1],
				gi[k * 2], gi[k * 2 + 1], eye, min_radius)
	return quads


## 射线的阴影区间 = [0, radius] 减去可见区间，扁平成对 [g0, g1, …]。
## 窄于 2px 的细缝丢弃：擦面判据（HEIGHT_EPS）在掠射边界会留下亚像素级
## 阴影缝——纯浮点噪声，画出来是闪烁的锯齿亮线，还会破坏扇区间的配对。
static func _gaps(sp: PackedFloat32Array, r: float, radius: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var cur := 0.0
	for k in range(0, sp.size(), 2):
		var a0 := clampf(sp[k], 0.0, r)
		var a1 := clampf(sp[k + 1], 0.0, r)
		if a0 > cur + 2.0:
			out.append(cur)
			out.append(a0)
		cur = maxf(cur, a1)
	if cur < radius - 2.0:
		out.append(cur)
		out.append(radius)
	return out


## 逐对区间是否相交（相交才可能是同一遮挡物的同一段阴影）。
static func _pairs_overlap(gi: PackedFloat32Array, gj: PackedFloat32Array) -> bool:
	for k in gi.size() / 2:
		if maxf(gi[k * 2], gj[k * 2]) - minf(gi[k * 2 + 1], gj[k * 2 + 1]) > 0.5:
			return false
	return true


## 一个阴影四边形：内缘 di·a0 → dj·b0（弦），外缘 di·a1 → dj·b1。
static func _push_quad(quads: Array, di: Vector2, dj: Vector2,
		a0: float, a1: float, b0: float, b1: float,
		eye: Vector2, min_radius: float) -> void:
	var ia := maxf(a0, min_radius)
	var ib := maxf(b0, min_radius)
	if a1 - ia < 0.01 and b1 - ib < 0.01:
		return
	quads.append(PackedVector2Array([
		eye + di * ia, eye + dj * ib, eye + dj * b1, eye + di * a1,
	]))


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
