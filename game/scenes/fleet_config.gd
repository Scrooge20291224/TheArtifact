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
## 修理 / 生产的定价口（`OP_REPAIR` / `OP_PRODUCE`）：调用点不写死数字。
const CostModel = preload("res://engine/sim/rules/cost_model.gd")
## 装配模型（§23.4）：加装 / 对接的吸附与回写，与车库共用同一份。
const BuildPlan = preload("res://game/prefabs/build_plan.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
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
## 按在模块本体上时，接缝点要多近才抢走这次点击（比 `PICK_RADIUS` 小得多：
## 小件（炮塔 / 近防塔）中心离接缝只有十几像素，不这样它们永远点不到）
const SEAM_PRIORITY_RADIUS := 6.0
## 随机进化加成的显示名（键与 `EvolutionRules.BONUS_POOL` 一致，这里只翻成中文）
const BONUS_TEXT := {&"durability": "耐久", &"armor": "装甲", &"thrust": "推力",
	&"firepower": "火力", &"mobility": "机动", &"vision": "视野"}

var _bake = null
## 装配体挂在这个 Node2D 下：实例化时它是自己的坐标系，缩放/居中只改这一个节点的变换
var _stage: Node2D
var _side_scroll: ScrollContainer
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
## 进化面板：当前形态 + 各分支（N 定向 + 1 随机）
var _evolve_hint: Label
var _evolve_list: VBoxContainer

# ---------------------------------------------------------------- 装配（§26.13）
#
# 三件事共用一套"记录 → 预演 → 提交"：生产把件放进账本库存，加装把库存里的件
# 摆到**工作构图**（`_plan`）上，对接把另一台车的整组模块挪到本车空闲端口上。
# 界面上的 `_plan` 永远只是一份**工作拷贝**：提交前的任何改动都不落盘（取消 = 丢掉它）。

## 加装模式：工作构图（`BuildPlan`）非空 = 正在改。空 = 没在改。
var _plan = null
## 手上正拖着的那件：{def, xform, grab, mirror, snap}
var _held: Dictionary = {}
## 加装开始时的模块行（库存结算要比对"新增了哪些 / 拆下了哪些"）
var _install_rows: Array = []
## 进加装那一刻的库存快照：取消时按它原样退回（不靠"我记得扣过几件"这类状态）
var _stock0: Dictionary = {}
var _mouse := Vector2.ZERO
## 对接预演：{other, port_row, port_id, rows}。rows 非空 = 有预览待确认。
var _dock: Dictionary = {}
## 本车空闲端口镜像（对接时要按它算落点；加装模式下也用它画绿点）
var _dock_plan = null

var _core_pick: OptionButton
var _new_name: LineEdit
var _prod_pick: OptionButton
var _prod_quote: Label
var _stock_head: Label
var _stock_list: VBoxContainer
var _mode_label: Label
var _install_btn: Button
var _commit_btn: Button
var _cancel_btn: Button
var _dock_btn: Button
var _dock_confirm: Button
## 资源桶的显示名（只有这两个桶会出现在生产报价里）
const RES_TEXT := {"parts": "零件", "materials": "材料"}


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
	_refresh_stock()
	_refresh_quote()
	_refresh_assembly_ui()

	var all: Array = PlayerFleet.vehicles()
	if all.is_empty():
		_say("舰队里还没有载具：先在战役里拿到一艘（§26.10），再回来拆。")
	else:
		_select(String((all[0] as Dictionary).get("id", "")))


func _unhandled_input(event: InputEvent) -> void:
	# 按键走这里而不是 `_gui_input`：Control 没有键盘焦点，`_gui_input` 收不到 Key 事件。
	# 加装模式下的 H（镜像 / 变回来）必须先处理，否则会被当成"没绑定的键"吞掉。
	if _plan != null and event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_H:
			get_viewport().set_input_as_handled()
			_flip_held()
			return
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		# Esc 逐层退：先退加装 / 对接预演，再退场景（免得误按一下丢掉一次改装）
		if _plan != null:
			_cancel_install()
			return
		if not _dock.get("rows", []).is_empty():
			_cancel_dock()
			return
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
	# 左栏内容长（舰队 + 进化 + 生产 / 库存 / 加装 / 对接）：整栏可滚动，
	# 窗口小的时候也不会把按钮顶到屏幕外面去
	_side_scroll = ScrollContainer.new()
	_side_scroll.custom_minimum_size = Vector2(296.0, 560.0)
	_side_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	side.add_child(_side_scroll)
	var col := VBoxContainer.new()
	col.custom_minimum_size = Vector2(284.0, 0.0)
	col.add_theme_constant_override("separation", 6)
	_side_scroll.add_child(col)
	var head := UITheme.label(14)
	head.text = "舰队"
	col.add_child(head)
	_head = head
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(276.0, 240.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(scroll)
	_list = VBoxContainer.new()
	_list.custom_minimum_size = Vector2(268.0, 0.0)
	_list.add_theme_constant_override("separation", 4)
	scroll.add_child(_list)
	_build_evolve_ui(col)
	_build_assembly_ui(col)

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
	_say("左键点接缝（绿=能切 / 红=切不了）· 按住车上模块=改装（拿起 / 拖走 / 点一下=拆下）· Esc 返回战略图")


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


## 进化面板（构想见 `docs/IDEAS.md` §4.13）：当前形态能长成哪几种 + 每种缺什么，
## 外加一个随机选项。随机只写"可能长成哪几种、有加成"，**不写结果**——赌的就是这个不确定。
## 判定全在 `PlayerFleet.evolve_options`（账本口径，不建装配体），这里只负责显示与发指令。
func _build_evolve_ui(col: VBoxContainer) -> void:
	var head := UITheme.label(14)
	head.text = "进化"
	col.add_child(head)
	_evolve_hint = UITheme.label(12)
	_evolve_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_evolve_hint.custom_minimum_size = Vector2(268.0, 0.0)
	_evolve_hint.modulate = UITheme.DIM
	_evolve_hint.text = "—"
	col.add_child(_evolve_hint)
	_evolve_list = VBoxContainer.new()
	_evolve_list.add_theme_constant_override("separation", 4)
	col.add_child(_evolve_list)


## 装配（§26.13）：生产模块 / 新建载具 / 加装 / 对接，全在这一栏。
## 三件事都走同一套"记录 → 预演 → 提交"：这里只发指令、报原因，规则全在
## `PlayerFleet`（账本）与 `BuildPlan`（几何）里——界面不认识任何模块特例。
func _build_assembly_ui(col: VBoxContainer) -> void:
	col.add_child(HSeparator.new())
	var head := UITheme.label(14)
	head.text = "装配"
	col.add_child(head)

	# 新建载具：从**任意一颗核心**起步（用户 2026-12-18 定）
	var new_row := HBoxContainer.new()
	new_row.add_theme_constant_override("separation", 4)
	col.add_child(new_row)
	_core_pick = OptionButton.new()
	_core_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var ci := 0
	for id in ModuleDefs.ids():
		var d = ModuleDefs.get_module(id)
		if d == null or not d.is_core:
			continue
		_core_pick.add_item(ModuleDefs.label(id))
		_core_pick.set_item_metadata(ci, String(id))
		ci += 1
	new_row.add_child(_core_pick)
	var mk := Button.new()
	mk.text = "新建载具"
	mk.tooltip_text = "只造一颗核心进账本，其余件在加装里往上拼"
	mk.pressed.connect(_on_create_vehicle)
	new_row.add_child(mk)

	# 生产：报价只问 `CostModel`（面积 × 材质），这里不写数字
	var prod_row := HBoxContainer.new()
	prod_row.add_theme_constant_override("separation", 4)
	col.add_child(prod_row)
	_prod_pick = OptionButton.new()
	_prod_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var pi := 0
	for id in ModuleDefs.ids():
		var d = ModuleDefs.get_module(id)
		if d == null or d.ballistic or d.is_core:
			continue
		_prod_pick.add_item(ModuleDefs.label(id))
		_prod_pick.set_item_metadata(pi, String(id))
		pi += 1
	_prod_pick.item_selected.connect(func(_i): _refresh_quote())
	prod_row.add_child(_prod_pick)
	var pb := Button.new()
	pb.text = "生产"
	pb.pressed.connect(_on_produce)
	prod_row.add_child(pb)
	_prod_quote = UITheme.label(12)
	_prod_quote.modulate = UITheme.DIM
	_prod_quote.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_prod_quote.custom_minimum_size = Vector2(268.0, 0.0)
	col.add_child(_prod_quote)

	_stock_head = UITheme.label(13)
	col.add_child(_stock_head)
	var stock_scroll := ScrollContainer.new()
	stock_scroll.custom_minimum_size = Vector2(276.0, 132.0)
	stock_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(stock_scroll)
	_stock_list = VBoxContainer.new()
	_stock_list.custom_minimum_size = Vector2(264.0, 0.0)
	_stock_list.add_theme_constant_override("separation", 3)
	stock_scroll.add_child(_stock_list)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	col.add_child(row)
	_install_btn = Button.new()
	_install_btn.text = "加装…"
	_install_btn.custom_minimum_size = Vector2(86.0, 30.0)
	_install_btn.pressed.connect(_enter_install)
	row.add_child(_install_btn)
	_commit_btn = Button.new()
	_commit_btn.text = "提交"
	_commit_btn.custom_minimum_size = Vector2(86.0, 30.0)
	_commit_btn.disabled = true
	_commit_btn.pressed.connect(_commit_install)
	row.add_child(_commit_btn)
	_cancel_btn = Button.new()
	_cancel_btn.text = "取消"
	_cancel_btn.custom_minimum_size = Vector2(86.0, 30.0)
	_cancel_btn.disabled = true
	_cancel_btn.pressed.connect(_cancel_install)
	row.add_child(_cancel_btn)
	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 6)
	col.add_child(row2)
	_dock_btn = Button.new()
	_dock_btn.text = "对接…"
	_dock_btn.custom_minimum_size = Vector2(86.0, 30.0)
	_dock_btn.pressed.connect(_open_dock)
	row2.add_child(_dock_btn)
	_dock_confirm = Button.new()
	_dock_confirm.text = "确认对接"
	_dock_confirm.custom_minimum_size = Vector2(174.0, 30.0)
	_dock_confirm.disabled = true
	_dock_confirm.pressed.connect(_confirm_dock)
	row2.add_child(_dock_confirm)

	_mode_label = UITheme.label(12)
	_mode_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_mode_label.custom_minimum_size = Vector2(268.0, 0.0)
	_mode_label.modulate = UITheme.DIM
	_mode_label.text = "生产 → 进库存 → 点库存里的件拖着装 · 对接 = 把另一台整车接到空闲端口上"
	col.add_child(_mode_label)


## 生产报价那一行：`{parts: n, materials: m}` → "零件 32 · 材料 48"。
func _cost_text(cost: Dictionary) -> String:
	var bits := PackedStringArray()
	for k in cost.keys():
		bits.append("%s %d" % [String(RES_TEXT.get(String(k), String(k))), int(cost[k])])
	if bits.is_empty():
		return "免费"
	var text := " · ".join(bits)
	if CostModel.DEBUG_UNLIMITED:
		text += "（调试：不真扣）"
	return text


func _refresh_quote() -> void:
	if _prod_quote == null or _prod_pick == null or _prod_pick.selected < 0:
		return
	var id := String(_prod_pick.get_item_metadata(_prod_pick.selected))
	var q: Dictionary = PlayerFleet.produce_quote(StringName(id))
	_prod_quote.text = "—" if not bool(q["ok"]) else "造价：" + _cost_text(q["cost"])


## 库存列表：一件一行，点一行 = 进加装模式并拿在手上（去摆）。
func _refresh_stock() -> void:
	if _stock_list == null:
		return
	for c in _stock_list.get_children():
		_stock_list.remove_child(c)
		c.queue_free()
	var stock: Dictionary = PlayerFleet.module_stock()
	var ids: Array = stock.keys()
	ids.sort()
	var total := 0
	for id in ids:
		total += int(stock[id])
	if _stock_head != null:
		_stock_head.text = "库存 · %d 件" % total
	if ids.is_empty():
		var tip := UITheme.label(12)
		tip.modulate = UITheme.DIM
		tip.text = "（空：先在上面生产，或把别的车上的件拆下来）"
		_stock_list.add_child(tip)
		return
	for id in ids:
		var key := String(id)
		var b := Button.new()
		b.text = "%s ×%d" % [ModuleDefs.label(StringName(key)), int(stock[key])]
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.tooltip_text = "点一下就开始加装：这件会跟着鼠标走，靠近绿点自动吸附"
		b.pressed.connect(_hold_from_stock.bind(key))
		_stock_list.add_child(b)


## 生产一件 → 进库存（失败只说原因，不改任何状态）。
func _on_produce() -> void:
	if _prod_pick == null or _prod_pick.selected < 0:
		return
	var id := StringName(String(_prod_pick.get_item_metadata(_prod_pick.selected)))
	var r: Dictionary = PlayerFleet.produce_module(id)
	if bool(r["ok"]):
		_say("生产了 1 件 %s（%s）" % [ModuleDefs.label(id), _cost_text(r.get("cost", {}))])
	else:
		_say("生产失败：%s" % String(r["reason"]))
	_refresh_stock()


## 新建一台只有核心的载具，然后直接进加装模式往上拼。
func _on_create_vehicle() -> void:
	if _core_pick == null or _core_pick.selected < 0:
		return
	var core := StringName(String(_core_pick.get_item_metadata(_core_pick.selected)))
	var r: Dictionary = PlayerFleet.create_vehicle("", core)
	if not bool(r["ok"]):
		_say("新建失败：%s" % String(r["reason"]))
		return
	_select(String(r["id"]))
	_say("已新建 %s（一颗 %s）——点「加装…」或库存里的件往上拼"
		% [String(r["id"]), ModuleDefs.label(core)])
	_enter_install()


## 装配按钮的可用状态：没选车 / 车没实例化 / 正在改 / 正在预演对接，各不一样。
func _refresh_assembly_ui() -> void:
	var has := not _id.is_empty() and is_instance_valid(_body)
	if _install_btn != null:
		_install_btn.disabled = not has or _plan != null
	if _commit_btn != null:
		_commit_btn.disabled = _plan == null
	if _cancel_btn != null:
		_cancel_btn.disabled = _plan == null
	if _dock_btn != null:
		_dock_btn.disabled = not has or _plan != null
	if _dock_confirm != null:
		# 有预演好的模块行才让按（曾经写反：准备好反而被禁用，等于"对接设置完就按不动"）
		_dock_confirm.disabled = (_dock.get("rows", []) as Array).is_empty()
	if _mode_label != null and _plan == null and _dock.is_empty():
		_mode_label.text = "生产 → 进库存 → 点库存里的件拖着装 · 对接 = 把另一台整车接到空闲端口上"


## 重摆进化面板。选中的车不是养成型（没有学习型 AI）就只写一句原因，不摆按钮。
func _refresh_evolve() -> void:
	if _evolve_list == null:
		return
	for c in _evolve_list.get_children():
		_evolve_list.remove_child(c)
		c.queue_free()
	if _id.is_empty():
		_evolve_hint.text = "—"
		return
	var opt: Dictionary = PlayerFleet.evolve_options(_id)
	if not bool(opt["ok"]):
		_evolve_hint.text = String(opt["reason"])
		return
	var mats := PackedStringArray()
	var counts: Dictionary = opt["materials"]
	for k in counts.keys():
		mats.append("%s %d" % [PlayerFleet.material_label(k), int(counts[k])])
	_evolve_hint.text = "当前形态：%s\n外挂素材：%s" % [String(opt["form_label"]),
		"—" if mats.is_empty() else " · ".join(mats)]
	# 车没实例化出来（老存档缺快照）就没有真装配体可换壳，只能看不能按
	var usable := is_instance_valid(_body)
	for b in opt["branches"]:
		var btn := Button.new()
		btn.text = _branch_text(b)
		btn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		btn.custom_minimum_size = Vector2(264.0, 0.0)
		btn.disabled = not bool(b["ready"]) or not usable
		btn.pressed.connect(_on_evolve.bind(String(b["id"])))
		_evolve_list.add_child(btn)
	var rnd: Dictionary = opt["random"]
	var rbtn := Button.new()
	rbtn.text = "随机进化（+%.0f%% 有界加成）" % (float(rnd["bonus"]) * 100.0)
	rbtn.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rbtn.custom_minimum_size = Vector2(264.0, 0.0)
	rbtn.disabled = not bool(rnd["ready"]) or not usable
	rbtn.pressed.connect(_on_evolve.bind(""))
	_evolve_list.add_child(rbtn)
	var forms := PackedStringArray()
	for l in (rnd["labels"] as Array):
		forms.append(String(l))
	if forms.is_empty():
		return
	var tip := UITheme.label(11)
	tip.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	tip.custom_minimum_size = Vector2(264.0, 0.0)
	tip.modulate = UITheme.DIM
	tip.text = "可能长成：%s（结果不预告）" % " / ".join(forms)
	_evolve_list.add_child(tip)


## 一条分支的按钮文字："突击型（耗 武器 2 · 100%）" / "重装型（耗 装甲 2 · 缺 装甲 2）"。
func _branch_text(b: Dictionary) -> String:
	var need := PackedStringArray()
	var req: Dictionary = b["requires"]
	for k in req.keys():
		need.append("%s %d" % [PlayerFleet.material_label(k), int(req[k])])
	var cost := "免费" if need.is_empty() else "耗 " + " · ".join(need)
	if bool(b["ready"]):
		return "%s（%s · 100%%）" % [String(b["label"]), cost]
	return "%s（%s · %s）" % [String(b["label"]), cost, String(b["reason"])]


## 执行进化。`branch_id` 为空 = 随机（在满足条件的分支里抽一条，带永久加成）。
## 进化会改写这台车的模块集合，所以结束后**重新按账本实例化**一次（同一条预览/实战路）。
func _on_evolve(branch_id: String) -> void:
	if not is_instance_valid(_body) or _id.is_empty():
		return
	var r: Dictionary = PlayerFleet.evolve(_id, _body, _bake, branch_id)
	if not bool(r["ok"]):
		_say("进化失败：%s" % String(r["reason"]))
		_refresh_evolve()
		return
	var msg := "%s 长成 %s" % [_id, String(r.get("form_label", r["form"]))]
	if bool(r["random"]):
		var parts := PackedStringArray()
		var bonus: Dictionary = r["bonus"]
		for k in bonus.keys():
			parts.append("%s ×%.2f" % [String(BONUS_TEXT.get(StringName(String(k)), String(k))),
				float(bonus[k])])
		msg += " ｜ 随机 · 永久加成 %s" % " · ".join(parts)
	if int(r["consumed"]) > 0:
		msg += " ｜ 吸收 %d 件素材" % int(r["consumed"])
	_select(_id)
	_say(msg)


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
	if _side_scroll != null:
		_side_scroll.custom_minimum_size.y = maxf(vp.y - 60.0, 240.0)
	# 窗口大小变了要重新量一次车（否则缩放还按旧尺寸算，车会顶出画布）
	if _plan != null:
		_fit_plan()
	elif is_instance_valid(_body):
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
	var lead := 0
	var escort := 0
	var blocked := 0
	for v in all:
		var vid := String((v as Dictionary).get("id", ""))
		var st: Dictionary = PlayerFleet.stats(v)
		var ds: Dictionary = PlayerFleet.deploy_state(v)
		if bool(ds["leader"]):
			lead += 1
		if bool(ds["escort"]):
			escort += 1
		if not bool(ds["ok"]):
			blocked += 1
		var cr: Dictionary = PlayerFleet.cruise_of(v)
		var speed := "∞" if not bool(cr["known"]) else "%.2f 格/秒" % float(cr["cells_per_s"])
		var tag := "核 %d" % int(st["cores"])
		if int(st["wireless"]) > 0:
			tag += " · 无线 %d" % int(st["wireless"])
		# 出击角色（§26.12）：有核 = 能当队长（玩家驾驶，一趟只能一台）；
		# 有无线 = 能当僚机；都没有 = 打感叹号。**都不影响分裂**，所以只改文案，不禁用这一行。
		var carrier := String((v as Dictionary).get("carrier", ""))
		if bool(ds["carried"]):
			tag += " · 搭载于 %s（跟着它出击）" % carrier
		elif bool(ds["leader"]):
			# 有核 = 只能当队长（带核的车自己就是控制根，不能被遥控配对）；原因写在 deploy_state 里
			tag += " · ⚠ " + String(ds["reason"])
		elif bool(ds["escort"]):
			tag += " · ⚠ 只能当僚机（没核心）"
		else:
			tag = "⚠ 不能出击（无核也无无线）"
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
		elif not bool(ds["escort"]):
			b.modulate = Color(1.0, 0.90, 0.72)
		_list.add_child(b)
	if _head != null:
		_head.text = "舰队 · %d 台（能当队长 %d / 能当僚机 %d / 不能出击 %d）" % [
			all.size(), lead, escort, blocked]


# ---------------------------------------------------------------- 选车与实例化

func _select(id: String) -> void:
	_id = id
	_pick = {}
	# 换车 = 丢掉上一台的工作构图与对接预览（工作拷贝永远不跨车）
	_plan = null
	_held = {}
	_install_rows = []
	_dock = {}
	_dock_plan = null
	_refresh_list()
	_clear_stage()
	var body: AssemblyBody = PlayerFleet.instantiate(_bake, id)
	if body == null:
		_seams = []
		_say("%s 没有模块快照，实例化不了（老存档需要先测一次）" % id)
		_preview_label.text = "—"
		_confirm.disabled = true
		_refresh_repair()
		_refresh_evolve()
		_refresh_assembly_ui()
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
	_refresh_evolve()
	_refresh_stock()
	_refresh_assembly_ui()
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
	# 加装模式接管全部鼠标 / 键盘：这一屏的"点接缝"在改装时没有意义
	if _plan != null:
		_install_input(event)
		return
	# 对接预演未确认时，先别让点接缝把预览清掉（Esc / 确认 / 取消三选一）
	if not _dock.get("rows", []).is_empty():
		return
	if not (event is InputEventMouseButton) or event.button_index != MOUSE_BUTTON_LEFT \
			or not event.pressed:
		return
	if not is_instance_valid(_body):
		return
	var found := _nearest_seam(event.position)
	var probe: Transform2D = _stage.transform * _body.transform
	var local: Vector2 = probe.affine_inverse() * event.position
	var inside := false
	for m in _body.modules:
		# 多边形是**模块自己**的局部坐标；手点的是装配体坐标，先换进去再判
		if Geometry2D.is_point_in_polygon(
				(m.local_xform as Transform2D).affine_inverse() * local, m.def.polygon):
			inside = true
			break
	if not found.is_empty():
		# 点在模块本体上时，**模块优先**：接缝点要贴得很近（`SEAM_PRIORITY_RADIUS`）才抢。
		# 用户 2026-12-18 实测："车尾近防炮长按没反应"——近防塔 26×26，中心离接缝只有十几像素，
		# 按老逻辑（接缝半径 18）永远被判成"点接缝"，小件根本抓不起来。
		var seam_at: Vector2 = probe * Vector2(found["local"])
		if not inside or seam_at.distance_to(event.position) <= SEAM_PRIORITY_RADIUS:
			_pick = found
			_show_preview()
			return
	# 没点到接缝（或那块模块不让），但按在了车上某块模块上 = **直接进改装并拿起它**。
	# 用户 2026-12-18 实测："车尾近防炮长按没反应"——原来必须先去左栏点「加装…」，
	# 而这个屏最自然的动作就是直接按住车上的件。按钮还在，但不再是唯一入口。
	_begin_install_grab(event.position, probe)


## 从普通视图直接抓起一块：先在旧画布变换里判定点了哪块，再进加装模式。
## 判定用**旧变换**（`probe`），因为进加装会按构图重新 fit 一次，坐标会轻微变化。
func _begin_install_grab(screen: Vector2, probe: Transform2D) -> void:
	if not is_instance_valid(_body):
		return
	var local: Vector2 = probe.affine_inverse() * screen
	var hit := false
	for m in _body.modules:
		if Geometry2D.is_point_in_polygon(
				(m.local_xform as Transform2D).affine_inverse() * local, m.def.polygon):
			hit = true
			break
	if not hit:
		_pick = {}
		_preview_label.text = "点一条接缝看预览"
		_confirm.disabled = true
		queue_redraw()
		return
	_mouse = screen
	_enter_install()
	if _plan == null:
		return
	var i: int = _plan.index_at(local)
	if i < 0:
		return
	if _plan.items.size() <= 1:
		_say("最后一块不能拆——拆完就不是一台车了")
		return
	var it: Dictionary = _plan.items[i]
	var grab_local: Vector2 = (it.xform as Transform2D).affine_inverse() * local
	_plan.remove_at(i)
	_held = {"def": it.def, "xform": it.xform, "grab": grab_local,
		"mirror": it.def.mirror_axis, "from_stock": false, "press": screen}
	_update_held()
	_refresh_install_hint()
	queue_redraw()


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
		if ModuleAbility.param_value(m.def, "bank_size") > 0 and m.is_live():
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
	elif bool(ds["leader"]):
		msg += " ｜ ⚠ 它只能当队长：%s" % String(ds["reason"])
	elif not bool(ds["leader"]):
		msg += " ｜ ⚠ 它没有核心：只能当僚机（要跟一台带核的队长一起出击）"
	_say(msg)


# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	if _plan != null:
		_draw_plan()
		return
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
	# 对接预演：另一台整车按算好的位姿画成橙色（提交前只是画，账本没动）
	for r in _dock.get("rows", []):
		if not (r is Dictionary):
			continue
		var ddef = PlayerFleet.module_def_of_row(r)
		if ddef == null:
			continue
		_poly(xf * BuildPlan.xform_of_row(r), ddef.polygon, C_SIDE_B,
			Color(0.95, 0.62, 0.30, 0.95))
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


# ---------------------------------------------------------------- 加装（§26.13）

## 屏幕坐标 → 工作构图坐标。加装时 `_stage` 的变换就是"构图 → 屏幕"，直接反解。
func _plan_point(screen: Vector2) -> Vector2:
	return _stage.transform.affine_inverse() * screen


## 进加装模式：把记录的模块行装进工作构图，车身隐藏（改由 `_draw_plan` 画）。
## **不写盘**：所有改动只活在这份 `_plan` 里，提交才回写账本（取消 = 丢掉它）。
func _enter_install() -> void:
	if _plan != null:
		return
	if _id.is_empty() or not is_instance_valid(_body):
		_say("这台车还没实例化出来（老存档缺模块快照），先测一次再来改装")
		return
	var rec: Dictionary = PlayerFleet.find(_id)
	if rec.is_empty():
		return
	_cancel_dock(true)
	_install_rows = (rec.get("modules", []) as Array).duplicate(true)
	_stock0 = PlayerFleet.module_stock()
	_plan = BuildPlan.new()
	_plan.load_rows(_install_rows, func(r): return PlayerFleet.module_def_of_row(r))
	if _plan.items.is_empty():
		_plan = null
		_say("这台车没有可摆的模块")
		return
	_body.visible = false
	_seams = []
	_pick = {}
	_confirm.disabled = true
	_held = {}
	_fit_plan()
	_refresh_assembly_ui()
	_preview_label.text = "正在改装：提交前不落盘"
	_refresh_install_hint()
	_say("加装中：左键点车上模块=拆下（回库存）· 按住拖=挪位置 · 点库存件=拿起 · 提交才写账本\n拆到一块不剩 = 整台车退役（非核心件回收、核心销毁，载具移出舰队）")
	queue_redraw()


## 加装中的说明行：实时写出"新增几件 / 拆下几件"（库存是即时结算的，所以这几句就是真的）
func _refresh_install_hint() -> void:
	if _mode_label == null or _plan == null:
		return
	var before := _count_by_def(_install_rows)
	var after := _count_by_def(_plan.rows())
	var added := 0
	var removed := 0
	for id in after.keys():
		var n := int(after[id]) - int(before.get(id, 0))
		if n > 0:
			added += n
	for id in before.keys():
		var m := int(before[id]) - int(after.get(id, 0))
		if m > 0:
			removed += m
	_mode_label.text = "改装中：新增 %d 件 · 拆下 %d 件（库存已实时结算）\n滚轮转 15° · H 镜像 · 只能对准端口（没有接口的件装不上）· Esc 取消（库存退回）" % [added, removed]


## 工作构图缩放到画布：中心对齐、边距固定（与 `_fit_stage` 同一条口径，只是量的是构图）。
func _fit_plan() -> void:
	if _plan == null:
		return
	var b: Rect2 = _plan.bounds()
	if b.size.x <= 0.0 or b.size.y <= 0.0:
		return
	var canvas := _canvas_rect()
	var avail := (canvas.size - Vector2(48.0, 48.0)).max(Vector2(32.0, 32.0))
	var s := minf(minf(avail.x / b.size.x, avail.y / b.size.y), 1.4)
	s = maxf(s, 0.02)
	_stage.scale = Vector2(s, s)
	_stage.position = canvas.get_center() - b.get_center() * s


## 退出加装界面（提交与取消都走这里）：回到"冻结装配体 + 接缝点"那一套。
func _exit_install_ui() -> void:
	_plan = null
	_held = {}
	_install_rows = []
	if is_instance_valid(_body):
		_body.visible = true
	_fit_stage()
	_preview_label.text = "点一条接缝看预览"
	_refresh_assembly_ui()
	queue_redraw()


func _cancel_install() -> void:
	if _plan == null:
		return
	# 取消 = 库存按进加装那一刻的快照原样退回（扣过、退过的都抹平）
	_restore_stock()
	_exit_install_ui()
	_rebuild_seams()
	_refresh_stock()
	_say("已取消改装（账本没动，库存已退回）")


## 库存回到 `_stock0`：逐 id 补齐差额。**取消走这一条**，
## 所以"扣过几件 / 退过几件"不需要任何额外记账，快照就是答案。
func _restore_stock() -> void:
	var now: Dictionary = PlayerFleet.module_stock()
	var ids := {}
	for k in _stock0.keys():
		ids[String(k)] = true
	for k in now.keys():
		ids[String(k)] = true
	for id in ids.keys():
		var want := int(_stock0.get(id, 0))
		var cur := int(now.get(id, 0))
		if want > cur:
			PlayerFleet.add_module_stock(StringName(id), want - cur, false)
		elif want < cur:
			PlayerFleet.take_module_stock(StringName(id), cur - want, false)
	PlayerFleet.save()


## 提交：工作构图整份写回账本（`set_rows` 一次替换，不逐块打补丁）。
## **库存不再在这里结算**——拿起库存件时就扣、拆下时就退（见 `_hold_from_stock` /
## `_drop_held`），所以提交前后库存款额本来就一致；这里再算一遍只会重复扣。
func _commit_install() -> void:
	if _plan == null:
		return
	if not _held.is_empty():
		_drop_held()  # 手上还拿着：能吸上就落位，吸不上按拆下处理（已即时退库存）
	var rows: Array = _plan.rows()
	var r: Dictionary = PlayerFleet.set_rows(_id, rows)
	if not bool(r["ok"]):
		_say("提交失败：%s" % String(r["reason"]))
		return
	var n := int(r["modules"])
	_exit_install_ui()
	_refresh_stock()
	_select(_id)
	_say("已提交：%s 现在 %d 块（库存已按改装结算）" % [_id, n])


## 模块行按 def id 计数（只数还活着的）。
func _count_by_def(rows: Array) -> Dictionary:
	var out := {}
	for r in rows:
		if not (r is Dictionary) or not bool((r as Dictionary).get("alive", true)):
			continue
		var id := String((r as Dictionary).get("def", ""))
		out[id] = int(out.get(id, 0)) + 1
	return out


## 点库存里的件：进加装模式，**当场从库存扣掉一件**，再把这一件拿在手上。
## 即扣即见——玩家不用等提交才知道扣没扣；放不上去 / 拆下来就退回（`_drop_held`）。
func _hold_from_stock(id: String) -> void:
	if _plan == null:
		_enter_install()
	if _plan == null:
		return
	var key := StringName(id)
	if not _held.is_empty():
		_drop_held()
	var t: Dictionary = PlayerFleet.take_module_stock(key, 1)
	if not bool(t["ok"]):
		_say("库存里没有 %s 了（先生产，或从别的车拆）" % ModuleDefs.label(key))
		return
	PlayerFleet.save()
	_refresh_stock()
	var def = ModuleDefs.get_module(key)
	if def == null:
		PlayerFleet.add_module_stock(key, 1)  # 取不出定义就把件退回去
		_refresh_stock()
		return
	_held = {"def": def, "xform": Transform2D(0.0, _plan_point(_mouse)),
		"grab": Vector2.ZERO, "mirror": &"", "from_stock": true, "press": _mouse}
	_update_held()
	queue_redraw()


## 从车上抓起一块（左键点住）——几何上不再重合，端口自然空出来。
## `from_stock = false` + `press`：松手时用来区分"点一下（拆下）"与"拖开（挪位置）"。
## `last` = 抓起后这台车一块不剩 → 松手时回收这块、并把载具从舰队移除（见 `_recycle_vehicle_with`）。
func _grab_at_point(screen: Vector2) -> void:
	if _plan == null:
		return
	var i: int = _plan.index_at(_plan_point(screen))
	if i < 0:
		return
	var it: Dictionary = _plan.items[i]
	var local: Vector2 = (it.xform as Transform2D).affine_inverse() * _plan_point(screen)
	_plan.remove_at(i)
	_held = {"def": it.def, "xform": it.xform, "grab": local, "mirror": it.def.mirror_axis,
		"from_stock": false, "press": screen, "last": (_plan.items as Array).is_empty()}
	_update_held()
	queue_redraw()


## 右键点车上的一块 = 直接拆下（不用拖）。拆下的件立刻回库存，并当场刷新列表。
## 拆到一块不剩时整台车退役（最后一块回收 / 核心销毁，见 `_recycle_vehicle_with`）。
func _detach_at(screen: Vector2) -> void:
	if _plan == null:
		return
	var i: int = _plan.index_at(_plan_point(screen))
	if i < 0:
		return
	var it: Dictionary = _plan.items[i]
	_plan.remove_at(i)
	if (_plan.items as Array).is_empty():
		_recycle_vehicle_with(it.def)
		return
	var back: Dictionary = _return_or_destroy(it.def)
	_refresh_stock()
	if bool(back["core"]):
		_say("已拆下核心 %s：当场销毁（核心不进库存）——车上还剩 %d 块"
			% [ModuleDefs.label(it.def.id), (_plan.items as Array).size()])
	else:
		_say("已拆下 %s（回库存，库存 %d 件）" % [
			ModuleDefs.label(it.def.id), int(back.get("count", 0))])
	_refresh_install_hint()
	queue_redraw()


## 拆下来的件去哪（用户 2026-12-19 定）：**核心一律当场销毁**——核是"谁在开这台车"的根，
## 不流通（回收一堆核等于白送驾驶权）；其它模块回收进库存。
## 载具**不因丢核而消失**：只有模块数归零才算这台车退役（见 `_recycle_vehicle_with`）。
## 返回 `{core: bool, count: int}`（`count` = 回收后的库存件数）。
func _return_or_destroy(def) -> Dictionary:
	if def != null and bool(def.is_core):
		return {"core": true, "count": 0}
	if def == null:
		return {"core": false, "count": 0}
	var back: Dictionary = PlayerFleet.add_module_stock(def.id, 1, false)
	PlayerFleet.save()
	return {"core": false, "count": int(back.get("count", 0))}


## 最后一块离开车身 = 这台车不再是一台载具（用户 2026-12-18 定，不再有"最后一块不能拆"的特例）：
##   * **核心件直接销毁**——核心是"这台车是谁"的根，核不流通（回收一堆核 = 白送驾驶权）；
##   * 其它模块**回收进库存**；
##   * 整台载具从舰队移除（`PlayerFleet.remove` 会顺带把搭载它的货卸下），界面回到"没选车"。
func _recycle_vehicle_with(def) -> void:
	var id := _id
	var is_core: bool = def != null and bool(def.is_core)
	var label := "—"
	if def != null:
		label = ModuleDefs.label(def.id)
	var g: Dictionary = _return_or_destroy(def)
	var stocked := int(g.get("count", 0))
	PlayerFleet.remove(id)   # 自己落盘
	_plan = null
	_held = {}
	_install_rows = []
	_refresh_stock()
	_select("")
	_refresh_stock()
	if is_core:
		_say("最后一块是核心 %s：已销毁（核不回收）｜%s 已从舰队移除" % [label, id])
	else:
		_say("最后一块 %s 已回收（库存 %d 件）｜%s 已从舰队移除" % [label, stocked, id])


## 手上的件跟着鼠标走，并算一次吸附（判据在 `BuildPlan.snap`，与车库共用）。
## **只认端口**：对接必须有裸露在外的接口，接触不算连接（见 DESIGN §26.14.8）。
func _update_held() -> void:
	if _held.is_empty() or _plan == null:
		return
	var snap: Dictionary = _plan.snap(_held.def, _held.xform, _plan_point(_mouse),
		BuildPlan.SNAP_DIST, _held.get("mirror", &""))
	if snap.is_empty():
		_held.erase("snap")
		return
	_held.def = snap["def"]
	_held["mirror"] = snap["mirror"]
	_held["snap"] = snap


## 松手：吸上了就落位；吸不上（或要求拆下）就**退回库存**。
## "拆下"与"拿起来又放不回去"走同一条路——玩家不会平白丢一件。
func _drop_held(force_discard := false) -> void:
	if _held.is_empty() or _plan == null:
		_held = {}
		return
	var snap = null if force_discard else _held.get("snap")
	if snap != null:
		var def = snap["def"]
		_plan.add(def, snap["xform"], PlayerFleet.make_row(def, snap["xform"]))
		_held = {}
		_refresh_install_hint()
		queue_redraw()
		return
	# 手上这最后一块一松手，车身就一块不剩了 → 整台车退役（件回收 / 核心销毁 + 移出舰队）
	if bool(_held.get("last", false)):
		_recycle_vehicle_with(_held.def)
		return
	# 没吸上端口就没装上：**接触不算对接**（对接必须有裸露在外的接口）。
	# 从库存拿起来的件放不回去 → 退回库存；**从车上拆下来的核心 → 当场销毁**，其它 → 回库存。
	var was_stock := bool(_held.get("from_stock", false))
	var left: int = (_plan.items as Array).size()
	var g: Dictionary
	if was_stock:
		var back: Dictionary = PlayerFleet.add_module_stock(_held.def.id, 1, false)
		PlayerFleet.save()
		g = {"core": false, "count": int(back.get("count", 0))}
	else:
		g = _return_or_destroy(_held.def)
	_refresh_stock()
	if was_stock:
		_say("放不上去：没对准接口（已退回库存 %d 件）" % int(g.get("count", 0)))
	elif bool(g["core"]):
		_say("已拆下核心 %s：当场销毁（核心不进库存）——车上还剩 %d 块"
			% [ModuleDefs.label(_held.def.id), left])
	else:
		_say("已拆下 %s（回库存，库存 %d 件）" % [
			ModuleDefs.label(_held.def.id), int(g.get("count", 0))])
	_held = {}
	_refresh_install_hint()
	queue_redraw()

## H：镜像 / 变回来。翻哪个轴由吸附那一刻算（§23.8），这里只决定"要不要镜像"。
func _flip_held() -> void:
	if _held.is_empty():
		return
	var want: StringName = &"" if not String(_held.get("mirror", &"")).is_empty() else &"y"
	var d = ModuleDefs.get_module(_held.def.id, {}, -1, want)
	if d == null:
		return
	_held.def = d
	_held["mirror"] = want
	_update_held()
	queue_redraw()


func _install_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_mouse = event.position
		if not _held.is_empty():
			var xf: Transform2D = _held.xform
			xf.origin = _plan_point(_mouse) - Vector2(_held.grab).rotated(xf.get_rotation())
			_held.xform = xf
			_update_held()
			queue_redraw()
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				if _held.is_empty():
					_grab_at_point(event.position)
			elif not _held.is_empty():
				# 点一下（几乎没动）= 拆下回库存；按住拖开 = 挪位置（松手再按吸附落位）
				var press: Vector2 = _held.get("press", event.position)
				var from_stock := bool(_held.get("from_stock", false))
				if not from_stock and event.position.distance_to(press) < 6.0:
					_drop_held(true)
				else:
					_drop_held()
		elif event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			# 右键：手上拿着就放回库存；空手就拆下鼠标下那块
			if not _held.is_empty():
				_drop_held(true)
			else:
				_detach_at(event.position)
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
			if not _held.is_empty():
				_held.xform = BuildPlan.rotated(_held.xform, BuildPlan.ROT_STEP)
				_update_held()
				queue_redraw()
		elif event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			if not _held.is_empty():
				_held.xform = BuildPlan.rotated(_held.xform, -BuildPlan.ROT_STEP)
				_update_held()
				queue_redraw()


## 画工作构图：车身 + 绿点（空闲端口）+ 手上的件（吸上=预览位姿，没吸上=半透明）。
func _draw_plan() -> void:
	var xf: Transform2D = _stage.transform
	for it in _plan.items:
		var fill: Color = it.def.color
		fill.a = 0.85
		_poly(xf * (it.xform as Transform2D), it.def.polygon, fill, Color(1.0, 1.0, 1.0, 0.5))
	for f in _plan.free_ports():
		var at: Vector2 = xf * (f["pos"] as Vector2)
		draw_circle(at, 4.0, Color(0.35, 0.9, 0.55, 0.95))
		draw_line(at, at + (f["normal"] as Vector2) * 12.0, Color(0.35, 0.9, 0.55, 0.6), 1.5)
	if _held.is_empty():
		return
	var snap = _held.get("snap")
	var hx: Transform2D = snap["xform"] if snap != null else _held.xform
	var hf: Color = _held.def.color
	hf.a = 0.65 if snap != null else 0.4
	# 吸上了画绿边，没吸上画黄边——玩家不用猜这一下算不算数
	_poly(xf * hx, _held.def.polygon, hf,
		Color(0.45, 1.0, 0.60, 0.95) if snap != null else Color(1.0, 0.85, 0.30, 0.95))
	for p in _held.def.ports:
		draw_circle(xf * (hx * p.pos), 3.0, Color(1.0, 0.82, 0.25, 0.9))


# ---------------------------------------------------------------- 对接（§26.13）

## 对接 = 分裂的逆操作：另一台车整组模块刚体搬迁，接到本车的空闲端口上，然后并进同一条记录。
## 三步选（对方车 → 对方端口 → 本车空闲端口）是因为**落点由端口对唯一决定**，
## 不需要玩家拖；预览先画出来，确认才写账本。
func _open_dock() -> void:
	if _plan != null or _id.is_empty() or not is_instance_valid(_body):
		return
	var menu := PopupMenu.new()
	add_child(menu)
	var idx := 0
	for v in PlayerFleet.vehicles():
		var oid := String((v as Dictionary).get("id", ""))
		if oid == _id:
			continue
		if (v.get("modules", []) as Array).is_empty():
			continue
		menu.add_item("%s（%d 块）" % [oid, (v["modules"] as Array).size()], idx)
		menu.set_item_metadata(idx, oid)
		idx += 1
	if idx == 0:
		menu.queue_free()
		_say("没有可以对接的第二台载具（对方要有模块快照）")
		return
	menu.id_pressed.connect(func(i: int):
		var oid := String(menu.get_item_metadata(i))
		menu.queue_free()
		_pick_dock_port(oid))
	menu.popup_hide.connect(menu.queue_free)
	var p: Vector2 = _dock_btn.global_position + Vector2(0.0, _dock_btn.size.y)
	menu.position = Vector2i(int(p.x), int(p.y))
	menu.popup()


## 第二步：选对方车上要插进来的那个端口。行下标按"活着模块的顺序"数，
## 与 `BuildPlan.mated_rows` 的编号口径一致。
func _pick_dock_port(other_id: String) -> void:
	var rec: Dictionary = PlayerFleet.find(other_id)
	var rows: Array = rec.get("modules", [])
	var menu := PopupMenu.new()
	add_child(menu)
	var idx := 0
	var live := -1
	for r in rows:
		if not (r is Dictionary) or not bool((r as Dictionary).get("alive", true)):
			continue
		live += 1
		var ddef = PlayerFleet.module_def_of_row(r)
		if ddef == null:
			continue
		for p in ddef.ports:
			menu.add_item("%s 的 %s 口" % [_short_id(ddef.id), String(p.id)], idx)
			menu.set_item_metadata(idx, {"row": live, "port": String(p.id)})
			idx += 1
	if idx == 0:
		menu.queue_free()
		_say("%s 上没有端口，接不上" % other_id)
		return
	menu.id_pressed.connect(func(i: int):
		var meta: Dictionary = menu.get_item_metadata(i)
		menu.queue_free()
		_pick_dock_slot(other_id, int(meta["row"]), StringName(String(meta["port"]))))
	menu.popup_hide.connect(menu.queue_free)
	var p2: Vector2 = _dock_btn.global_position + Vector2(0.0, _dock_btn.size.y)
	menu.position = Vector2i(int(p2.x), int(p2.y))
	menu.popup()


## 第三步：选本车要接在哪个空闲端口上，然后**预演**（不提交）。
func _pick_dock_slot(other_id: String, port_row: int, port_id: StringName) -> void:
	var rec: Dictionary = PlayerFleet.find(_id)
	_dock_plan = BuildPlan.new()
	_dock_plan.load_rows(rec.get("modules", []), func(r): return PlayerFleet.module_def_of_row(r))
	var menu := PopupMenu.new()
	add_child(menu)
	var idx := 0
	for f in _dock_plan.free_ports():
		var owner_def = _dock_plan.items[int(f["index"])].def
		menu.add_item("接到 %s 的 %s 口" % [_short_id(owner_def.id), String(f["port"].id)], idx)
		menu.set_item_metadata(idx, f)
		idx += 1
	if idx == 0:
		menu.queue_free()
		_say("本车没有空闲端口：先拆一件，或直接对接到别的车")
		return
	menu.id_pressed.connect(func(i: int):
		var slot: Dictionary = menu.get_item_metadata(i)
		menu.queue_free()
		_preview_dock(other_id, port_row, port_id, slot))
	menu.popup_hide.connect(menu.queue_free)
	var p: Vector2 = _dock_btn.global_position + Vector2(0.0, _dock_btn.size.y)
	menu.position = Vector2i(int(p.x), int(p.y))
	menu.popup()


## 预演：算好整组模块的位姿并画成橙色。账本一行不动（先预演、后提交）。
func _preview_dock(other_id: String, port_row: int, port_id: StringName, slot: Dictionary) -> void:
	var other: Dictionary = PlayerFleet.find(other_id)
	var res: Dictionary = BuildPlan.mated_rows(other.get("modules", []),
		func(r): return PlayerFleet.module_def_of_row(r), port_row, port_id,
		slot["pos"], slot["normal"])
	if not bool(res["ok"]):
		_say("接不上：%s" % String(res["reason"]))
		return
	_dock = {"other": other_id, "rows": res["rows"], "slot": slot}
	_dock_confirm.disabled = false
	_refresh_assembly_ui()
	_preview_label.text = "对接预览：\n%s 整台（橙色）接到本车空闲端口\n确认后对方从舰队删除" % other_id
	_say("对接预览已就绪——点「确认对接」才写账本")
	queue_redraw()


func _confirm_dock() -> void:
	if _dock.get("rows", []).is_empty():
		return
	var rec: Dictionary = PlayerFleet.find(_id)
	var rows: Array = (rec.get("modules", []) as Array).duplicate(true)
	for r in _dock["rows"]:
		rows.append(r)
	var other := String(_dock["other"])
	var r: Dictionary = PlayerFleet.merge_records(_id, other, rows)
	if not bool(r["ok"]):
		_say("对接失败：%s" % String(r["reason"]))
		return
	_cancel_dock(true)
	_select(_id)
	_say("已对接：%s 并进 %s（现在 %d 块）" % [other, _id, int(r["modules"])])


func _cancel_dock(silent := false) -> void:
	var had: bool = not (_dock.get("rows", []) as Array).is_empty()
	_dock = {}
	_dock_plan = null
	if _dock_confirm != null:
		_dock_confirm.disabled = true
	if had and not silent:
		_preview_label.text = "点一条接缝看预览"
		_say("已取消对接（账本没动）")
	queue_redraw()
	_refresh_assembly_ui()
