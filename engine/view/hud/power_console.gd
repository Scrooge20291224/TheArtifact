class_name PowerConsole
extends CanvasLayer

## 出力控制台（DESIGN §17，左侧常驻）。
## 一个总控 + 一排分模块限幅（可折叠）。滑条只改**推力乘数**，
## 不参与输入解析：所以转向、差速、步态的通道形状全部保持原样，
## 拧滑条得到的是"同样的动作、更小的出力"，不是另一套手感。
##
## 面板只读视图模型（NETPLAY L5）；拖滑条走两个回调，不直接写刚体。
## 燃料的扣减完全在物理侧（AssemblyBody._burn_fuel），这里只读不写。

## 视图模型：`has_vehicle / has_fuel / fuel_ratio / fuel_left / output_scale / modules`
## （modules 每项 {uid, id, thrusters, output}）
var view = null

## 写路径：面板只管"滑条被拖到多少"，落到哪儿由引擎（单机）或命令通道（联机）决定。
var on_output_scale = null
var on_module_output = null

var _panel: PanelContainer
var _fuel_bar: ProgressBar
var _fuel_text: Label
var _master_row: HBoxContainer
var _master_slider: HSlider
var _master_text: Label
var _toggle: Button
var _detail: VBoxContainer
var _detail_box: VBoxContainer
## 上次列出的模块 uid 序列。变了才重建分模块滑条，避免每帧重建控件。
var _sig := ""
var _tick := 0.0


func _ready() -> void:
	layer = 10
	_panel = PanelContainer.new()
	_panel.set_anchors_preset(Control.PRESET_CENTER_LEFT)
	_panel.offset_left = 12.0
	_panel.offset_top = -168.0
	_panel.offset_right = 248.0
	_panel.offset_bottom = 168.0
	add_child(_panel)

	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 10)
	_panel.add_child(margin)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	margin.add_child(col)

	var title := Label.new()
	title.text = "出力控制"
	title.add_theme_font_size_override("font_size", 14)
	col.add_child(title)

	_fuel_text = Label.new()
	_fuel_text.add_theme_font_size_override("font_size", 12)
	col.add_child(_fuel_text)
	_fuel_bar = ProgressBar.new()
	_fuel_bar.min_value = 0.0
	_fuel_bar.max_value = 1.0
	_fuel_bar.step = 0.001
	_fuel_bar.show_percentage = false
	_fuel_bar.custom_minimum_size = Vector2(0.0, 12.0)
	col.add_child(_fuel_bar)

	_master_row = HBoxContainer.new()
	_master_row.add_theme_constant_override("separation", 6)
	col.add_child(_master_row)
	_master_text = Label.new()
	_master_text.custom_minimum_size = Vector2(96.0, 0.0)
	_master_text.add_theme_font_size_override("font_size", 12)
	_master_row.add_child(_master_text)
	_master_slider = HSlider.new()
	_master_slider.min_value = 0.0
	# 只在 0–100% 里限幅：更大的功率靠推进器额定推力，不靠乘数放大。
	_master_slider.max_value = 1.0
	_master_slider.step = 0.01
	_master_slider.value = 1.0
	_master_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_master_slider.custom_minimum_size = Vector2(0.0, 16.0)
	_master_slider.value_changed.connect(_on_master)
	_master_row.add_child(_master_slider)

	_toggle = Button.new()
	_toggle.text = "分模块 ▸"
	_toggle.alignment = HORIZONTAL_ALIGNMENT_LEFT
	_toggle.add_theme_font_size_override("font_size", 12)
	_toggle.pressed.connect(_on_toggle)
	col.add_child(_toggle)

	_detail = VBoxContainer.new()
	_detail.add_theme_constant_override("separation", 2)
	_detail.visible = false
	col.add_child(_detail)
	_detail_box = VBoxContainer.new()
	_detail_box.add_theme_constant_override("separation", 2)
	_detail.add_child(_detail_box)

	_refresh_fuel()


