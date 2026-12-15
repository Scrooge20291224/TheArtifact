extends Node2D

## 真黑幕（DESIGN §19）：把"看不见"的地方整块涂黑，边界就是 `Perception` 算出的可见多边形。
##
## 画法：多边形是星形的（顶点按角度围绕眼睛排序），所以只要把每一对相邻顶点
## 沿径向拉到远处，得到一圈四边形——它们的并集正好是"多边形之外"的全部区域。
## 不需要对多边形做布尔运算，也不需要逐像素遮罩。
##
## 眼睛周围留一圈 `min_radius` 不被涂黑：自己车身上挂的模块会伸出可见多边形之外，
## 不留这一圈的话，自己的车会被切掉一半。

## false = 这一关不做视野限制（全图可见）。
var enabled := true
## 可见多边形（世界坐标，顶点按角度升序）。
var poly := PackedVector2Array()
## 眼睛位置（世界坐标）。
var eye := Vector2.ZERO
## 视野半径 / 内圈保留半径
var radius := 1600.0
var min_radius := 58.0
## 黑幕颜色与边缘宽度
## **必须不透明**：半透明整屏填充要让 GPU 先读一次目标像素再混合，
## 在填充率吃紧的机器上这一读就是纯亏；0.97 和 1.0 肉眼分不出来（下面那层本来就要全黑）。
var shade := Color(0.02, 0.02, 0.03, 1.0)
var edge := Color(0.10, 0.12, 0.16, 0.85)

## 性能诊断（临时）：上一次 _draw 的耗时与三角形数，交给 game 汇总打印。
var last_draw_usec := 0
var last_tri_count := 0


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
