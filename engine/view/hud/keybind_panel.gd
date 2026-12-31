extends CanvasLayer

## 模块键位面板（B 键开关）：**唯一的按键说明书**（2026-12-31 用户定案）。
## 装了什么模块、有什么动作，这里就列什么条目、写什么说明——
## 不再维护写死在 HUD 左上角的按键表（会漏、挡视线、跟别的东西抢位置）。
## 点击「改键」进入监听态，下一个按键写进 `user://keybinds.json`（按模块 id）。
##
## 口径（2026-12-27 自定义键位落地 + 2026-12-31 面板扩容）：
##   - 通用操作（左键开火 / X 对空 / 驾驶键…）由 arena_view 按**车况**动态给行：
##     车上没武器就不列开火、没横移推进器就不列 Q/E——"装了哪些就有哪些"；
##   - 出厂默认键在能力里（Boost=R / Hover=T / 对空切换=X），面板只读显示 + 说明列；
##   - 玩家覆盖按**模块 id**全局生效——同一张图纸造出的车手感一致；
##   - 清除覆盖（按钮「默认」）= 回出厂键；
##   - 元级按键（Esc/B/F3/F9）刻意不可改（改丢就没救了），只读列出。
##
## 只读玩家车：`assembly_provider.call()` 返回玩家装配体（可能为 null）。

const KeybindsScript = preload("res://engine/sim/input/keybinds.gd")

const C_BG := Color(0.08, 0.09, 0.12, 0.92)
const C_TEXT := Color(0.9, 0.9, 0.92)
const C_DIM := Color(0.62, 0.64, 0.68)
const C_ACCENT := Color(0.55, 0.85, 1.0)

## 外部注入：返回玩家装配体（arena_view 提供）。
var assembly_provider = null
## 外部注入：返回通用操作行 [{"key": "左键", "desc": "开火"}, …]（按车况动态）。
var general_rows_provider = null

var _panel: PanelContainer
var _rows: VBoxContainer
var _hint: Label
## 改键监听态：正在等下一个按键的条目（module id）
var _capturing := ""


func _ready() -> void:
	_panel = PanelContainer.new()
	var bg := StyleBoxFlat.new()
	bg.bg_color = C_BG
	bg.set_corner_radius_all(6)
	bg.content_margin_left = 10.0
	bg.content_margin_right = 10.0
	bg.content_margin_top = 6.0
	bg.content_margin_bottom = 8.0
	_panel.add_theme_stylebox_override("panel", bg)
	_panel.visible = false
	# 摆位（2026-12-27 用户报「叠在一起看不清」）：左上=常驻帮助、右上=地形探针、
	# 左中=油门台、左下=HUD、右下=信号面板——唯一空的锚点是顶部居中。
	# grow 双向让面板按内容变宽时保持居中。
	_panel.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_panel.grow_vertical = Control.GROW_DIRECTION_END
	_panel.offset_top = 14.0
	add_child(_panel)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 3)
	_panel.add_child(box)

	var title := Label.new()
	title.text = "键位设置（B 收起）· 覆盖键全局按模块/动作 id 生效"
	title.add_theme_font_size_override("font_size", 14)
	title.add_theme_color_override("font_color", C_ACCENT)
	box.add_child(title)

	_rows = VBoxContainer.new()
	_rows.add_theme_constant_override("separation", 2)
	box.add_child(_rows)

	_hint = Label.new()
	_hint.add_theme_font_size_override("font_size", 12)
	_hint.add_theme_color_override("font_color", C_DIM)
	box.add_child(_hint)


func toggle() -> void:
	_panel.visible = not _panel.visible
	if _panel.visible:
		_capturing = ""
		_refresh()


## 刷新时机（2026-12-27 用户报「改键按不下去」）：只在这一刻手动调——
## 开面板 / 改键完成 / 点默认。**不能**学 signal_panel 每帧轮询重建：
## 行每帧 queue_free 重建，按钮只活一帧，鼠标按下抬起跨两帧，
## clicked 永远落不到同一个按钮上（这正是"按不下去"的真凶）。
## 面板数据是纯静态快照（键位只在改键时变化），无需轮询。


## 收起状态下按键不监听；展开且在改键态时把下一个按键写进覆盖表。
func _input(event: InputEvent) -> void:
	if not _panel.visible:
		return
	if not (event is InputEventKey) or not (event as InputEventKey).pressed:
		return
	var k := event as InputEventKey
	if k.echo:
		return
	var key: int = k.keycode if k.keycode != 0 else k.physical_keycode
	if _capturing != "":
		if key == KEY_ESCAPE:
			_capturing = ""
		else:
			KeybindsScript.set_key(_capturing, key)
			_capturing = ""
		_refresh()
		get_viewport().set_input_as_handled()


