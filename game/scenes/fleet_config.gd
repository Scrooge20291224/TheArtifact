extends Control

## 舰队配置 · 装配间（DESIGN §26.5 / §26.12，P9）。
##
## 这是**设计存档**的界面：不摆场、不打仗，只管"舰队里这些车长什么样"。
## 能做的一件事：**按接缝把一台车切成两台**（§26.12）。
##   左栏选一台已入库的载具 → 中间把它实例化成真装配体（`PlayerFleet.instantiate`）
##   → 接缝画成可点的圆点（绿 = 能切，红 = 切不了并写明原因）
##   → 点一条接缝预览两块（各自高亮、各自的核数）→ 确认 → `split_at` + `split_record`。
##
## 为什么实例化而不是只读记录：接缝（物理邻接边）只有在真装配体上才存在，
## 记录里只有模块清单与位姿（§26.12「前提：记录能重建真装配体」）。
##
## 实例化出来的车是**冻结**的刚体：`freeze = true`、不吃重力、不参与碰撞。
## 装配间不需要它动，只需要它"站"在那儿给人点。
##
## ESC 或右上角按钮回战略地图（位置由 `strategy_map` 的静态 `_saved_pos` 记住）。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
## 修理的定价口（`OP_REPAIR` / 每点功能血量的零件数）：调用点不写死数字。
const CostModel = preload("res://engine/sim/rules/cost_model.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
## 配色 / 面板 / 标签的跨屏基线（三屏统一，改一处即可）。
const UITheme = preload("res://engine/view/ui_theme.gd")

const STRATEGY_MAP := "res://game/scenes/strategy_map.tscn"

## 两块预览的配色：第一块绿（留在原记录上），第二块橙（切出去成为新载具）。
## 这两色是**接缝语义**，只在这一屏有，所以不放进共用主题。
const C_SIDE_A := Color(0.36, 0.78, 0.60, 0.30)
const C_SIDE_B := Color(0.95, 0.62, 0.30, 0.30)
## 点接缝的命中半径（屏幕像素）
const PICK_RADIUS := 18.0

var _bake = null
## 装配体挂在这个 Node2D 下：实例化时它是自己的坐标系，缩放/居中只改这一个节点的变换
var _stage: Node2D
var _list: VBoxContainer
var _head: Label
var _load_btn: Button
var _unload_btn: Button
var _title: Label
var _status: Label
var _preview_label: Label
var _confirm: Button
var _back: Button
var _empty: Label
## 右下角的预览框（面板位置随窗口走，所以留引用）
var _box: PanelContainer

## 当前选中的载具 id（空 = 没选）
var _id := ""
## 当前实例化的装配体（空 = 没有）
var _body = null
## 这台车上的接缝：[{a, b, local, ok, reason, cores}]
var _seams: Array = []
## 选中的接缝（空 = 没选）
var _pick: Dictionary = {}
## 生命周期服务：修理要它（`repair_partial` 只补功能血量）
var _life = null
## 修理面板：只列"瘫了但还在"的模块（打没的永久消失，不在这里出现）
var _repair_box: PanelContainer
var _repair_list: VBoxContainer
var _repair_hint: Label
var _repair_slider: HSlider
var _repair_btn: Button
## 当前选中要修的那块模块
var _repair_target = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	var bus := EventBusScript.new()
	var life := LifecycleScript.new()
	_life = life
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)

	_stage = Node2D.new()
	_stage.name = "Stage"
	add_child(_stage)

	_build_ui()
	get_viewport().size_changed.connect(_layout)
	_layout()
	_refresh_list()

	var all: Array = PlayerFleet.vehicles()
	if all.is_empty():
		_say("舰队里还没有载具：先在战役里拿到一艘（§26.10），再回来拆。")
	else:
		_select(String((all[0] as Dictionary).get("id", "")))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_back_to_map()


# ---------------------------------------------------------------- 界面

