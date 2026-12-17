extends Control

## 出击编队（DESIGN §26.12 P4 / §26.6 P4）：进战术关之前**选哪些载具出去**。
##
## 规则全在 `player_fleet.deploy_state()` / `deploy_plan()`，这里只做三件事：
##   1) 列出舰队里的载具，勾选要带的（默认全带上能带的）；
##   2) 实时显示编队检查结果——没有带核的就不许出击（无线载具不能单独出击）；
##   3) 「出击」把编队写进 `CampaignPlan.deploy_ids`（第一台 = 玩家主控车），再进关卡。
##
## 无核有无线的随队载具**不预先连接**：进关后玩家自己配对（§16 U）。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const StrategyMapScene := "res://game/scenes/strategy_map.tscn"
const ARENA := "res://game/scenes/arena.tscn"

const C_BG := Color(0.055, 0.063, 0.078)
const C_PANEL := Color(0.10, 0.11, 0.135, 0.96)
const C_TEXT := Color(0.90, 0.92, 0.96)
const C_DIM := Color(0.62, 0.66, 0.74)
const C_OK := Color(0.42, 0.86, 0.52)
const C_WARN := Color(1.0, 0.76, 0.42)
const C_BAD := Color(0.96, 0.48, 0.42)
const C_PICK := Color(0.42, 0.60, 0.95)

var _list: VBoxContainer
var _summary: Label
var _go: Button
var _title: Label
var _status: Label
var _picked := {}
var _btns := {}

var _side: PanelContainer
var _box: PanelContainer


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	_build_ui()
	_layout()
	get_viewport().size_changed.connect(_layout)
	_refresh()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_back()


# ---------------------------------------------------------------- 界面

