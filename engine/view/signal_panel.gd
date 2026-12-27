extends CanvasLayer

## 装配体信号面板（从 v0.0.6 移植，v0.0.5 view 层）。
## 右下角两块：左列是输入口，显示"这一路现在从哪儿拿输入"；右列是输出口，只列口，
## 不管连给了谁——输出是扇出的，运行时不记录去向（那只是后台日志，不是机制）。
## 面板只读：不提供连线，也不参与物理。

## 视图模型（NETPLAY L5）：面板只读这一份**纯数据**，不认刚体也不认模块对象。
## 单机时由 ViewBuilder 每帧填；联机时由下行快照填，面板一行不改。
## 它提供 `signal_inputs` / `signal_outputs` / `signal_module_total` / `signal_body_total`。
var view = null

## 写路径（改接线）走两个回调，面板只负责"用户点了什么"：
##   on_signal_options.call(uid, port) -> [{label, uid, semantic}]
##   on_signal_apply.call(uid, port, src_uid, semantic)      src_uid = -1 表示恢复默认
## 单机时它们直接落到引擎；联机时它们变成一条命令上传。
var on_signal_options = null
var on_signal_apply = null
## 模块开关（§25.18）：on_module_enable.call(uid, enabled)
## 关掉 = 这块模块不再响应任何输入口（停车/熄火）。它是**玩家的显式动作**，
## 所以引擎那边只存"关着"这个事实，不替玩家判断"该不该听"。
var on_module_enable = null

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
	if view == null or int(view.signal_body_total) == 0:
		_title.text = "装配体信号（无）"
		_sig = ""
		_clear()
		return
	var ins: Array = view.signal_inputs
	var outs: Array = view.signal_outputs
	# 签名里带上"每一路现在听谁的 + 状态"：改了接线，来源文案就变了，面板必然重画。
	var sig := "%d/%d/%d|" % [ins.size(), outs.size(), int(view.signal_module_total)]
	for e in ins:
		sig += "%d:%s=%s/%s/%d;" % [e["uid"], e["port"], e["source"], e["state"],
			int(bool(e.get("enabled", true)))]
	# 无信号模块的开关状态也进签名：点 ⏻ 后面板必须重画。
	for e in view.signal_modules:
		if not bool(e.get("has_input", false)):
			sig += "m%d=%d;" % [int(e["uid"]), int(bool(e.get("enabled", true)))]
	if sig == _sig:
		return
	_sig = sig

	_title.text = "装配体信号    %d 模块 / %d 体" % [
		int(view.signal_module_total), int(view.signal_body_total)
	]
	_clear()

	_in_head.text = "输入 (%d)    点一行改来源 · ⏻ 关模块" % ins.size()
	for e in ins:
		_in_box.add_child(_in_row(e))
	# 无信号模块（2026-12-27 用户口径）：带输入槽的排上面，无输入的常开件
	# （干扰机之类）列在下面、也能关——关掉 = 整块模块停摆（引擎 is_active 闸）。
	var plain: Array = []
	for e in view.signal_modules:
		if not bool(e.get("has_input", false)):
			plain.append(e)
	if not plain.is_empty():
		var head2 := Label.new()
		head2.text = "无信号模块 (%d)    ⏻ 关常开件" % plain.size()
		head2.add_theme_font_size_override("font_size", 12)
		head2.modulate = Color(0.85, 0.78, 0.6)
		_in_box.add_child(head2)
		for e in plain:
			_in_box.add_child(_plain_row(e))

	_out_head.text = "输出 (%d)" % outs.size()
	for e in outs:
		_out_box.add_child(_line("%s·%s  (%s)" % [
			_short(e["module_id"]), String(e["port"]), String(e["shape"])
		], Color(0.95, 0.85, 0.70)))


func _short(id: String) -> String:
	return id.substr(0, 10)


func _state_color(state: String) -> Color:
	match state:
		"override":
			return Color(1.0, 0.86, 0.45)
		"broken":
			return Color(1.0, 0.55, 0.45)
		"off":
			return Color(0.55, 0.55, 0.60)
	return Color(0.80, 0.90, 1.0)


