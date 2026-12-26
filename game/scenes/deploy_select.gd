extends Control

## 出击编队（DESIGN §26.12 P4 / §26.6 P4）：进战术关之前**选哪些载具出去**。
##
## 规则全在 `player_fleet.deploy_state()` / `deploy_plan()`，这里只做三件事：
##   1) 列表分两种角色——**队长**（玩家亲自驾驶，必须有活核，整趟只能一台，点 ☆ 指定）
##      与**僚机**（无人驾驶，必须有活无线模块，勾选带上）；
##   2) 实时显示编队检查结果——没队长不许出击、没无线的车当不了僚机（按钮直接禁用）；
##   3) 「出击」把编队写进 `CampaignPlan.deploy_ids`（第一台 = 队长），再进关卡。
##
## 无核有无线的随队载具**不预先连接**：进关后玩家自己配对（§16 U）。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
## 配色 / 面板 / 标签的跨屏基线（三屏统一，改一处即可）。
const UITheme = preload("res://engine/view/ui_theme.gd")
const StrategyMapScene := "res://game/scenes/strategy_map.tscn"
const ARENA := "res://game/scenes/arena_view.tscn"
const GameSession = preload("res://game/scenes/game_session.gd")

var _list: VBoxContainer
var _summary: Label
var _go: Button
var _title: Label
var _status: Label
## 勾选状态只记**僚机**；队长由 `_leader` 唯一指定（单人驾驶，不进勾选表）。
var _picked := {}
var _btns := {}
var _leader := ""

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
	UITheme.full_bg(self)

	_title = UITheme.label(20)
	add_child(_title)

	var side := PanelContainer.new()
	side.add_theme_stylebox_override("panel", UITheme.panel_style())
	side.custom_minimum_size = Vector2(330.0, 0.0)
	add_child(side)
	_side = side
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	side.add_child(col)
	var head := UITheme.label(14)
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
	box.add_theme_stylebox_override("panel", UITheme.panel_style())
	box.custom_minimum_size = Vector2(340.0, 0.0)
	add_child(box)
	var pcol := VBoxContainer.new()
	pcol.add_theme_constant_override("separation", 8)
	box.add_child(pcol)
	var h2 := UITheme.label(14)
	h2.text = "编队"
	pcol.add_child(h2)
	_summary = UITheme.label(13)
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

	_status = UITheme.label(13)
	_status.modulate = Color(1.0, 0.86, 0.62)
	add_child(_status)
	_status.text = "点 ☆ 指定队长（玩家亲自驾驶，只能一台）· 勾选僚机（必须有无线模块）· Esc 返回"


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
	# 队长唯一：选过的那台还能当队长就留着，否则回落到默认（优先带无线的队长）
	if not _can_lead(_leader):
		_leader = PlayerFleet.default_leader()
	# 遥控链路挂在队长身上：队长没无线模块 → 一台僚机都带不了
	var link := _leader_link()
	for v in all:
		var vid := String((v as Dictionary).get("id", ""))
		var ds: Dictionary = PlayerFleet.deploy_state(v)
		var st: Dictionary = PlayerFleet.stats(v)
		var cr: Dictionary = PlayerFleet.cruise_of(v)
		var speed := "∞" if not bool(cr["known"]) else "%.2f 格/秒" % float(cr["cells_per_s"])
		var tag := "核 %d" % int(st["cores"])
		if int(st["wireless"]) > 0:
			tag += " · 无线 %d" % int(st["wireless"])
		# 出击角色（§26.12）：有活核 = 只能当队长；无核有无线 = 只能当僚机；都没有 = 感叹号。
		if not bool(ds["ok"]):
			tag = "⚠ 不能出击（无核也无无线）"
		elif bool(ds["carried"]):
			tag += " · 货物（跟着运输载具走）"
		elif bool(ds["escort"]):
			tag += " · 可当僚机" if link else " · ⚠ 队长没无线模块，带不了"
		elif bool(ds["leader"]):
			tag += " · ⚠ " + String(ds["reason"])
		var carrier := String((v as Dictionary).get("carrier", ""))
		if not carrier.is_empty():
			tag += " · 搭载于 %s" % carrier
		var is_leader := vid == _leader
		# 默认勾选：队长 + 能带的僚机/货；"只能当队长"的第二台、队长没链路时的僚机，默认不勾
		var can_escort: bool = bool(ds["escort"]) and link
		var on: bool = is_leader or can_escort or bool(ds["carried"])
		if not is_leader and _picked.has(vid):
			on = bool(_picked[vid])
		_picked[vid] = on
		var body := "%s\n%d 块 · %s · %s" % [vid, (v.get("modules", []) as Array).size(), tag, speed]

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		_list.add_child(row)
		var b := Button.new()
		b.toggle_mode = true
		b.set_meta("body", body)
		b.text = _glyph(vid, on) + body
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		b.custom_minimum_size = Vector2(276.0, 0.0)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.button_pressed = on
		# 队长那一行不吃勾选（角色是单选）；只能当队长的车 / 队长没链路时的僚机，都勾不上
		b.disabled = is_leader or not bool(ds["ok"]) \
			or not (can_escort or bool(ds["carried"]))
		if bool(ds["carried"]):
			b.modulate = UITheme.WARN
		elif not bool(ds["ok"]):
			b.modulate = UITheme.BAD
		b.toggled.connect(_toggle.bind(vid))
		row.add_child(b)
		_btns[vid] = b
		# ☆ = 指定队长（玩家亲自驾驶的那台）。只有带活核的车才配这颗星。
		if bool(ds["leader"]):
			var star := Button.new()
			star.text = "★" if is_leader else "☆"
			star.tooltip_text = "设为队长（玩家亲自驾驶，一趟只能有一台）"
			star.custom_minimum_size = Vector2(28.0, 0.0)
			if is_leader:
				star.modulate = UITheme.PICK
			star.pressed.connect(_pick_leader.bind(vid))
			row.add_child(star)
	_update_plan()