func _build_ui() -> void:
	# 背景必须压到最底下：它是不透明的，晚于画布节点加进来会盖住车（画布 z 见 _select）
	UITheme.full_bg(self)

	_title = UITheme.label(20)
	_title.text = "舰队配置 · 装配间"
	add_child(_title)

	var side := PanelContainer.new()
	side.position = Vector2(12.0, 48.0)
	side.custom_minimum_size = Vector2(296.0, 0.0)
	side.add_theme_stylebox_override("panel", UITheme.panel_style())
	add_child(side)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	side.add_child(col)
	var head := UITheme.label(14)
	head.text = "舰队"
	col.add_child(head)
	_head = head
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(276.0, 420.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(scroll)
	_list = VBoxContainer.new()
	_list.custom_minimum_size = Vector2(268.0, 0.0)
	_list.add_theme_constant_override("separation", 4)
	scroll.add_child(_list)

	_empty = UITheme.label(14)
	_empty.modulate = UITheme.DIM
	_empty.visible = false
	add_child(_empty)

	_back = Button.new()
	_back.text = "回战略地图"
	_back.pressed.connect(_back_to_map)
	add_child(_back)

	var box := PanelContainer.new()
	box.add_theme_stylebox_override("panel", UITheme.panel_style())
	add_child(box)
	_box = box
	var pcol := VBoxContainer.new()
	pcol.add_theme_constant_override("separation", 6)
	box.add_child(pcol)
	_preview_label = UITheme.label(13)
	_preview_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_preview_label.custom_minimum_size = Vector2(288.0, 0.0)
	_preview_label.text = "点一条接缝看预览"
	pcol.add_child(_preview_label)
	_confirm = Button.new()
	_confirm.text = "确认分裂"
	_confirm.disabled = true
	_confirm.pressed.connect(_confirm_split)
	pcol.add_child(_confirm)

	# 搭载（§26.3 P3）：把选中的这台装到有甲板的运输载具上 / 卸下来。
	# 规则全在 `player_fleet.set_carrier()`：容量 = 可通行面积，不够就拒绝并给原因。
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	pcol.add_child(row)
	_load_btn = Button.new()
	_load_btn.text = "装到…"
	_load_btn.custom_minimum_size = Vector2(150.0, 30.0)
	_load_btn.pressed.connect(_open_carriers)
	row.add_child(_load_btn)
	_unload_btn = Button.new()
	_unload_btn.text = "卸下"
	_unload_btn.custom_minimum_size = Vector2(150.0, 30.0)
	_unload_btn.pressed.connect(_unload)
	row.add_child(_unload_btn)

	_status = UITheme.label(13)
	_status.modulate = Color(1.0, 0.86, 0.62)
	add_child(_status)
	_build_repair_ui()
	_say("左键点接缝（绿=能切 / 红=切不了）· Esc 返回战略图")


## 修理面板（用户 2026-12-17 定）：
##   ① 只修**功能血量**，结构损伤（残骸耐久）修理不动；
##   ② 花多少钱按"修回多少"算，滑条决定修多少——钱不够就先修一部分（模块带伤工作）；
##   ③ 打没的模块不在列表里（它永久消失，要回来只能以后造一块同型件）。
func _build_repair_ui() -> void:
	var box := PanelContainer.new()
	box.add_theme_stylebox_override("panel", UITheme.panel_style())
	add_child(box)
	_repair_box = box
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	box.add_child(col)
	var head := UITheme.label(14)
	head.text = "修理（点下面一行选中 · 拉滑条决定修多少）"
	col.add_child(head)
	_repair_hint = UITheme.label(12)
	_repair_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_repair_hint.custom_minimum_size = Vector2(288.0, 0.0)
	_repair_hint.modulate = UITheme.DIM
	col.add_child(_repair_hint)
	_repair_list = VBoxContainer.new()
	_repair_list.add_theme_constant_override("separation", 4)
	col.add_child(_repair_list)
	_repair_slider = HSlider.new()
	_repair_slider.min_value = 0.0
	_repair_slider.max_value = 0.0
	_repair_slider.step = 1.0
	_repair_slider.custom_minimum_size = Vector2(288.0, 22.0)
	_repair_slider.value_changed.connect(func(_v): _update_repair_hint())
	col.add_child(_repair_slider)
	_repair_btn = Button.new()
	_repair_btn.text = "修理"
	_repair_btn.disabled = true
	_repair_btn.pressed.connect(_on_repair)
	col.add_child(_repair_btn)


func _layout() -> void:
	var vp := get_viewport_rect().size
	_title.position = Vector2(18.0, 12.0)
	_back.position = Vector2(vp.x - 148.0, 12.0)
	_back.custom_minimum_size = Vector2(132.0, 32.0)
	var box: PanelContainer = _box
	if box != null:
		box.position = Vector2(vp.x - 328.0, vp.y - 156.0)
		box.custom_minimum_size = Vector2(312.0, 0.0)
	if _repair_box != null:
		_repair_box.position = Vector2(vp.x - 328.0, 92.0)
		_repair_box.custom_minimum_size = Vector2(312.0, 0.0)
	_empty.position = Vector2(vp.x * 0.5 - 140.0, vp.y * 0.45)
	_status.position = Vector2(18.0, vp.y - 30.0)
	# 车摆在左栏右边的画布中央偏上
	var canvas := _canvas_rect()
	_stage.position = canvas.get_center()
	# 窗口大小变了要重新量一次车（否则缩放还按旧尺寸算，车会顶出画布）
	if is_instance_valid(_body):
		_fit_stage()
	queue_redraw()


## 中间那块画布（左栏与右下预览框之间）。用整屏算会让车偏向、也会被压得过小。
func _canvas_rect() -> Rect2:
	var vp := get_viewport_rect().size
	var left := 336.0
	var right := maxf(vp.x - 352.0, left + 120.0)
	var top := 56.0
	var bottom := maxf(vp.y - 56.0, top + 120.0)
	return Rect2(left, top, right - left, bottom - top)


func _refresh_list() -> void:
	for c in _list.get_children():
		_list.remove_child(c)
		c.queue_free()
	var all: Array = PlayerFleet.vehicles()
	_empty.visible = all.is_empty()
	_empty.text = "舰队里还没有载具"
	var solo := 0
	var paired := 0
	var blocked := 0
	for v in all:
		var vid := String((v as Dictionary).get("id", ""))
		var st: Dictionary = PlayerFleet.stats(v)
		var ds: Dictionary = PlayerFleet.deploy_state(v)
		if bool(ds["solo"]):
			solo += 1
		elif bool(ds["paired"]):
			paired += 1
		else:
			blocked += 1
		var cr: Dictionary = PlayerFleet.cruise_of(v)
		var speed := "∞" if not bool(cr["known"]) else "%.2f 格/秒" % float(cr["cells_per_s"])
		var tag := "核 %d" % int(st["cores"])
		if int(st["wireless"]) > 0:
			tag += " · 无线 %d" % int(st["wireless"])
		# 出击分三档（§26.12）：有核=能单独走；无核有无线=只能随队；都没有=打感叹号。
		# **都不影响分裂**，所以只改文案，不禁用这一行。
		if bool(ds["paired"]):
			tag += " · ⚠ 只能随队（要跟一台带核心的）"
		elif not bool(ds["ok"]):
			tag = "⚠ 不能出击（无核也无无线）"
		# 搭载状态（§26.3）：被装的那台跟着运输载具走，自己不用能开
		var carrier := String((v as Dictionary).get("carrier", ""))
		if not carrier.is_empty():
			tag += " · 搭载于 %s" % carrier
		var b := Button.new()
		b.text = "%s\n%d 块 · %s · %s" % [vid, (v.get("modules", []) as Array).size(), tag, speed]
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		b.custom_minimum_size = Vector2(264.0, 0.0)
		b.pressed.connect(_select.bind(vid))
		if vid == _id:
			b.modulate = UITheme.PICK
		elif not bool(ds["ok"]):
			b.modulate = Color(1.0, 0.78, 0.72)
		elif bool(ds["paired"]):
			b.modulate = Color(1.0, 0.90, 0.72)
		_list.add_child(b)
	if _head != null:
		_head.text = "舰队 · %d 台（可单飞 %d / 只能随队 %d / 不能出击 %d）" % [
			all.size(), solo, paired, blocked]


# ---------------------------------------------------------------- 选车与实例化

func _select(id: String) -> void:
	_id = id
	_pick = {}
	_refresh_list()
	_clear_stage()
	var body: AssemblyBody = PlayerFleet.instantiate(_bake, id)
	if body == null:
		_seams = []
		_say("%s 没有模块快照，实例化不了（老存档需要先测一次）" % id)
		_preview_label.text = "—"
		_confirm.disabled = true
		_refresh_repair()
		queue_redraw()
		return
	# 装配间只看不动：冻结、不吃重力、不参与碰撞
	body.gravity_scale = 0.0
	body.collision_layer = 0
	body.collision_mask = 0
	body.freeze = true
	# 原记录里没有 controller（记录不带控制权），这里认第一颗活核：
	# 分裂时"主块"就是含它那一侧，id 也留给它（§26.12 落地记录）。
	if body.controller_module == null:
		body.controller_module = body.control_core()
	_body = body
	# `instantiate` 走的是 `_bake.host`（场景根），而画布是 `_stage`：不搬进来，
	# 车会按**屏幕坐标**画（挤在左上角、还不缩放），接缝点却按画布坐标画（在中央）——
	# 两套坐标系，看起来就是"车跑到角上、点找不到车"。
	if body.get_parent() != _stage:
		var old_parent := body.get_parent()
		if old_parent != null:
			old_parent.remove_child(body)
		_stage.add_child(body)
	# 车身压在"接缝点那一层"之下（本节点的 _draw 在子节点之前画，所以给负数）
	body.z_index = -1
	_fit_stage()

	_rebuild_seams()
	_update_carrier_buttons()
	_refresh_repair()
	_say("%s · %d 块 · %d 条接缝（绿=能切）" % [id, body.modules.size(), _seams.size()])


# ---------------------------------------------------------------- 修理

## 重新摆修理面板：列出 BODY 上所有"瘫了但还在"的模块。
## 滑条上限 = min(这块还差多少功能血量, 现在买得起的血量)——"钱不够"是滑不上去，
## 不是按下去才报错。
func _refresh_repair() -> void:
	if _repair_box == null:
		return
	_repair_target = null
	for c in _repair_list.get_children():
		_repair_list.remove_child(c)
		c.queue_free()
	var damaged: Array = []
	if is_instance_valid(_body):
		for m in _body.modules:
			if m == null or m.def == null:
				continue
			# **受损 = 功能血量没满**，不只看"瘫没瘫"：带伤（还 ACTIVE 但掉血）的模块
			# 在关卡里一样吃"性能随损"，也必须能在这里看到并修（用户 2026-12-17 报的问题）
			if float(m.hp) < float(m.def.hp) - 0.01:
				damaged.append(m)
	# 瘫的排前面，其次缺口大的排前面
	damaged.sort_custom(func(a, b):
		var sa := int(a.state) != int(Types.State.ACTIVE)
		var sb := int(b.state) != int(Types.State.ACTIVE)
		if sa != sb:
			return sa
		return (float(a.def.hp) - float(a.hp)) > (float(b.def.hp) - float(b.hp)))
	if damaged.is_empty():
		_repair_hint.text = "这台车没有受损模块（功能血量都是满的）。\n打没的模块不会出现在这里——它永久消失，要回来只能造一块同型件。"
		_repair_slider.max_value = 0.0
		_repair_slider.editable = false
		_repair_btn.disabled = true
		_repair_btn.text = "修理"
		queue_redraw()
		return
	for m in damaged:
		var b := Button.new()
		var tag := "瘫 " if int(m.state) != int(Types.State.ACTIVE) else "伤 "
		b.text = "%s%s  %.1f/%.1f" % [tag, _short_id(m.def.id), float(m.hp), float(m.def.hp)]
		b.pressed.connect(_pick_repair.bind(m))
		_repair_list.add_child(b)
	_pick_repair(damaged[0])


## 模块 id 去掉 `core:` 前缀，面板上短一点。
func _short_id(id: StringName) -> String:
	return String(id).replace("core:", "")


## 选中一块要修的模块。滑条按**百分比**（0~100）走，不按整点——
## 功能血量是浮点（面积 × 密度，比如 6.5059 / 18.6214），按整点做滑条会在"缺口 < 1"时
## 一步都拖不动，最后一小截永远修不满（用户 2026-12-17 报的两个现象是同一个根）。
func _pick_repair(m) -> void:
	_repair_target = m
	var slider := _repair_slider
	slider.min_value = 0.0
	slider.max_value = 100.0
	slider.step = 1.0
	if m == null:
		slider.value = 0.0
		slider.editable = false
		return
	var need := maxf(float(m.def.hp) - float(m.hp), 0.0)
	if need <= 0.0001:
		slider.value = 0.0
		slider.editable = false
		_update_repair_hint()
		queue_redraw()
		return
	# 上限 = 现在买得起的那部分（调试期 = 无限，直接 100%）
	var cap := 100.0
	if not CostModel.DEBUG_UNLIMITED:
		cap = clampf(_affordable_hp() / need * 100.0, 0.0, 100.0)
	slider.editable = cap > 0.0
	# 默认"能修多少修多少"，玩家可以往回拉少修一点省钱
	slider.value = cap
	_update_repair_hint()
	queue_redraw()


## 当前滑条对应的**功能血量点数**（缺口 × 百分比）。修理与计价都用它，避免整数截断。
func _repair_amount() -> float:
	if not is_instance_valid(_repair_target):
		return 0.0
	var need := maxf(float(_repair_target.def.hp) - float(_repair_target.hp), 0.0)
	return need * clampf(float(_repair_slider.value) / 100.0, 0.0, 1.0)


## 手上的零件够修多少点功能血量（向下取整：修理按整点计价）。
## 调试期（`CostModel.DEBUG_UNLIMITED`）当作无限：滑条能直接拉到修满，代价照常显示。
func _affordable_hp() -> float:
	if CostModel.DEBUG_UNLIMITED:
		return 1.0e9
	var parts := float(PlayerFleet.resources().get(String(CostModel.REPAIR_KIND), 0.0))
	return floor(parts / maxf(CostModel.REPAIR_PER_HP, 0.001))


func _update_repair_hint() -> void:
	if _repair_btn == null:
		return
	var parts := float(PlayerFleet.resources().get(String(CostModel.REPAIR_KIND), 0.0))
	if not is_instance_valid(_repair_target):
		_repair_hint.text = "零件 %d" % int(parts)
		return
	var amount := _repair_amount()
	var cost := CostModel.cost_of(CostModel.OP_REPAIR, {"hp": amount})
	var stock := "∞（调试：不真扣）" if CostModel.DEBUG_UNLIMITED \
		else "%d" % int(PlayerFleet.resources().get(String(CostModel.REPAIR_KIND), 0.0))
	var tag := "瘫" if int(_repair_target.state) != int(Types.State.ACTIVE) else "伤"
	_repair_hint.text = "选中：%s %s %.1f/%.1f\n本次修 %.1f 点 · 花 %d 零件 · 零件 %s\n结构血量一修即满（不计价）" % [
		tag, _short_id(_repair_target.def.id),
		float(_repair_target.hp), float(_repair_target.def.hp),
		amount, cost, stock]
	_repair_btn.text = "修 %.1f 点 · 花 %d 零件" % [amount, cost]
	_repair_btn.disabled = amount <= 0.0001 \
		or (not CostModel.DEBUG_UNLIMITED and float(cost) > float(
			PlayerFleet.resources().get(String(CostModel.REPAIR_KIND), 0.0)))


## 花钱把选中的那块**功能血量**补上去（结构损伤不动），再回写账本。
func _on_repair() -> void:
	if not is_instance_valid(_repair_target) or not is_instance_valid(_body):
		return
	var amount := _repair_amount()
	if amount <= 0.0001:
		return
	var cost := CostModel.cost_of(CostModel.OP_REPAIR, {"hp": amount})
	# 调试期（`CostModel.DEBUG_UNLIMITED`）**照常记账显示**，但不真扣零件
	if not CostModel.DEBUG_UNLIMITED:
		var paid: Dictionary = PlayerFleet.add_resource(CostModel.REPAIR_KIND, -float(cost))
		if not bool(paid.get("ok", false)):
			_say("修不了：%s" % String(paid.get("reason", "")))
			_refresh_repair()
			return
	var got: float = _life.repair_partial(_body, _repair_target, amount)
	if got <= 0.0:
		# 一块都没修上就不该扣钱（防御：正常路径走不到）
		if not CostModel.DEBUG_UNLIMITED:
			PlayerFleet.add_resource(CostModel.REPAIR_KIND, float(cost))
		_say("这块已经不用修了")
		_refresh_repair()
		return
	# 立刻回写账本：下次进关带下去的就是这台修过的车
	PlayerFleet.resync(_id, _body)
	_refresh_list()
	_rebuild_seams()
	_refresh_repair()
	_say("修好 %.1f 点功能血量（花 %d 零件%s）· 结构血量已补满" % [
		got, cost, " · 调试不扣" if CostModel.DEBUG_UNLIMITED else ""])


func _clear_stage() -> void:
	# 车可能挂在 `_stage` 下（正常），也可能还挂在场景根（换选前刚实例化完就失败）
	if is_instance_valid(_body):
		var p: Node = _body.get_parent()
		if p != null:
			p.remove_child(_body)
		_body.queue_free()
	_body = null
	for c in _stage.get_children():
		_stage.remove_child(c)
		c.queue_free()
	_seams = []
	_pick = {}


## 把车缩放到画布合适大小。边距固定，因此车越大缩得越小（上限 1.4，避免小车被放大到失真）。
func _fit_stage() -> void:
	if not is_instance_valid(_body):
		return
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for m in _body.modules:
		for p in m.def.polygon:
			var q: Vector2 = m.local_xform * p
			lo = lo.min(q)
			hi = hi.max(q)
	if not (lo.is_finite() and hi.is_finite()):
		return
	var size := (hi - lo).max(Vector2(1.0, 1.0))
	var canvas := _canvas_rect()
	var avail := (canvas.size - Vector2(48.0, 48.0)).max(Vector2(32.0, 32.0))
	var s := minf(minf(avail.x / size.x, avail.y / size.y), 1.4)
	s = maxf(s, 0.02)
	_stage.scale = Vector2(s, s)
	_stage.position = canvas.get_center()
	# 让车的包围盒中心落在画布原点（`_stage` 自身在画布中心）
	_body.position = -((lo + hi) * 0.5)


func _rebuild_seams() -> void:
	_seams = []
	if not is_instance_valid(_body):
		return
	for s in _bake.seams(_body):
		var a = s["a"]
		var b = s["b"]
		var pre: Dictionary = _bake.preview_split(_body, a, b)
		# 接缝点取两块面积质心连线的中点（是"这条缝在哪儿"最直观的答案）
		var pa: Vector2 = a.local_xform * a.def.polygon_centroid()
		var pb: Vector2 = b.local_xform * b.def.polygon_centroid()
		_seams.append({
			"a": a, "b": b, "local": (pa + pb) * 0.5,
			"ok": bool(pre["ok"]), "reason": String(pre["reason"]),
			"cores": pre.get("cores", []), "parts": pre.get("parts", []),
		})
	queue_redraw()


# ---------------------------------------------------------------- 点接缝

func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton) or event.button_index != MOUSE_BUTTON_LEFT \
			or not event.pressed:
		return
	if not is_instance_valid(_body):
		return
	var found := _nearest_seam(event.position)
	if found.is_empty():
		_pick = {}
		_preview_label.text = "点一条接缝看预览"
		_confirm.disabled = true
		queue_redraw()
		return
	_pick = found
	_show_preview()


