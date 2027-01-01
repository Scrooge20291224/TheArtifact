extends Node2D

## EW L0 手测：模块巡检器（数据层验收）。
## 操作：←/→ 翻模块，ESC 退出。
## 验收点（DESIGN_EW_SUPPLEMENT.md 实现层级分析 L0）：
##   1. JSON 冒烟：modules.json 里写了 EW 新键的模块，字段确实落进 ModuleDef；
##      没写新键的老模块保持默认值零改动（active_signal=0 / jam_power=0）；
##   2. 材质档：composite 条目的质量按密度 2.4 推，明显轻于 armor 同形模块；
##   3. 体积系数：面积 → clamp(1+0.5·log2(A/A0))，单模块履带车 ≈1.0。

const ModuleDefs := preload("res://game/prefabs/module_defs.gd")
const SF := preload("res://engine/sim/rules/signal_field.gd")

var _ids: Array = []
var _idx := 0


func _ready() -> void:
	_ids = ModuleDefs.ids()
	_ids.sort()
	print("[ew_l0] 模块 %d 条；←/→ 翻页，ESC 退出" % _ids.size())


func _input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed:
		var k: InputEventKey = e
		if k.keycode == KEY_LEFT:
			_idx = (_idx - 1 + _ids.size()) % _ids.size()
			queue_redraw()
		elif k.keycode == KEY_RIGHT:
			_idx = (_idx + 1) % _ids.size()
			queue_redraw()
		elif k.keycode == KEY_ESCAPE:
			# 从主菜单进来的手测探针：Esc 回主菜单（命令行直启时进菜单也成立）。
			get_tree().change_scene_to_file("res://game/scenes/main_menu.tscn")


func _draw() -> void:
	if _ids.is_empty():
		return
	var id: String = String(_ids[_idx])
	var d = ModuleDefs.get_module(id)
	if d == null:
		return
	var font := ThemeDB.fallback_font
	var org := Vector2(300.0, 420.0)
	var sc := 3.0

	# 模块轮廓（×3 放大，质心画点）
	if d.polygon.size() >= 3:
		var pts := PackedVector2Array()
		for v in d.polygon:
			pts.append(org + Vector2(v) * sc)
		draw_colored_polygon(pts, Color(0.35, 0.6, 0.45, 0.25))
		var ring := pts.duplicate()
		ring.append(pts[0])
		draw_polyline(ring, Color(0.55, 0.9, 0.65), 2.0)
		draw_circle(org, 4.0, Color(1.0, 0.9, 0.4))

	var area := SF.polygon_area(d.polygon)
	var vc := SF.volume_coef(area)
	var active_signal := ModuleAbility.param_value(d, "active_signal")
	var jam_power := ModuleAbility.param_value(d, "jam_power")
	var tx_power := ModuleAbility.param_value(d, "tx_power")
	var jam_resist := ModuleAbility.param_value(d, "jam_resist")
	var wireless_range := ModuleAbility.param_value(d, "wireless_range")
	var ew_hit: bool = active_signal != 0.0 or jam_power != 0.0 or tx_power != 1.0 \
		or jam_resist != 0.0
	var lines := [
		"L0 模块巡检器   %d / %d   ←/→ 翻页   ESC 退出" % [_idx + 1, _ids.size()],
		"id: %s" % id,
		"material: %s    mass: %.1f" % [d.material, d.mass],
		"polygon 顶点 %d    面积 %.0f px²    体积系数 %.2f" % [d.polygon.size(), area, vc],
		"",
		"---- EW 字段（L0 验收点，读自能力对象）----",
		"active_signal: %.2f   (0=静默 / 雷达开机>0 / 干扰机最强)" % active_signal,
		"tx_power: %.2f    wireless_range: %.0f" % [tx_power, wireless_range],
		"jam_power: %.2f    jam_resist: %.2f" % [jam_power, jam_resist],
		"",
		"EW 命中: %s" % ("★ 本条带 EW 字段" if ew_hit else "（默认值，未写新键）"),
	]
	for i in lines.size():
		draw_string(font, Vector2(40.0, 44.0 + 26.0 * float(i)), String(lines[i]),
			HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Color(0.88, 0.9, 0.84))