func _toggle(on: bool, id: String) -> void:
	_picked[id] = on
	var b: Button = _btns.get(id)
	if b != null:
		# 勾选状态必须一眼可见：Godot 默认主题里 toggle 的按下态在深色底上几乎看不出来
		b.text = _glyph(id, on) + String(b.get_meta("body", ""))
	_update_plan()


## 行首记号：队长一颗星，僚机一个勾选框。
func _glyph(id: String, on: bool) -> String:
	if id == _leader:
		return "★ 队长 ｜ "
	return "☑ " if on else "☐ "


## 这台车能不能当队长（= 有活核）。空 id / 不在舰队里都算不能。
func _can_lead(id: String) -> bool:
	if id.is_empty():
		return false
	var v: Dictionary = PlayerFleet.find(id)
	if v.is_empty():
		return false
	return bool(PlayerFleet.deploy_state(v)["leader"])


## 队长身上有没有无线模块（= 有没有遥控链路）。没有它，一台僚机都带不了。
func _leader_link() -> bool:
	if _leader.is_empty():
		return false
	var v: Dictionary = PlayerFleet.find(_leader)
	if v.is_empty():
		return false
	return PlayerFleet.has_wireless(v)


## 指定队长：唯一，且会重置僚机勾选（"只能当队长"的车不该因为换队长被顺手带出去）。
func _pick_leader(id: String) -> void:
	if not _can_lead(id) or id == _leader:
		return
	_leader = id
	_picked = {}
	_refresh()


## 本次勾上的僚机（不含队长自己）。
func _escorts() -> Array:
	var ids: Array = []
	for v in PlayerFleet.vehicles():
		var vid := String((v as Dictionary).get("id", ""))
		if vid == _leader:
			continue
		if bool(_picked.get(vid, false)):
			ids.append(vid)
	return ids


## 本次出击顺序：**队长第一**（`CampaignPlan.deploy_ids[0]` 就是玩家主控车）。
func _selected() -> Array:
	var ids: Array = []
	if not _leader.is_empty():
		ids.append(_leader)
	ids.append_array(_escorts())
	return ids


func _update_plan() -> void:
	var plan: Dictionary = PlayerFleet.deploy_plan(_leader, _escorts())
	var lines: Array = []
	lines.append("带出去 %d 台" % (_selected() as Array).size())
	lines.append("队长：%s（玩家驾驶）" % (_leader if not _leader.is_empty() else "—"))
	if not (plan["escorts"] as Array).is_empty():
		lines.append("僚机：%d 台 · %s" % [(plan["escorts"] as Array).size(),
			", ".join(plan["escorts"])])
	if not (plan["blocked"] as Array).is_empty():
		lines.append("带不了：%s" % ", ".join(plan["blocked"]))
	if not _leader.is_empty() and not _leader_link():
		# 链路挂在队长身上：队长没无线模块时，僚机一台都带不了（不是"某台不行"，是整类不行）
		var any_escort := false
		for v in PlayerFleet.vehicles():
			if bool(PlayerFleet.deploy_state(v)["escort"]):
				any_escort = true
				break
		if any_escort:
			lines.append("⚠ 队长没有无线模块：带不了僚机（去装配间给队长补一块）")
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
	var plan: Dictionary = PlayerFleet.deploy_plan(_leader, _escorts())
	if not bool(plan["ok"]):
		_status.text = String(plan["reason"])
		return
	CampaignPlan.deploy_ids = plan["ids"]
	print("[deploy] 出击 %d 台（队长 %s）：%s" % [(plan["ids"] as Array).size(),
		String(plan["leader"]), ", ".join(plan["ids"])])
	GameSession.return_scene = StrategyMapScene
	get_tree().change_scene_to_file(ARENA)


func _back() -> void:
	CampaignPlan.deploy_ids = []
	get_tree().change_scene_to_file(StrategyMapScene)