## 输入槽一行 = **模块开关** + **这一路听谁的**。
## 两件事分开成两个控件：开关是"这块模块还听不听信号"，来源是"听谁的"；
## 合成一个点击面会让玩家分不清自己刚才是关模块还是改了接线。
func _in_row(e: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var on := bool(e.get("enabled", true))
	var sw := Button.new()
	sw.text = "⏻" if on else "⨂"
	sw.tooltip_text = "关掉这块模块的全部输入（停车/熄火）" if on else "唤醒这块模块"
	sw.flat = true
	sw.add_theme_font_size_override("font_size", 12)
	sw.modulate = Color(0.75, 0.95, 0.75) if on else Color(1.0, 0.55, 0.45)
	sw.pressed.connect(_on_module_toggle.bind(int(e["uid"]), not on))
	row.add_child(sw)
	var btn := _src_button(e)
	btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(btn)
	return row


## 无输入模块一行 = 开关 + 名字。它不读任何输入口，开关直接停摆整块模块
## （干扰机停止干扰与烧油；结构量不受影响，仍导电、仍能被夺）。
func _plain_row(e: Dictionary) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	var on := bool(e.get("enabled", true))
	var sw := Button.new()
	sw.text = "⏻" if on else "⨂"
	sw.tooltip_text = "停摆这块常开模块（不出力/不干扰）" if on else "唤醒这块模块"
	sw.flat = true
	sw.add_theme_font_size_override("font_size", 12)
	sw.modulate = Color(0.75, 0.95, 0.75) if on else Color(1.0, 0.55, 0.45)
	sw.pressed.connect(_on_module_toggle.bind(int(e["uid"]), not on))
	row.add_child(sw)
	var lb := Label.new()
	lb.text = "%s·常开" % _short(String(e["module_id"]))
	lb.add_theme_font_size_override("font_size", 11)
	lb.modulate = Color(0.80, 0.90, 1.0) if on else Color(0.55, 0.55, 0.60)
	row.add_child(lb)
	return row


func _on_module_toggle(uid: int, enable: bool) -> void:
	if on_module_enable != null:
		on_module_enable.call(uid, enable)
	_sig = ""
	refresh()


## 输入槽一行：可点击，点了弹出来源选择。
## 第二列显示的就是"这一路现在听谁的"，所以点击点在这一行上。
func _src_button(e: Dictionary) -> Button:
	var b := Button.new()
	b.text = "%s·%s  ←  %s" % [_short(e["module_id"]), String(e["port"]), e["source"]]
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.flat = true
	b.add_theme_font_size_override("font_size", 11)
	# 模块被关掉时整行压灰：不是"来源断了"，是"这块模块不听信号"
	b.modulate = _state_color(String(e["state"])) if bool(e.get("enabled", true)) \
		else Color(0.55, 0.55, 0.60)
	b.set_meta("uid", e["uid"])
	b.set_meta("port", e["port"])
	b.set_meta("default_label", e["default_label"])
	b.pressed.connect(_open_picker.bind(b))
	return b


func _open_picker(btn: Button) -> void:
	var uid := int(btn.get_meta("uid"))
	var port := String(btn.get_meta("port"))
	# 候选跨**整棵逻辑树**：源可以在别的刚体上（无线配对 / 夺取边建立的链路天然跨刚体）。
	# 这份候选是"改接线"的写路径数据，点开时才向引擎要一次，不参与每帧视图。
	var opts: Array = []
	if on_signal_options != null:
		opts = on_signal_options.call(uid, port)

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
	menu.set_meta("uid", uid)
	menu.set_meta("port", port)
	menu.id_pressed.connect(_on_pick.bind(menu))
	menu.popup_hide.connect(menu.queue_free)
	var at := Vector2i(btn.global_position) + Vector2i(0, int(btn.size.y))
	menu.popup(Rect2i(at, Vector2i(260, 0)))


func _on_pick(id: int, menu: PopupMenu) -> void:
	if on_signal_apply == null:
		return
	var uid := int(menu.get_meta("uid"))
	var port := String(menu.get_meta("port"))
	var opts: Array = menu.get_meta("opts")
	if id == 0:
		on_signal_apply.call(uid, port, -1, "")
	elif id - 1 < opts.size():
		on_signal_apply.call(uid, port, int(opts[id - 1]["uid"]), String(opts[id - 1]["semantic"]))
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
