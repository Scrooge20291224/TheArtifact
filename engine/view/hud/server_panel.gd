extends CanvasLayer

## 服务端管理面板（2026-12-28）：房主在局内的"房间"。
##
## 左列：正在游戏的玩家（槽位 / 载具 / 模块数）；右列：待审批的接入请求——
## 客户端上传的自带载具，按「载具名 / 模块数 / 总面积 / 逐模块血量」展示，
## **这些数值全部来自上传数据**（服务端按上传 JSON 现算，不读本机同名件）。
## 每条请求带「放行 / 拒绝」；底部是放行规则（默认放行、模块数上限、总面积
## 上限），改一次存一次。规则只挡自动放行，手动放行永远可用。
##
## 开关键走键位注册表（`game:server_panel`，默认 Tab，可改键）；
## 面板本体由 netplay_view.start() 在房主角色下挂进场景。

const HostRules = preload("res://engine/net/session/host_rules.gd")
const NetSession = preload("res://engine/net/session/net_session.gd")
const Keybinds = preload("res://engine/sim/input/keybinds.gd")

## 宿主（netplay_view）：取玩家 / 请求摘要，执行放行 / 拒绝
var npv = null

var _root: PanelContainer
var _title: Label
var _players: VBoxContainer
var _reqs: VBoxContainer
var _allow: CheckBox
var _rule_label: Label
var _diag: Label
## 内容签名：变了才重建行（半秒一刷的轮询不能把正要点的按钮拆了）
var _players_sig := ""
var _reqs_sig := ""
var _tick := 0.0


func _ready() -> void:
	layer = 13
	visible = false
	_root = PanelContainer.new()
	_root.set_anchors_preset(Control.PRESET_CENTER)
	_root.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_root.grow_vertical = Control.GROW_DIRECTION_BOTH
	add_child(_root)

	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	_root.add_child(margin)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	margin.add_child(col)

	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 18)
	col.add_child(_title)

	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 24)
	col.add_child(cols)

	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", 6)
	cols.add_child(left)
	left.add_child(_head("正在游戏的玩家"))
	_players = VBoxContainer.new()
	_players.add_theme_constant_override("separation", 4)
	left.add_child(_players)

	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 6)
	right.custom_minimum_size = Vector2(360, 0)
	cols.add_child(right)
	right.add_child(_head("接入请求（待审批）"))
	_reqs = VBoxContainer.new()
	_reqs.add_theme_constant_override("separation", 8)
	right.add_child(_reqs)

	# 规则区
	col.add_child(HSeparator.new())
	var rules := HBoxContainer.new()
	rules.add_theme_constant_override("separation", 12)
	col.add_child(rules)
	_allow = CheckBox.new()
	_allow.text = "默认放行"
	_allow.button_pressed = HostRules.default_allow
	_allow.toggled.connect(_on_rule_changed)
	rules.add_child(_allow)
	rules.add_child(_num("模块数上限(0=不限)", HostRules.max_modules, 10000,
		func(v: float) -> void: HostRules.max_modules = int(v)))
	rules.add_child(_num("总面积上限(0=不限)", HostRules.max_area, 100000000.0,
		func(v: float) -> void: HostRules.max_area = v))
	rules.add_child(_num("总血量上限(0=不限)", HostRules.max_total_hp, 1000000.0,
		func(v: float) -> void: HostRules.max_total_hp = v))
	rules.add_child(_num("总质量上限(0=不限)", HostRules.max_total_mass, 100000.0,
		func(v: float) -> void: HostRules.max_total_mass = v))
	rules.add_child(_num("锻造件数上限(0=不限)", HostRules.max_forged, 200,
		func(v: float) -> void: HostRules.max_forged = int(v)))
	# 参数越界档位：压回（稳定性底线，照常走规则）/ 拒绝（压回后仍进待审批）/
	# 不查（房主自负）。检查面只有引擎认识的字段键，防君子不防小人。
	var ob := OptionButton.new()
	ob.add_item("参数越界=压回")
	ob.add_item("参数越界=拒绝")
	ob.add_item("参数越界=不查")
	ob.selected = {"clamp": 0, "deny": 1, "off": 2}.get(HostRules.param_mode, 0)
	ob.item_selected.connect(func(i: int) -> void:
		HostRules.param_mode = ["clamp", "deny", "off"][i]
		HostRules.save()
		_refresh_rules_text())
	rules.add_child(ob)
	_rule_label = Label.new()
	col.add_child(_rule_label)
	_refresh_rules_text()
	# 链路诊断区（2026-12-29）：鼠标驾驶断在哪一环，一眼可读——上行瞄准点、
	# 落车坐标、核心绑定、controlled、转向轴读数、接线在否。
	_diag = Label.new()
	_diag.add_theme_font_size_override("font_size", 12)
	_diag.modulate = Color(0.75, 0.9, 1.0)
	col.add_child(_diag)