func _nearest_seam(screen: Vector2) -> Dictionary:
	var xf: Transform2D = _stage.transform * _body.transform
	var best: Dictionary = {}
	var best_d := PICK_RADIUS
	for s in _seams:
		var p: Vector2 = xf * s["local"]
		var d := p.distance_to(screen)
		if d <= best_d:
			best_d = d
			best = s
	return best


# ---------------------------------------------------------------- 搭载（§26.3 P3）

## 按钮状态：没选中车两个都灰；已搭载只开"卸下"；否则只开"装到…"。
func _update_carrier_buttons() -> void:
	var rec: Dictionary = PlayerFleet.find(_id)
	var has := not rec.is_empty()
	var carrier := String(rec.get("carrier", "")) if has else ""
	if _load_btn != null:
		_load_btn.disabled = not has or not carrier.is_empty()
	if _unload_btn != null:
		_unload_btn.disabled = carrier.is_empty()
		_unload_btn.text = "卸下（%s）" % carrier if not carrier.is_empty() else "卸下"


## 弹一个候选运输载具列表：有甲板（运载力 > 0）、自己不是被运载的、装得下这台。
## 装不下的也列出来但置灰——让玩家看清"为什么装不上"，而不是干脆消失。
func _open_carriers() -> void:
	if _id.is_empty():
		return
	var me: Dictionary = PlayerFleet.find(_id)
	if me.is_empty():
		return
	var need := PlayerFleet.payload_of(me)
	var menu := PopupMenu.new()
	add_child(menu)
	var idx := 0
	var any := false
	for v in PlayerFleet.vehicles():
		var vid := String((v as Dictionary).get("id", ""))
		if vid == _id:
			continue
		if PlayerFleet.carry_capacity(v) <= 0.0:
			continue
		if not String((v as Dictionary).get("carrier", "")).is_empty():
			continue  # 它自己正被运载，不做链式运载
		var left := PlayerFleet.carry_capacity(v) - PlayerFleet.used_capacity(vid, _id)
		var fits := need <= left + 0.0001
		menu.add_item("%s（剩 %.0f px²%s）" % [vid, left, "" if fits else "，装不下这台"],
			idx)
		menu.set_item_metadata(idx, vid)
		if not fits:
			menu.set_item_disabled(idx, true)
		else:
			any = true
		idx += 1
	if idx == 0:
		menu.queue_free()
		_say("没有能当运输载具的：需要有可通行甲板（运载力 > 0）的载具在舰队里")
		return
	if not any:
		_say("候选运输载具都装不下这台（需要 %.0f px²）" % need)
	menu.id_pressed.connect(func(i: int):
		_attach_to(String(menu.get_item_metadata(i)))
		menu.queue_free())
	menu.popup_hide.connect(menu.queue_free)
	var p: Vector2 = _load_btn.global_position + Vector2(0.0, _load_btn.size.y)
	menu.position = Vector2i(int(p.x), int(p.y))
	menu.popup()


