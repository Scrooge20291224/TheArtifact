extends Node2D

## EW L1 手测：信号场剖面器（链路/噪声/误差圆三曲线 + 实时探针）。
## 操作：鼠标移动探针目标，J 切换干扰机开关，ESC 退出。
## 验收点（§28.3 + 冻结版裁决②）：
##   1. 质量随距离单调不增；干扰机开机时 d≈300 附近被压穿；
##   2. 延迟曲线：d=0 ≈ 0ms、半量程 ≈ 125ms、量程边缘 ≈ 450ms（对数凹形）；
##   3. 断链：quality < 0.05 → latency = -1（曲线画成红线触底）；
##   4. 误差圆 r ∝ 1/信噪比：远距连续变大，触顶 829px（半图面积）即失锁；
##   5. 干扰机开机 → 误差圆在它附近膨胀甚至失锁（噪声场对火控的压制可视化）。

const SF := preload("res://engine/sim/rules/signal_field.gd")

const TX := 1.0
const D0 := 620.0            # 默认 wireless_range
const JAM_POWER := 1.0
const JAM_D0 := 400.0
const JAM_D := 300.0         # 干扰机摆在轴上 d=300
const MAP_W := 2400.0
const MAP_H := 1800.0
const D_MAX := 1600.0

var _jam_on := true


func _process(_delta: float) -> void:
	queue_redraw()