func toggle() -> void:
	visible = not visible
	if visible:
		_players_sig = ""
		_reqs_sig = ""
		_refresh()


func _process(delta: float) -> void:
	if not visible:
		return
	_tick += delta
	if _tick < 0.5:
		return
	_tick = 0.0
	_refresh()


# ---------------------------------------------------------------- 内容

func _refresh() -> void:
	_title.text = "服务端管理 · %s 关闭" % Keybinds.key_label(
		Keybinds.key_of("game:server_panel", KEY_TAB))
	_refresh_players()
	_refresh_reqs()
	if _diag != null and npv != null and npv.has_method("diag_line"):
		_diag.text = String(npv.diag_line())


func _refresh_players() -> void:
	var list: Array = npv.players_summary() if npv != null else []
	var sig := ""
	for p in list:
		sig += "%d/%d/%d/%s;" % [int(p["slot"]), int(p["net_id"]),
			int(p["modules"]), str(p["local"])]
	if sig == _players_sig:
		return
	_players_sig = sig
	for c in _players.get_children():
		c.queue_free()
	if list.is_empty():
		_players.add_child(_dim("（还没有人进场）"))
	for p in list:
		var who := "房主" if bool(p["local"]) else "客户端"
		_players.add_child(_row("槽位 %d · %s · 载具 #%d · %d 模块" % [
			int(p["slot"]), who, int(p["net_id"]), int(p["modules"])]))


func _refresh_reqs() -> void:
	var list: Array = npv.pending_summary() if npv != null else []
	var sig := ""
	for r in list:
		sig += "%s/%s/%d/%.0f;" % [String(r["key"]), String(r["name"]),
			int(r["modules"]), float(r["area"])]
	if sig == _reqs_sig:
		return
	_reqs_sig = sig
	for c in _reqs.get_children():
		c.queue_free()
	if list.is_empty():
		_reqs.add_child(_dim("（没有待审批的接入请求）"))
		return
	for r in list:
		_reqs.add_child(_request_row(r))


## 一条待审批请求：载具名 / 统计 / 逐模块血量清单（来自上传数据）+ 放行拒绝按钮
func _request_row(r: Dictionary) -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 3)
	var head := "%s「%s」 · %d 模块 · 面积 %.0f · 血量 %.0f · 来自 %s%s" % [
		"载具" if not String(r["name"]).is_empty() else "未命名载具",
		String(r["name"]) if not String(r["name"]).is_empty() else "出厂申请",
		int(r["modules"]), float(r["area"]), float(r.get("hp", 0.0)),
		String(r["key"]),
		" · ⚠参数越界已钳回" if bool(r.get("violated", false)) else ""]
	box.add_child(_row(head))
	var mods: Array = r.get("list", [])
	if mods.is_empty():
		box.add_child(_dim("    （模块清单为空 = 走出厂链路）"))
	for m in mods:
		box.add_child(_dim("    %s · 血量 %.0f" % [
			String(m["label"]), float(m["hp"])]))
	var btns := HBoxContainer.new()
	btns.add_theme_constant_override("separation", 8)
	var ok := Button.new()
	ok.text = "放行"
	ok.pressed.connect(func() -> void: _on_approve(String(r["key"])))
	btns.add_child(ok)
	var no := Button.new()
	no.text = "拒绝"
	no.pressed.connect(func() -> void: _on_deny(String(r["key"])))
	btns.add_child(no)
	box.add_child(btns)
	return box


func _on_approve(key: String) -> void:
	if npv == null:
		return
	var err := String(npv.approve(key))
	if err.is_empty():
		print("[panel] 已放行 %s" % key)
	else:
		print("[panel] 放行失败：%s" % err)
	_reqs_sig = ""
	_refresh()


func _on_deny(key: String) -> void:
	if npv != null:
		npv.deny(key)
	_reqs_sig = ""
	_refresh()


# ---------------------------------------------------------------- 规则区

func _on_rule_changed(_on: bool) -> void:
	HostRules.default_allow = _allow.button_pressed
	HostRules.save()
	_refresh_rules_text()


func _num(label: String, value: float, maxv: float, setter: Callable) -> Control:
	var box := VBoxContainer.new()
	var lab := Label.new()
	lab.text = label
	lab.add_theme_font_size_override("font_size", 12)
	box.add_child(lab)
	var sp := SpinBox.new()
	sp.min_value = 0.0
	sp.max_value = maxv
	sp.step = 1.0
	sp.value = value
	sp.custom_minimum_size = Vector2(110, 0)
	sp.value_changed.connect(func(v: float) -> void:
		setter.call(v)
		HostRules.save()
		_refresh_rules_text())
	box.add_child(sp)
	return box


func _refresh_rules_text() -> void:
	_rule_label.text = "当前规则：%s" % HostRules.summary()


# ---------------------------------------------------------------- 小工具

func _head(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 15)
	return l


func _row(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 13)
	return l


func _dim(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 12)
	l.modulate = Color(1, 1, 1, 0.55)
	return l