func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = C_BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.z_index = -2
	add_child(bg)

	_title = _label(20)
	add_child(_title)

	var side := PanelContainer.new()
	side.add_theme_stylebox_override("panel", _panel_style())
	side.custom_minimum_size = Vector2(330.0, 0.0)
	add_child(side)
	_side = side
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	side.add_child(col)
	var head := _label(14)
	head.text = "带上哪几台"
	col.add_child(head)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(310.0, 420.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(scroll)
	_list = VBoxContainer.new()
	_list.custom_minimum_size = Vector2(302.0, 0.0)
	_list.add_theme_constant_override("separation", 4)
	scroll.add_child(_list)

	var box := PanelContainer.new()
	box.add_theme_stylebox_override("panel", _panel_style())
	box.custom_minimum_size = Vector2(340.0, 0.0)
	add_child(box)
	var pcol := VBoxContainer.new()
	pcol.add_theme_constant_override("separation", 8)
	box.add_child(pcol)
	var h2 := _label(14)
	h2.text = "编队"
	pcol.add_child(h2)
	_summary = _label(13)
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary.custom_minimum_size = Vector2(316.0, 0.0)
	pcol.add_child(_summary)
	_go = Button.new()
	_go.text = "出击"
	_go.custom_minimum_size = Vector2(316.0, 36.0)
	_go.pressed.connect(_launch)
	pcol.add_child(_go)
	var back := Button.new()
	back.text = "返回战略地图"
	back.custom_minimum_size = Vector2(316.0, 32.0)
	back.pressed.connect(_back)
	pcol.add_child(back)
	_box = box

	_status = _label(13)
	_status.modulate = Color(1.0, 0.86, 0.62)
	add_child(_status)
	_status.text = "勾选要带的载具 · 至少一台带核心 · 无线载具只能随队 · Esc 返回"


func _label(font_size: int) -> Label:
	var l := Label.new()
	l.add_theme_font_size_override("font_size", font_size)
	l.add_theme_color_override("font_color", C_TEXT)
	return l


func _panel_style() -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = C_PANEL
	sb.corner_radius_top_left = 6
	sb.corner_radius_top_right = 6
	sb.corner_radius_bottom_left = 6
	sb.corner_radius_bottom_right = 6
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb


func _layout() -> void:
	var vp := get_viewport_rect().size
	_title.position = Vector2(18.0, 12.0)
	if _side != null:
		_side.position = Vector2(18.0, 52.0)
	if _box != null:
		_box.position = Vector2(vp.x - 372.0, 52.0)
	_status.position = Vector2(18.0, vp.y - 30.0)


# ---------------------------------------------------------------- 数据 → 界面

func _refresh() -> void:
	_btns = {}
	for c in _list.get_children():
		_list.remove_child(c)
		c.queue_free()
	var cell := CampaignPlan.cell
	_title.text = "出击编队 · 目标格 %d,%d" % [cell.x, cell.y]
	var all: Array = PlayerFleet.vehicles()
	if all.is_empty():
		_summary.text = "舰队里还没有载具：先回战略地图（开局会发玩家默认载具），或去装配间拆一台出来。"
		_go.disabled = true
		return
	# 默认全选"能带出去的"（solo + paired）；不能出击的不给勾
	for v in all:
		var vid := String((v as Dictionary).get("id", ""))
		var ds: Dictionary = PlayerFleet.deploy_state(v)
		var st: Dictionary = PlayerFleet.stats(v)
		var cr: Dictionary = PlayerFleet.cruise_of(v)
		var speed := "∞" if not bool(cr["known"]) else "%.2f 格/秒" % float(cr["cells_per_s"])
		var tag := "核 %d" % int(st["cores"])
		if int(st["wireless"]) > 0:
			tag += " · 无线 %d" % int(st["wireless"])
		if bool(ds["paired"]):
			tag += " · 只能随队"
		elif not bool(ds["ok"]):
			tag = "⚠ 不能出击（无核也无无线）"
		var carrier := String((v as Dictionary).get("carrier", ""))
		if not carrier.is_empty():
			tag += " · 搭载于 %s" % carrier
		var b := Button.new()
		b.toggle_mode = true
		var on: bool = bool(ds["ok"])
		if _picked.has(vid):
			on = bool(_picked[vid])
		_picked[vid] = on
		var body := "%s\n%d 块 · %s · %s" % [vid, (v.get("modules", []) as Array).size(), tag, speed]
		b.set_meta("body", body)
		b.text = ("☑ " if on else "☐ ") + body
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		b.custom_minimum_size = Vector2(300.0, 0.0)
		b.button_pressed = on
		b.disabled = not bool(ds["ok"])
		if bool(ds["paired"]):
			b.modulate = C_WARN
		elif not bool(ds["ok"]):
			b.modulate = C_BAD
		b.toggled.connect(_toggle.bind(vid))
		_list.add_child(b)
		_btns[vid] = b
	_update_plan()


func _toggle(on: bool, id: String) -> void:
	_picked[id] = on
	var b: Button = _btns.get(id)
	if b != null:
		# 勾选状态必须一眼可见：Godot 默认主题里 toggle 的按下态在深色底上几乎看不出来
		b.text = ("☑ " if on else "☐ ") + String(b.get_meta("body", ""))
	_update_plan()


func _selected() -> Array:
	var ids: Array = []
	# solo 排前面：第一台会当玩家主控车（`CampaignPlan.deploy_ids[0]`）
	for pass_solo in [true, false]:
		for v in PlayerFleet.vehicles():
			var vid := String((v as Dictionary).get("id", ""))
			if not bool(_picked.get(vid, false)):
				continue
			var ds: Dictionary = PlayerFleet.deploy_state(v)
			if bool(ds["solo"]) == pass_solo:
				ids.append(vid)
	return ids


func _update_plan() -> void:
	# 先按"全部选中的"跑一遍；没选就按空编队给原因
	var ids := _selected()
	if ids.is_empty():
		_summary.text = "还没选任何载具。至少要带一台**带核心**的载具出击。"
		_go.disabled = true
		_status.text = "勾选要带的载具 · 至少一台带核心"
		return
	var plan: Dictionary = PlayerFleet.deploy_plan(ids)
	var lines: Array = []
	lines.append("带出去 %d 台" % ids.size())
	if not (plan["solo"] as Array).is_empty():
		lines.append("主控（带核心）：%d 台" % (plan["solo"] as Array).size())
	if not (plan["paired"] as Array).is_empty():
		lines.append("随队（无核有无线，进关后自己配对）：%d 台" % (plan["paired"] as Array).size())
	if not (plan["blocked"] as Array).is_empty():
		lines.append("不能出击：%s" % ", ".join(plan["blocked"]))
	lines.append("")
	lines.append("可以出击" if bool(plan["ok"]) else String(plan["reason"]))
	# 「出击」不是直接开打：进关后先给每台选空投落点（§26.12 P4b），
	# 放不下的 / 没放的这一程不出击（留在舰队）。
	lines.append("进关后先选落点：Q/E 换载具 · 左键放下 · Enter 开打")
	_summary.text = "\n".join(lines)
	_go.disabled = not bool(plan["ok"])
	_status.text = String(plan["reason"]) if not bool(plan["ok"]) else "编队合法，可以出击"


# ---------------------------------------------------------------- 出击

func _launch() -> void:
	var ids := _selected()
	var plan: Dictionary = PlayerFleet.deploy_plan(ids)
	if not bool(plan["ok"]):
		_status.text = String(plan["reason"])
		return
	CampaignPlan.deploy_ids = ids
	print("[deploy] 出击 %d 台：%s" % [ids.size(), ", ".join(ids)])
	get_tree().change_scene_to_file(ARENA)


func _back() -> void:
	CampaignPlan.deploy_ids = []
	get_tree().change_scene_to_file(StrategyMapScene)