## 装到某台运输载具上。规则判据在 `player_fleet.set_carrier()`，这里只负责报原因。
func _attach_to(carrier_id: String) -> void:
	var r: Dictionary = PlayerFleet.set_carrier(_id, carrier_id)
	if bool(r["ok"]):
		_say("%s 已装到 %s（占 %.0f / %.0f px²）" % [_id, carrier_id,
			float(r.get("used", 0.0)), float(r.get("capacity", 0.0))])
	else:
		_say("装不上：%s" % String(r["reason"]))
	_refresh_list()
	_update_carrier_buttons()


## 卸下：容量当场还给运输载具（§26.4：进关前解除，活着回来也不自动装回）。
func _unload() -> void:
	var r: Dictionary = PlayerFleet.release(_id)
	if bool(r["ok"]):
		_say("%s 已卸下" % _id)
	else:
		_say("卸不下：%s" % String(r["reason"]))
	_refresh_list()
	_update_carrier_buttons()


func _show_preview() -> void:
	if _pick.is_empty():
		return
	var cores: Array = _pick.get("cores", [])
	if bool(_pick["ok"]):
		# 核数只是信息：能不能切与有没有核**无关**（§26.12，用户 2026-12-17 改）。
		# 真正要看的是"切出来那半台能不能出击、能怎么出击"——没核也没无线就打感叹号，等改装补件。
		_preview_label.text = "可以切：\n留 %d 块 / %d 核（%s）\n新 %d 块 / %d 核（%s）" % [
			_side_size(0), int(cores[0]) if cores.size() > 0 else 0, _side_text(0),
			_side_size(1), int(cores[1]) if cores.size() > 1 else 0, _side_text(1)]
		_confirm.disabled = false
	else:
		_preview_label.text = "切不了：%s" % String(_pick.get("reason", ""))
		_confirm.disabled = true
	queue_redraw()


