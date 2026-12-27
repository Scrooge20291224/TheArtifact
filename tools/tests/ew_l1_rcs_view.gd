extends Node2D

## EW L1 手测：RCS 形状曲线可视化器（形状系数烘焙算法验收）。
## 操作：1~5 切换外形，R 重扫，ESC 退出。
## 验收点（补充设计第 12 条 + L1 测试计划第 5 组）：
##   1. 平板（正方形）：曲线只在正对/背对两个方位出现尖峰（主瓣 ±10° 内回波）；
##   2. 三角：尖头朝向（+x）的方位显著低于底面朝向（180°）——同车异向，隐身造型；
##   3. 锯齿边：锯齿朝向一侧曲线整体塌陷，平背一侧仍有峰——散射把能量带走；
##   4. 平行边（菱形）：边缘对齐把回波集中到极窄方位，其余方位近零；
##   5. 曲线对称外形（正方形/菱形/正六边形）曲线轴对称。

const SCAN := preload("res://engine/sim/rules/rcs_scan.gd")

var _shapes: Dictionary = {}
var _curves: Dictionary = {}   # 名称 → PackedFloat32Array
var _order: Array = []
var _idx := 0


func _ready() -> void:
	_shapes = {
		"1 正方形（平板）": _square(),
		"2 三角（尖头朝右）": _triangle(),
		"3 锯齿边（右缘锯齿）": _sawtooth(),
		"4 平行边（菱形对齐）": _diamond(),
		"5 正六边形（对照）": _hexagon(),
	}
	_order = _shapes.keys()
	for name in _order:
		var poly: PackedVector2Array = _shapes[name]
		var c: PackedFloat32Array = SCAN.scan(poly)
		_curves[name] = c
		var mx := 0.0
		var mn := INF
		var mx_a := 0
		var mn_a := 0
		for i in c.size():
			if c[i] > mx:
				mx = c[i]
				mx_a = i
			if c[i] < mn:
				mn = c[i]
				mn_a = i
		print("[ew_l1_rcs] %s: 峰 %.0f @%d° 谷 %.0f @%d°" % [name, mx,
			mx_a * 5, mn, mn_a * 5])
	print("[ew_l1_rcs] 1~5 换外形，ESC 退出")


func _input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed:
		var k: InputEventKey = e
		if k.keycode >= KEY_1 and k.keycode <= KEY_5:
			_idx = clampi(int(k.keycode) - int(KEY_1), 0, _order.size() - 1)
		elif k.keycode == KEY_ESCAPE:
			# 从主菜单进来的手测探针：Esc 回主菜单（命令行直启时进菜单也成立）。
			get_tree().change_scene_to_file("res://game/scenes/main_menu.tscn")
			return
		else:
			return
		queue_redraw()


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var name: String = String(_order[_idx])
	var poly: PackedVector2Array = _shapes[name]
	var c: PackedFloat32Array = _curves[name]
	var org := Vector2(420.0, 340.0)

	var mx := 1.0
	for i in c.size():
		mx = maxf(mx, c[i])

	# 极坐标曲线：方位 i 的半径 ∝ 回波计数（形状系数的直观形状）
	var pts := PackedVector2Array()
	for i in c.size():
		var ang := TAU * float(i) / float(c.size())
		var r := 40.0 + 210.0 * (c[i] / mx)
		pts.append(org + Vector2(cos(ang), sin(ang)) * r)
	pts.append(pts[0])
	draw_polyline(pts, Color(0.95, 0.75, 0.35), 2.0)

	# 装配体轮廓叠在曲线中央（同尺度：多边形就是实际大小）
	if poly.size() >= 3:
		var pp := PackedVector2Array()
		for v in poly:
			pp.append(org + Vector2(v) * 0.9)
		draw_colored_polygon(pp, Color(0.35, 0.6, 0.45, 0.35))
		var ring := pp.duplicate()
		ring.append(pp[0])
		draw_polyline(ring, Color(0.55, 0.9, 0.65), 2.0)

	# 方位刻度：0° 在 +x（右），角度顺时针增（屏幕 y 向下）
	for deg in [0, 45, 90, 135, 180, 225, 270, 315]:
		var ang := deg_to_rad(float(deg))
		var a := org + Vector2(cos(ang), sin(ang)) * 262.0
		draw_string(font, a, "%d°" % deg, HORIZONTAL_ALIGNMENT_LEFT, -1, 14,
			Color(0.6, 0.65, 0.7))

	var lines := [
		"L1 RCS 曲线可视化   1~5 换外形   ESC 退出",
		"外形: %s" % name,
		"曲线半径 ∝ 该方位回波计数（0°=+x 即雷达从右侧照射）",
		"验收：三角尖头(0°)谷 ≪ 底面(180°)峰；锯齿侧塌陷；菱形回波窄而集中",
	]
	for i in lines.size():
		draw_string(font, Vector2(40.0, 40.0 + 24.0 * float(i)), lines[i],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 17, Color(0.88, 0.9, 0.84))


# ---- 外形构造（均在 ±200px 内，质心近原点）----

func _square() -> PackedVector2Array:
	return PackedVector2Array([
		Vector2(-100, -100), Vector2(100, -100), Vector2(100, 100), Vector2(-100, 100)])


func _triangle() -> PackedVector2Array:
	return PackedVector2Array([Vector2(200, 0), Vector2(-100, 120), Vector2(-100, -120)])


func _sawtooth() -> PackedVector2Array:
	# 左缘平背（180° 方向强反射），右缘锯齿（0° 方向散射走）
	var pts := PackedVector2Array()
	pts.append(Vector2(-100, -120))
	pts.append(Vector2(60, -120))
	var y := -120.0
	while y < 120.0:
		pts.append(Vector2(110, y + 30.0))
		pts.append(Vector2(60, y + 60.0))
		y += 60.0
	pts.append(Vector2(-100, 120))
	return pts


func _diamond() -> PackedVector2Array:
	# 边缘两两平行（边缘对齐），回波集中在 0°/180° 两条窄瓣
	return PackedVector2Array([Vector2(200, 0), Vector2(0, 70), Vector2(-200, 0), Vector2(0, -70)])


func _hexagon() -> PackedVector2Array:
	var pts := PackedVector2Array()
	for i in 6:
		var ang := TAU * float(i) / 6.0
		pts.append(Vector2(cos(ang), sin(ang)) * 110.0)
	return pts