func _input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed:
		var k: InputEventKey = e
		if k.keycode == KEY_J:
			_jam_on = not _jam_on
		elif k.keycode == KEY_ESCAPE:
			# 从主菜单进来的手测探针：Esc 回主菜单（命令行直启时进菜单也成立）。
			get_tree().change_scene_to_file("res://game/scenes/main_menu.tscn")


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var org := Vector2(70.0, 470.0)      # 雷达/发射机位置（屏幕坐标）
	var sx := 820.0 / D_MAX              # 世界 d → 屏幕 x
	var base := 470.0                    # 曲线基线
	var amp := 170.0                     # 曲线最大高度
	var r_max := SF.lost_radius(MAP_W * MAP_H)

	# ---- 三条剖面曲线：quality / latency / 误差圆 ----
	var pts_q := PackedVector2Array()
	var pts_l := PackedVector2Array()
	var pts_r := PackedVector2Array()
	var d := 0.0
	while d <= D_MAX:
		var x := org.x + d * sx
		var s := SF.signal_strength(TX, d, D0, 1.0)
		var j := _jam_total(d)
		var q := SF.quality(s, j)
		var lat := SF.latency(q)
		var e_eff := SF.detect_effect(s, d, 1.0) * (1.0 - minf(j, 1.0))
		var r := SF.error_radius(e_eff, MAP_W * MAP_H)
		pts_q.append(Vector2(x, base - q * amp))
		if lat >= 0.0:
			pts_l.append(Vector2(x, base - (lat / SF.LAT_MAX) * amp))
		pts_r.append(Vector2(x, base - (r / r_max) * amp))
		d += 4.0

	draw_polyline(pts_q, Color(0.45, 0.8, 0.5), 2.0)     # 绿：链路质量
	draw_polyline(pts_l, Color(0.45, 0.65, 0.95), 2.0)   # 蓝：上行延迟
	draw_polyline(pts_r, Color(0.95, 0.75, 0.35), 2.0)   # 黄：误差圆半径

	# 断链段：quality<0.05 的距离范围画红色底条
	d = 0.0
	var broken_start := -1.0
	while d <= D_MAX:
		var s := SF.signal_strength(TX, d, D0, 1.0)
		var q := SF.quality(s, _jam_total(d))
		if q < SF.BROKEN_QUALITY and broken_start < 0.0:
			broken_start = d
		elif q >= SF.BROKEN_QUALITY and broken_start >= 0.0:
			_draw_broken_band(org, sx, broken_start, d, base)
			broken_start = -1.0
		d += 4.0
	if broken_start >= 0.0:
		_draw_broken_band(org, sx, broken_start, D_MAX, base)

	# 轴与刻度
	draw_line(Vector2(org.x, base), Vector2(org.x + D_MAX * sx, base), Color(0.4, 0.42, 0.45), 1.0)
	for tick in range(0, int(D_MAX) + 1, 200):
		var x := org.x + float(tick) * sx
		draw_line(Vector2(x, base), Vector2(x, base - 6.0), Color(0.4, 0.42, 0.45), 1.0)
		draw_string(font, Vector2(x - 14.0, base + 18.0), "%d" % tick,
			HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.55, 0.58, 0.62))

	# 发射机与干扰机图标
	draw_circle(Vector2(org.x, base - 2.0), 6.0, Color(0.45, 0.65, 0.95))
	var jam_x := org.x + JAM_D * sx
	draw_circle(Vector2(jam_x, base - 2.0), 7.0,
		Color(0.95, 0.3, 0.3) if _jam_on else Color(0.4, 0.4, 0.45))
	draw_string(font, Vector2(jam_x - 30.0, base + 40.0), "干扰机(J)",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color(0.9, 0.5, 0.5))

	# ---- 鼠标实时探针 ----
	var mouse := get_global_mouse_position()
	var d_mouse := clampf((mouse.x - org.x) / sx, 0.0, D_MAX)
	var s := SF.signal_strength(TX, d_mouse, D0, 1.0)
	var j := _jam_total(d_mouse)
	var q := SF.quality(s, j)
	var lat := SF.latency(q)
	var e_eff := SF.detect_effect(s, d_mouse, 1.0) * (1.0 - minf(j, 1.0))
	var r := SF.error_radius(e_eff, MAP_W * MAP_H)
	var lost := SF.is_lost(r, MAP_W * MAP_H)
	# 误差圆按 0.35 屏幕比例画在探针上（真实 829px 画不下）
	draw_arc(mouse, maxf(r * 0.35, 4.0), 0.0, TAU, 48,
		Color(0.95, 0.75, 0.35, 0.9), 1.5)
	draw_circle(mouse, 3.0, Color(1.0, 1.0, 1.0))
	draw_line(Vector2(org.x, base - 2.0), mouse, Color(0.5, 0.55, 0.6, 0.5), 1.0)

	var lat_txt := "断链" if lat < 0.0 else "%.0fms" % lat
	var lines := [
		"L1 信号场剖面   鼠标=探针目标   J 切干扰（当前：%s）   ESC 退出" %
			("开" if _jam_on else "关"),
		"绿=链路质量(0..1)  蓝=上行延迟(0..500ms)  黄=误差圆半径(0..%.0fpx 失锁阈)" % r_max,
		"探针 d=%.0f  quality=%.2f  latency=%s  E_eff=%.4f  r=%.0fpx  %s" %
			[d_mouse, q, lat_txt, e_eff, r, "✗ 失锁（圆盖住半张地图）" if lost else "锁定"],
		"验收：半量程≈125ms；干扰机附近质量压穿+误差圆膨胀；远端黄线触顶=失锁",
	]
	for i in lines.size():
		draw_string(font, Vector2(40.0, 36.0 + 24.0 * float(i)), lines[i],
			HORIZONTAL_ALIGNMENT_LEFT, -1, 17, Color(0.88, 0.9, 0.84))


func _jam_total(d: float) -> float:
	if not _jam_on:
		return 0.0
	return SF.jam_noise([{"power": JAM_POWER, "dist": absf(d - JAM_D), "d0": JAM_D0}], 0.0)


func _draw_broken_band(org: Vector2, sx: float, d0: float, d1: float, base: float) -> void:
	draw_rect(Rect2(org.x + d0 * sx, base + 4.0, (d1 - d0) * sx, 6.0),
		Color(0.9, 0.25, 0.25, 0.8))