## 这一侧切开后怎么出击（§26.12）：有核 → 能单飞；无核有无线 → 只能随队；都没有 → 不能。
func _side_text(i: int) -> String:
	var parts: Array = _pick.get("parts", [])
	if i >= parts.size():
		return "—"
	var core := 0
	var wireless := 0
	for m in parts[i]:
		if m.def.is_core and m.state != Types.State.DESTROYED:
			core += 1
		if m.def.bank_size > 0 and m.is_live():
			wireless += 1
	if core > 0:
		return "能单独出击"
	if wireless > 0:
		return "无核，只能随队出击"
	return "⚠ 不能出击，要补核或无线模块"


func _side_size(i: int) -> int:
	var parts: Array = _pick.get("parts", [])
	if i >= parts.size():
		return 0
	return (parts[i] as Array).size()


func _confirm_split() -> void:
	if _pick.is_empty() or not is_instance_valid(_body):
		return
	var r: Dictionary = _bake.split_at(_body, _pick["a"], _pick["b"])
	if not bool(r["ok"]):
		_say("分裂失败：%s" % String(r["reason"]))
		return
	var bodies: Array = r["bodies"]
	if bodies.size() != 2:
		_say("分裂失败：拆出来的不是两台（%d）" % bodies.size())
		return
	# 账本那一半：主块沿原 id，副块拿 `#n`（§26.12 落地记录）
	var rec: Dictionary = PlayerFleet.split_record(_id, bodies[0], bodies[1])
	if not bool(rec["ok"]):
		_say("账本结算失败：%s" % String(rec["reason"]))
		return
	var ids: Array = rec["ids"]
	_id = String(ids[0])
	_select(_id)
	# `_select` 自己会写一行状态，所以"切开了"这句要放在它后面
	var msg := "已切开：%s ｜ 新载具 %s" % [String(ids[0]), String(ids[1])]
	var ds: Dictionary = PlayerFleet.deploy_state(PlayerFleet.find(String(ids[1])))
	if not bool(ds["ok"]):
		msg += " ｜ ⚠ 它不能出击：%s" % String(ds["reason"])
	elif bool(ds["paired"]):
		msg += " ｜ ⚠ 它没有核心，只能随一台带核心的载具出击"
	_say(msg)


# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	if not is_instance_valid(_body):
		return
	var xf: Transform2D = _stage.transform * _body.transform
	# 选中的两块先铺底色（一眼看出哪边是哪边）
	if not _pick.is_empty():
		var parts: Array = _pick.get("parts", [])
		for i in mini(parts.size(), 2):
			var col := C_SIDE_A if i == 0 else C_SIDE_B
			var edge := Color(col.r, col.g, col.b, 0.95)
			for m in parts[i]:
				_poly(xf * m.local_xform, m.def.polygon, col, edge)
	# 接缝点
	for s in _seams:
		var p: Vector2 = xf * s["local"]
		var col := UITheme.OK if bool(s["ok"]) else UITheme.BAD
		draw_circle(p, 5.0, col)
		draw_arc(p, 7.0, 0.0, TAU, 16, Color(col, 0.55), 1.5)
	# 选中的那条加一圈醒目的环
	if not _pick.is_empty():
		draw_arc(xf * _pick["local"], 12.0, 0.0, TAU, 24, UITheme.PICK, 2.5)
	# 受损模块：按缺口画描边（越缺越亮），选中的那块再铺一层高亮——
	# "哪儿坏了、我在修哪块"要能一眼看出来，不能只靠右侧文字列表。
	for m in _body.modules:
		if m == null or m.def == null:
			continue
		var ratio := float(m.hp) / maxf(float(m.def.hp), 0.001)
		if ratio >= 0.999:
			continue
		var mxf: Transform2D = xf * m.local_xform
		if m == _repair_target:
			_poly(mxf, m.def.polygon, Color(UITheme.PICK, 0.30), Color(UITheme.PICK, 0.95))
		var closed := PackedVector2Array()
		for p in m.def.polygon:
			closed.append(mxf * p)
		if closed.size() >= 3:
			closed.append(closed[0])
			draw_polyline(closed, Color(UITheme.BAD, 0.55 + 0.45 * (1.0 - clampf(ratio, 0.0, 1.0))), 2.0)


func _poly(xf: Transform2D, poly: PackedVector2Array, fill: Color, edge: Color) -> void:
	if poly.size() < 3:
		return
	var pts := PackedVector2Array()
	for p in poly:
		pts.append(xf * p)
	draw_colored_polygon(pts, fill)
	var closed := pts.duplicate()
	closed.append(pts[0])
	draw_polyline(closed, edge, 1.5)


# ---------------------------------------------------------------- 杂项

func _say(text: String) -> void:
	if _status != null:
		_status.text = text


func _back_to_map() -> void:
	get_tree().change_scene_to_file(STRATEGY_MAP)
