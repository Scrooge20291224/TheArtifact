class_name SignalPanel
extends CanvasLayer

## 装配体信号面板（P1 只读）。
## 右下角两块：左列是输入口，显示"这一路现在从哪儿拿输入"；右列是输出口，只列口，
## 不管连给了谁——输出是扇出的，运行时不记录去向（那只是后台日志，不是机制）。
## 面板只读：不提供连线，也不参与物理。

## 被观察的**逻辑树**：每一项 `{body, modules}`——刚体 + 这棵树上属于它的那些模块。
## 不能只列"本刚体 + 无线配对"：电子战夺下来的模块还嵌在对方刚体里，
## 但写入者已经是我方核心，它就在这棵树上，必须列出来（同刚体的其他模块不能跟着列）。
var targets: Array = []

var _panel: PanelContainer
var _title: Label
var _arrow: Button
## 展开时才显示的部分（两列端口表）。收起后只剩标题条，右下角不挡视野。
var _body: HBoxContainer
var _in_head: Label
var _in_box: VBoxContainer
var _out_head: Label
var _out_box: VBoxContainer
## 上次渲染的签名，内容没变就不重建控件
var _sig := ""
var _tick := 0.0

## 收起状态。静态的：一局里手动展开过一次，重开关卡后仍然是展开的。
static var _collapsed := true


func _ready() -> void:
	layer = 10
	_panel = PanelContainer.new()
	_panel.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
	# 靠右下角长出来：宽高由内容决定，收起/展开时自动往左上收放，不用手算 offset。
	_panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	_panel.offset_left = -12.0
	_panel.offset_top = -12.0
	_panel.offset_right = -12.0
	_panel.offset_bottom = -12.0
	add_child(_panel)

	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 10)
	_panel.add_child(margin)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 4)
	margin.add_child(col)

	# 标题行：箭头 + 标题。整条都能点（按钮只管箭头，标题条留着标"这是信号面板"）。
	var head := HBoxContainer.new()
	head.add_theme_constant_override("separation", 4)
	col.add_child(head)

	_arrow = Button.new()
	_arrow.flat = true
	_arrow.focus_mode = Control.FOCUS_NONE
	_arrow.custom_minimum_size = Vector2(20.0, 20.0)
	_arrow.add_theme_font_size_override("font_size", 12)
	_arrow.tooltip_text = "收起 / 展开信号面板"
	_arrow.pressed.connect(_toggle)
	head.add_child(_arrow)

	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 13)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(_title)

	_body = HBoxContainer.new()
	_body.add_theme_constant_override("separation", 16)
	_body.size_flags_vertical = Control.SIZE_EXPAND_FILL
	col.add_child(_body)

	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", 2)
	left.custom_minimum_size = Vector2(200.0, 0.0)
	_body.add_child(left)
	_in_head = Label.new()
	_in_head.add_theme_font_size_override("font_size", 12)
	_in_head.modulate = Color(0.55, 0.85, 1.0)
	left.add_child(_in_head)
	_in_box = VBoxContainer.new()
	_in_box.add_theme_constant_override("separation", 1)
	left.add_child(_in_box)

	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 2)
	right.custom_minimum_size = Vector2(140.0, 0.0)
	_body.add_child(right)
	_out_head = Label.new()
	_out_head.add_theme_font_size_override("font_size", 12)
	_out_head.modulate = Color(1.0, 0.78, 0.45)
	right.add_child(_out_head)
	_out_box = VBoxContainer.new()
	_out_box.add_theme_constant_override("separation", 1)
	right.add_child(_out_box)

	_apply_collapsed()


func _toggle() -> void:
	_collapsed = not _collapsed
	_apply_collapsed()


## 收起时只留标题条（箭头 + "信号"），展开时把两列端口表放回来。
## 箭头方向 = 点下去会发生什么：▸ 收起态（点开）、▾ 展开态（点收）。
func _apply_collapsed() -> void:
	_body.visible = not _collapsed
	_arrow.text = "▸" if _collapsed else "▾"
	# 收起期间不重建控件，展开时靠清签名强制重画一次。
	_sig = ""
	refresh()


func _process(delta: float) -> void:
	_tick += delta
	if _tick < 0.2:
		return
	_tick = 0.0
	refresh()