func _process(delta: float) -> void:
	_tick += delta
	if _tick < 0.15:
		return
	_tick = 0.0
	_refresh_fuel()
	if _detail.visible:
		_rebuild_if_changed()


func _on_toggle() -> void:
	_detail.visible = not _detail.visible
	_toggle.text = "分模块 ▾" if _detail.visible else "分模块 ▸"
	if _detail.visible:
		_sig = ""
		_rebuild_if_changed()


func _on_master(v: float) -> void:
	_master_text.text = "总出力 %d%%" % int(round(v * 100.0))
	if on_output_scale != null:
		on_output_scale.call(v)


func _refresh_fuel() -> void:
	if view == null or not view.has_vehicle:
		_fuel_text.text = "燃料 --"
		_fuel_bar.value = 0.0
		return
	if not view.has_fuel:
		_fuel_text.text = "无油箱（不限燃料）"
		_fuel_text.modulate = Color(0.72, 0.76, 0.82)
		_fuel_bar.value = 0.0
		return
	var ratio: float = view.fuel_ratio
	var left: float = view.fuel_left
	_fuel_bar.value = ratio
	if left <= 0.0:
		_fuel_text.text = "燃料 0% · 断油"
		_fuel_text.modulate = Color(1.0, 0.42, 0.36)
	else:
		_fuel_text.text = "燃料 %d%% · 剩 %.1f s（满推）" % [int(round(ratio * 100.0)), left]
		_fuel_text.modulate = Color(1.0, 0.86, 0.45) if ratio < 0.25 else Color(0.86, 0.90, 0.95)
	# 总控显示跟随实际值（阶段切换/重开可能重建了刚体）
	if absf(view.output_scale - _master_slider.value) > 0.001:
		_master_slider.set_value_no_signal(view.output_scale)
	var pct := int(round(view.output_scale * 100.0))
	_master_text.text = "总出力 %d%%" % pct


## 分模块列表（2026-12-27 用户口径）：**只要消耗了油就必出现**——
## 带推进器的（限推力）+ 耗油的常开件如干扰机（限干扰功率，滑条同时降它的油耗）。
## 没有推力、也不烧油的模块列进来只会误导，仍然不列。
func _thruster_rows() -> Array:
	var out: Array = []
	if view == null or not view.has_vehicle:
		return out
	for m in view.modules:
		if bool(m.get("thrusters", false)) or bool(m.get("burns_fuel", false)):
			out.append(m)
	return out


func _rebuild_if_changed() -> void:
	var mods := _thruster_rows()
	var sig := ""
	for m in mods:
		sig += "%d," % int(m["uid"])
	if sig == _sig:
		return
	_sig = sig
	for c in _detail_box.get_children():
		c.queue_free()
	if mods.is_empty():
		var l := Label.new()
		l.text = "（没有推进器/耗油模块）"
		l.add_theme_font_size_override("font_size", 11)
		l.modulate = Color(0.6, 0.62, 0.68)
		_detail_box.add_child(l)
		return
	for m in mods:
		_detail_box.add_child(_module_row(m))


func _module_row(m: Dictionary) -> Control:
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 1)

	var head := Label.new()
	head.add_theme_font_size_override("font_size", 11)
	head.modulate = Color(0.78, 0.86, 0.96)
	col.add_child(head)

	var slider := HSlider.new()
	slider.min_value = 0.0
	slider.max_value = 1.0
	slider.step = 0.01
	slider.value = clampf(float(m["output"]), 0.0, 1.0)
	slider.custom_minimum_size = Vector2(0.0, 14.0)
	col.add_child(slider)

	var uid := int(m["uid"])
	var label := func(v: float) -> void:
		head.text = "%s  %d%%" % [String(m["id"]), int(round(v * 100.0))]
	label.call(slider.value)
	slider.value_changed.connect(func(v: float) -> void:
		if on_module_output != null:
			on_module_output.call(uid, v)
		label.call(v)
	)
	return col