func _refresh() -> void:
	for c in _rows.get_children():
		c.queue_free()
	# 段一：通用操作（arena_view 按**车况**给行：装了什么才列什么，只读）
	var general: Array = []
	if general_rows_provider != null:
		general = general_rows_provider.call()
	if not general.is_empty():
		_section("通用操作（按车上的模块生成）")
		for r in general:
			_rows.add_child(_make_info_row(String(r.get("key", "")),
				String(r.get("desc", ""))))
	# 段二：游戏动作（Keybinds.action_list()，arena 启动时登记，可改键）
	var actions: Array = KeybindsScript.action_list()
	if not actions.is_empty():
		_section("游戏动作")
		for a in actions:
			_rows.add_child(_make_row(String(a["label"]), String(a["id"]),
				int(a["current_key"]), int(a["default_key"])))
	# 段三：模块能力（主动能力 listens_key != 0 自动进来，无需逐个配置；
	# 说明列来自 ability.key_desc()——键位面板是唯一的按键说明书）
	var items: Array = []
	if assembly_provider != null:
		var a2 = assembly_provider.call()
		if a2 != null and is_instance_valid(a2):
			items = a2.triggerable_abilities()
	if not items.is_empty():
		_section("模块能力")
		for e in items:
			var desc: String = e["ability"].key_desc()
			var name_text := String(e["module"].def.id).trim_prefix("core:")
			if not desc.is_empty():
				name_text += " · %s" % desc
			_rows.add_child(_make_row(
				name_text,
				String(e["module"].def.id),
				int(e["current_key"]), int(e["default_key"])))
	# 段四：元级按键（刻意不可改：改丢就没救了），只读列出
	_section("元级按键（不可改）")
	_rows.add_child(_make_info_row("Esc", "返回菜单"))
	_rows.add_child(_make_info_row("B", "本键位面板 开/关"))
	_rows.add_child(_make_info_row("F3", "黑幕 开/关（调试）"))
	_rows.add_child(_make_info_row("F9", "地形探针 开/关（调试）"))
	if general.is_empty() and actions.is_empty() and items.is_empty():
		var lbl := Label.new()
		lbl.text = "这台车没有任何监听键盘的能力（推进/射击走鼠标与油门）"
		lbl.add_theme_font_size_override("font_size", 13)
		lbl.add_theme_color_override("font_color", C_DIM)
		_rows.add_child(lbl)
	_hint.text = "点「改键」后按任意键完成绑定；按 Esc 取消" if _capturing == "" \
		else "正在改键：%s —— 按下一个键…" % String(_capturing).trim_prefix("core:")


func _section(title: String) -> void:
	var l := Label.new()
	l.text = title
	l.add_theme_font_size_override("font_size", 12)
	l.add_theme_color_override("font_color", C_DIM)
	_rows.add_child(l)


## 只读行（通用操作 / 元级按键）：键位 + 干什么。没有改键按钮——
## 这些键要么走输入通道（驾驶），要么是刻意硬编码的元级键。
func _make_info_row(key_text: String, desc: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var key_l := Label.new()
	key_l.text = key_text
	key_l.custom_minimum_size = Vector2(130.0, 0.0)
	key_l.add_theme_font_size_override("font_size", 13)
	key_l.add_theme_color_override("font_color", C_ACCENT)
	row.add_child(key_l)
	var desc_l := Label.new()
	desc_l.text = desc
	desc_l.add_theme_font_size_override("font_size", 13)
	desc_l.add_theme_color_override("font_color", C_TEXT)
	row.add_child(desc_l)
	return row


## 统一行构造：name_text 显示名、bind_id 改键写覆盖表用的 id、
## 当前键/默认键（default_key 仅在有覆盖时展示）。
func _make_row(name_text: String, bind_id: String,
		current_key: int, default_key: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)

	var name_l := Label.new()
	name_l.text = name_text
	name_l.custom_minimum_size = Vector2(120.0, 0.0)
	name_l.add_theme_font_size_override("font_size", 13)
	name_l.add_theme_color_override("font_color", C_TEXT)
	row.add_child(name_l)

	var key_l := Label.new()
	var overridden: bool = KeybindsScript.is_overridden(bind_id)
	key_l.text = ("*" if overridden else "") \
		+ KeybindsScript.key_label(current_key) \
		+ ("（默认 %s）" % KeybindsScript.key_label(default_key) if overridden else "")
	key_l.custom_minimum_size = Vector2(130.0, 0.0)
	key_l.add_theme_font_size_override("font_size", 13)
	key_l.add_theme_color_override("font_color",
		C_ACCENT if overridden else C_DIM)
	row.add_child(key_l)

	var btn := Button.new()
	btn.text = "改键"
	btn.add_theme_font_size_override("font_size", 12)
	btn.pressed.connect(func() -> void:
		_capturing = bind_id
		_refresh())
	row.add_child(btn)

	if overridden:
		var reset := Button.new()
		reset.text = "默认"
		reset.add_theme_font_size_override("font_size", 12)
		reset.pressed.connect(func() -> void:
			KeybindsScript.set_key(bind_id, 0)
			if _capturing == bind_id:
				_capturing = ""
			_refresh())
		row.add_child(reset)
	return row