func refresh() -> void:
	# 收起时不做任何统计与重建：右下角只有一个小条，等展开再说。
	if _collapsed:
		_title.text = "信号"
		return
	var live: Array = []
	for t in targets:
		if is_instance_valid(t["body"]):
			live.append(t)
	if live.is_empty():
		_title.text = "装配体信号（无）"
		_clear()
		return
	var reps: Array = []
	var sig := ""
	var in_total := 0
	var out_total := 0
	var mod_total := 0
	for t in live:
		var body = t["body"]
		var mods: Array = t["modules"]
		var rep: Dictionary = body.signal_report(mods)
		reps.append(rep)
		in_total += rep["inputs"].size()
		out_total += rep["outputs"].size()
		mod_total += mods.size()
		sig += "%d/%d/%d/%s|" % [
			rep["inputs"].size(), rep["outputs"].size(),
			mods.size(), str(body.controlled)
		]
	sig += _override_sig(live)
	if sig == _sig:
		return
	_sig = sig

	_title.text = "装配体信号    %d 模块 / %d 体" % [mod_total, live.size()]
	_clear()

	_in_head.text = "输入 (%d)    点一行改来源" % in_total
	for rep in reps:
		for e in rep["inputs"]:
			_in_box.add_child(_src_button(e))

	_out_head.text = "输出 (%d)" % out_total
	for rep in reps:
		for e in rep["outputs"]:
			_out_box.add_child(_line("%s·%s  (%s)" % [
				_short(e["module"]), String(e["port"]), String(e["shape"])
			], Color(0.95, 0.85, 0.70)))


func _short(m) -> String:
	var id := String(m.def.id)
	return id.substr(0, 10)


## 覆盖表签名：绑定变了面板要立刻重画，否则点完下拉框界面还是旧的。
func _override_sig(groups: Array) -> String:
	var s := ""
	for t in groups:
		var body = t["body"]
		for k in body.signal_overrides.keys():
			s += "%s=%s;" % [k, String(body.signal_overrides[k]["semantic"])]
	return s


func _state_color(state: StringName) -> Color:
	match state:
		&"override":
			return Color(1.0, 0.86, 0.45)
		&"broken":
			return Color(1.0, 0.55, 0.45)
		&"off":
			return Color(0.55, 0.55, 0.60)
	return Color(0.80, 0.90, 1.0)


## 输入槽一行：可点击，点了弹出来源选择。
## 第二列显示的就是"这一路现在听谁的"，所以点击点在这一行上。
func _src_button(e: Dictionary) -> Button:
	var b := Button.new()
	b.text = "%s·%s  ←  %s" % [_short(e["module"]), String(e["port"]), e["source"]]
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.flat = true
	b.add_theme_font_size_override("font_size", 11)
	b.modulate = _state_color(e["state"])
	b.set_meta("m", e["module"])
	b.set_meta("port", e["port"])
	b.set_meta("pdef", e["pdef"])
	b.set_meta("default_label", e["default_label"])
	b.pressed.connect(_open_picker.bind(b))
	return b


func _open_picker(btn: Button) -> void:
	var m = btn.get_meta("m")
	var pdef = btn.get_meta("pdef")
	if pdef == null or m == null or not is_instance_valid(m):
		return
	# 选项跨**整棵逻辑树**：源可以在别的刚体上（无线配对 / 夺取边建立的链路天然跨刚体），
	# 所以要把面板上所有刚体的候选合起来，而不是只看这块模块自己那一体。
	var opts: Array = []
	for t in targets:
		var b2 = t.get("body")
		if b2 == null or not is_instance_valid(b2):
			continue
		opts.append_array(b2.signal_source_options(m, pdef))

	var menu := PopupMenu.new()
	add_child(menu)
	menu.add_item("默认（%s）" % btn.get_meta("default_label"), 0)
	if opts.is_empty():
		menu.add_separator()
		menu.add_item("（没有同语义的输出可接）", 999)
		menu.set_item_disabled(menu.item_count - 1, true)
	for i in opts.size():
		menu.add_item("接管 ← %s" % opts[i]["label"], i + 1)
	menu.set_meta("opts", opts)
	menu.set_meta("m", m)
	menu.set_meta("port", btn.get_meta("port"))
	menu.id_pressed.connect(_on_pick.bind(menu))
	menu.popup_hide.connect(menu.queue_free)
	var at := Vector2i(btn.global_position) + Vector2i(0, int(btn.size.y))
	menu.popup(Rect2i(at, Vector2i(260, 0)))


func _on_pick(id: int, menu: PopupMenu) -> void:
	var m = menu.get_meta("m")
	var port = menu.get_meta("port")
	var opts: Array = menu.get_meta("opts")
	if m == null or not is_instance_valid(m):
		return
	var body = m.assembly
	if body == null:
		return
	if id == 0:
		body.set_signal_override(m, port, null, &"")
	elif id - 1 < opts.size():
		body.set_signal_override(m, port, opts[id - 1]["module"], opts[id - 1]["semantic"])
	_sig = ""
	refresh()


func _line(text: String, color: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 11)
	l.modulate = color
	return l


func _clear() -> void:
	for c in _in_box.get_children():
		c.queue_free()
	for c in _out_box.get_children():
		c.queue_free()
