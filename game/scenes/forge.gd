extends Control

## 锻造间（DESIGN §24 · 实验版）：玩家自己造零件。
##
## 与装配台的分工：装配台是"用现成零件拼车"，锻造间是"造零件"。产物是
## `data/forged/<名字>.json`（一条模块定义），写完就出现在装配间托盘里。
##
## 交互（全部在画布上，左侧只有按钮）：
##   * 画形状：左键逐点；点回起点或回车闭合。**凹角画的时候就绷直**（§24.1），
##     自交的那条边标红、闭合与锻造都会被挡住；
##   * 功能：点左侧功能按钮 → 出现一个固定半径的圆，整圆必须落在形状里、
##     且不与别的圆相交；拖动改位置，右键删；
##   * 端口：闭合后点边缘一点 → 从质心打一条射线，存**角度**（与 §23.2 同一套）；
##   * 正向：拖黄箭头定方向。保存时形状与端口一起转到局部 +X（§24.2），
##     所以数据里没有"方向"这个字段，引擎一行不改。
##
## 圆心**不参与运行时**：它只回答"这个功能放不放得进去"。功能一律按模块中心 + 正向
## 工作（§24.3），所以这块零件装到车上时不需要玩家再为每个功能调位置。

const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ForgeRules = preload("res://game/prefabs/forge_rules.gd")
const ForgeSymmetry = preload("res://game/prefabs/forge_symmetry.gd")
const ForgeFile = preload("res://game/prefabs/forge_file.gd")
const ArtifactMaterialsScript = preload("res://game/prefabs/artifact_materials.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

## 拾取半径（屏幕像素）：顶点/端口/功能圆/箭头各一套，手感不同
const HIT_VERTEX := 12.0
const HIT_PORT := 11.0
const HIT_EDGE := 10.0
const HIT_FUNC := 14.0
const HIT_FORWARD := 16.0
## 正向箭头的长度与拾取半径都是**屏幕像素**：它是操作手柄，不是零件的一部分。
## 所以滚轮缩放图形时箭头大小不变（否则放大后箭头糊住小半个零件，缩小后又点不着）。
const ARROW_LEN := 26.0
const ZOOM_STEP := 1.15
## 缩放区间整体往大调：零件的真实尺寸只有几十个单位（车体全长 68），
## 1:1 画出来在屏幕上就一小块，功能圆（半径 4~8）几乎看不清——
## 而 §24.3 的圆就是"能不能放"的几何预算，看不清等于没法放。
const ZOOM_DEFAULT := 3.0
const ZOOM_MIN := 1.0
const ZOOM_MAX := 10.0
## 轴对称件：镜像端口对距离小于此值（世界单位）→ 锻造时合并为轴线正中
## 的一个端口（2026-12-30 用户定案）。车体全长 60~80，10 约等于端口
## 视觉上"贴在一起"的尺度；想放宽/收紧改这一个数。
const PORT_MERGE_DIST := 10.0
## 功能圆清单内部滚动窗口高度（约 6~7 个按钮）：清单再长也只占这一块，
## 下面的圆参数面板 / 锻造成型 / 模块清单不被推走（2027-01-01 用户定案）。
const PICK_LIST_H := 220.0
const PICK_ROW_H := 24.0

var _center := Vector2.ZERO
var _zoom := ZOOM_DEFAULT
var _mouse := Vector2.ZERO

## 形状（局部坐标，**已经削过角**）。`_closed` = false 时还在画。
var _points := PackedVector2Array()
var _closed := false
## 自交边对（非空 = 当前轮廓不能用；界面把这些边标红）
var _crossings: Array = []
## 已放的功能圆：{type, at, preset?, params?}
var _functions: Array = []
## 当前选中的功能圆下标（-1 = 未选中，配置面板显示引导）
var _selected_func := -1
## 端口：{id, angle}
var _ports: Array = []
var _port_seq := 0
## 正向（局部角度，0 = +X）
var _forward_deg := 0.0
## 拖拽状态：{kind: "vertex"/"func"/"forward", index, origin}
var _drag: Dictionary = {}
## 功能圆摆放状态：{"type": StringName}，非空时鼠标带着圆预览，左键落位、右键/Esc 取消
var _placing: Dictionary = {}

## 轴对称编辑模式（45 卡）：&"" = 自由画；&"x" = 关于 X 轴前后对称（画 y≤0 半边）；
## &"y" = 关于 Y 轴左右对称（画 x≥0 半边）。`_half` 是轴对称模式下唯一权威点列，
## 只画轴一侧的开放折线（首尾不必落轴）；`_points` 由它现算成完整环
## （ForgeSymmetry.half_to_polygon），两端跨轴边自动垂直于对称轴。
var _sym_axis: StringName = &""
var _half := PackedVector2Array()
var _sym_check: CheckButton
var _core_check: CheckButton
var _axis_pick: OptionButton

var _material: StringName = &"armor"
var _mat_pick: OptionButton
## 左侧面板（限高 + 内部滚动，见 _build_ui 与 _update_side_height）
var _side_panel: PanelContainer
## 已有零件列表（每行一个「名字 + 删除」）
var _forged_list: VBoxContainer
var _name_edit: LineEdit
var _count_label: Label
## 功能圆自动参数面板（§29.27 S4：由能力 param_schema 生成，不手写控件）
var _param_panel: VBoxContainer
## 功能圆清单的内部滚动容器（高度锁 PICK_LIST_H，与下方参数面板隔离）
var _pick_scroll: ScrollContainer
var _hint: Label
var _result: Label


func _ready() -> void:
	# 根节点不吃鼠标：画布上的左键要能落到 `_unhandled_input`
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_ui()
	resized.connect(_on_resized)
	_on_resized()


func _on_resized() -> void:
	# 画布稍微右移：左侧面板是浮在上面的，形状别钻到按钮底下
	_center = Vector2(size.x * 0.5 + 130.0, size.y * 0.5)
	_update_side_height()
	if _hint != null:
		# 提示放面板右侧（面板几乎占满左边整列，放屏幕底部会被面板盖住）
		var hx := 276.0
		_hint.position = Vector2(hx, size.y - 52.0)
		_hint.custom_minimum_size = Vector2(maxf(size.x - hx - 16.0, 200.0), 0.0)
	queue_redraw()


## 左面板锁视口高度（上下各留 12px）；内容高度交给内部滚动条消化。
func _update_side_height() -> void:
	if _side_panel != null:
		var vh := get_viewport_rect().size.y
		_side_panel.custom_minimum_size = Vector2(250.0, maxf(vh - 24.0, 320.0))


func _to_local(screen: Vector2) -> Vector2:
	return (screen - _center) / _zoom


func _to_screen(local: Vector2) -> Vector2:
	return _center + local * _zoom


## 点是否落在作者半边（含轴）：&"x" 画 y≤0，&"y" 画 x≥0
func _in_author_half(p: Vector2) -> bool:
	if String(_sym_axis) == "x":
		return p.y <= 0.05
	return p.x >= -0.05


# ---------------------------------------------------------------- 左侧面板

func _build_ui() -> void:
	# 左面板限高 + 内部滚动（2026-12-30）：功能+武器清单加长后，内容超出
	# 屏幕把「锻造成型 / 已有零件 / 返回入口」顶出可视区。面板锁到视口
	# 高度（上下各留 12px），装不下的部分出竖向滚动条。
	_side_panel = PanelContainer.new()
	_side_panel.position = Vector2(12.0, 12.0)
	_side_panel.custom_minimum_size = Vector2(250.0, maxf(size.y - 24.0, 320.0))
	add_child(_side_panel)
	var side_scroll := ScrollContainer.new()
	side_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_side_panel.add_child(side_scroll)
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", 6)
	side_scroll.add_child(col)

	var title := Label.new()
	title.text = "锻造间（试验）"
	col.add_child(title)

	# 材质：决定"多沉"与基色，不决定形状（§24.4）
	var mat_row := HBoxContainer.new()
	col.add_child(mat_row)
	var mat_lab := Label.new()
	mat_lab.text = "材质"
	mat_row.add_child(mat_lab)
	_mat_pick = OptionButton.new()
	_mat_pick.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var mids: Array = ArtifactMaterialsScript.ids()
	mids.sort()
	for i in mids.size():
		var mid: StringName = mids[i]
		_mat_pick.add_item(ArtifactMaterialsScript.label(mid))
		_mat_pick.set_item_metadata(i, String(mid))
		if mid == _material:
			_mat_pick.select(i)
	_mat_pick.item_selected.connect(_on_material)
	if _mat_pick.selected < 0 and _mat_pick.item_count > 0:
		_mat_pick.select(0)
		_material = StringName(String(_mat_pick.get_item_metadata(0)))
	mat_row.add_child(_mat_pick)

	# 轴对称编辑（45 卡）：打开后只画半边，另半边自动镜像；产物落盘 symmetric_axis，
	# 装配台按 H 镜像时不改变自身。
	var sym_row := HBoxContainer.new()
	col.add_child(sym_row)
	_sym_check = CheckButton.new()
	_sym_check.text = "轴对称编辑"
	_sym_check.tooltip_text = "只画半边，另半边自动镜像；产物自身对称，H 镜像不改变自身"
	_sym_check.toggled.connect(_on_sym_toggle)
	sym_row.add_child(_sym_check)
	_axis_pick = OptionButton.new()
	_axis_pick.add_item("前后对称（X轴）")
	_axis_pick.set_item_metadata(0, "x")
	_axis_pick.add_item("左右对称（Y轴）")
	_axis_pick.set_item_metadata(1, "y")
	_axis_pick.item_selected.connect(_on_axis_selected)
	sym_row.add_child(_axis_pick)

	# 核心零件（2026-12-30）：勾上后产物带 is_core——装配间里能从它起步建新载具、
	# 满足「每侧至少一核」。与内置核心件同一个布尔位，下游判据一行不改。
	_core_check = CheckButton.new()
	_core_check.text = "核心零件"
	_core_check.tooltip_text = "勾上 = 这件是核心件（is_core）：装配间可以从它起步建新载具。核心建议带底盘功能，装上才有移动能力"
	col.add_child(_core_check)

	# 功能圆清单：固定高度的内部滚动窗（~6-7 行），48 个按钮都在这个小窗里滚，
	# 下面的圆参数面板 / 锻造成型 / 模块清单不受影响（2027-01-01 用户定案）。
	var pick_title := Label.new()
	pick_title.text = "功能圆清单（区内滚动 · 点一下出一个圆）"
	col.add_child(pick_title)
	var pick_box := PanelContainer.new()
	pick_box.custom_minimum_size = Vector2(0.0, PICK_LIST_H)
	col.add_child(pick_box)
	_pick_scroll = ScrollContainer.new()
	_pick_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_pick_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	pick_box.add_child(_pick_scroll)
	var pick_col := VBoxContainer.new()
	pick_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pick_col.add_theme_constant_override("separation", 2)
	_pick_scroll.add_child(pick_col)
	# 功能：一个功能一个圆，半径固定（§24.3）。叛击士武器直接列在清单里
	# （2026-12-30 用户定案）：点哪件放哪件的圆，不再单独挂「武器能力」下拉框。
	var func_title := Label.new()
	func_title.text = "功能（点一下出一个圆）"
	pick_col.add_child(func_title)
	for t in ForgeRules.FUNCTION_ORDER:
		var b := Button.new()
		var r := ForgeRules.radius_of(t)
		b.text = "%s · 半径 %.0f" % [ForgeRules.label_of(t), r]
		b.custom_minimum_size = Vector2(0.0, PICK_ROW_H)
		b.tooltip_text = "整圆要落在形状里，且不能与别的圆相交"
		b.pressed.connect(_add_function.bind(t))
		pick_col.add_child(b)
	# 武器清单：每件自带整组武器数据（弹种/射速/射程与主表 modules.json 同源，
	# 主表改了锻造件跟着走）。化学迫击炮塔放炮塔圆，其余放直射炮圆。
	var weapon_title := Label.new()
	weapon_title.text = "武器（自带整组数据）"
	weapon_title.modulate = Color(0.85, 0.8, 0.6)
	pick_col.add_child(weapon_title)
	for pid in ForgeRules.WEAPON_PRESETS:
		var wtype: StringName = &"turret" if pid == "core:chem_turret" else &"weapon"
		var disp := ModuleDefs.label(StringName(pid))
		if disp == pid:
			disp = pid.get_slice(":", 1)
		var wb := Button.new()
		wb.text = "%s · 半径 %.0f" % [disp, ForgeRules.radius_of(wtype)]
		wb.custom_minimum_size = Vector2(0.0, PICK_ROW_H)
		wb.tooltip_text = "锻造成品自带这件武器的整组数据（与主表同源）"
		wb.pressed.connect(_add_function.bind(wtype, pid))
		pick_col.add_child(wb)
	# 导弹清单（2026-12-31）：一个圆一枚弹，解除挂载即齐射。
	# 必须接 lock 线（面板把 lock 接雷达 target）才打得出去。
	var missile_title := Label.new()
	missile_title.text = "导弹（一个圆一枚）"
	missile_title.modulate = Color(1.0, 0.62, 0.35)
	pick_col.add_child(missile_title)
	for pid in ForgeRules.MISSILE_PRESETS:
		var disp2 := ModuleDefs.label(StringName(pid))
		if disp2 == pid:
			disp2 = pid.get_slice(":", 1)
		var mb := Button.new()
		mb.text = "%s · 半径 %.0f" % [disp2, ForgeRules.radius_of(&"missile")]
		mb.custom_minimum_size = Vector2(0.0, PICK_ROW_H)
		mb.tooltip_text = "锻造成品自带挂载导弹；装配后要在面板把 lock 接到雷达 target，解除挂载（G）才发射"
		mb.pressed.connect(_add_function.bind(&"missile", pid))
		pick_col.add_child(mb)
	# 能力全量圆（§29.27 S4）：清单由 ModuleDefs.ABILITY_TYPES 生成，
	# 与上面七个旧功能组重复的七类不重复列按钮（旧组圆同样可配参数）。
	var ab_title := Label.new()
	ab_title.text = "全部能力（注册表 · 点圆可改参）"
	ab_title.modulate = Color(0.65, 0.85, 1.0)
	pick_col.add_child(ab_title)
	for t in ModuleDefs.ability_types():
		if ForgeRules.is_legacy_group(t):
			continue
		var ab := Button.new()
		ab.text = "%s · 半径 %.0f" % [ForgeRules.label_of(t), ForgeRules.radius_of(t)]
		ab.custom_minimum_size = Vector2(0.0, PICK_ROW_H)
		ab.tooltip_text = "放一个 %s 能力圆；选中后下方面板按参数表自动生成配置项" % String(t)
		ab.pressed.connect(_add_function.bind(t, "", "ability"))
		pick_col.add_child(ab)
	# 清单内长名字截断显示（完整名在 tooltip），避免撑宽整个侧栏
	for c in pick_col.get_children():
		if c is Button:
			c.clip_text = true
		elif c is Label:
			c.clip_text = true

	_count_label = Label.new()
	_count_label.modulate = Color(0.75, 0.8, 0.85)
	col.add_child(_count_label)

	# 参数面板：选中功能圆后按 ability_param_schema 自动生成控件
	var param_title := Label.new()
	param_title.text = "圆参数（选中功能圆后配置）"
	param_title.modulate = Color(0.65, 0.85, 1.0)
	col.add_child(param_title)
	_param_panel = VBoxContainer.new()
	_param_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_param_panel.add_theme_constant_override("separation", 3)
	col.add_child(_param_panel)
	_rebuild_param_panel()

	col.add_child(HSeparator.new())

	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", 4)
	col.add_child(name_row)
	_name_edit = LineEdit.new()
	_name_edit.text = ForgeFile.DEFAULT_NAME
	_name_edit.placeholder_text = "零件名"
	_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_row.add_child(_name_edit)
	var forge_btn := Button.new()
	forge_btn.text = "锻造成型"
	forge_btn.pressed.connect(_on_forge)
	name_row.add_child(forge_btn)

	_result = Label.new()
	_result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_result.custom_minimum_size = Vector2(226.0, 0.0)
	_result.modulate = Color(0.70, 0.90, 0.75)
	col.add_child(_result)

	var reset := Button.new()
	reset.text = "重画（清空）"
	reset.pressed.connect(_reset)
	col.add_child(reset)

	# 已有零件 → 模块清单（2026-12-30 用户定案）：与装配间托盘**同一条路径**
	# （ModuleDefs：主表 modules.json + 玩家锻造 data/forged 一文件一条），
	# 锻造间能看到的 = 托盘里有的，统一管理不再两本账。
	var list_title := Label.new()
	list_title.text = "模块清单（与托盘同源）"
	col.add_child(list_title)
	_forged_list = VBoxContainer.new()
	_forged_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_forged_list.add_theme_constant_override("separation", 2)
	col.add_child(_forged_list)
	_refresh_forged()

	var back := Button.new()
	back.text = "返回入口"
	back.pressed.connect(func(): get_tree().change_scene_to_file("res://game/scenes/main_menu.tscn"))
	col.add_child(back)

	_hint = Label.new()
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.modulate = Color(1.0, 1.0, 1.0, 0.75)
	add_child(_hint)
	_refresh_counts()
	_set_hint("左键逐点点出形状，点回起点或回车闭合；凹角会自动削平（只能造凸形）", false)


## 列出内容目录里现有的锻造件（`data/forged/*.json`），每行一个「名字 + 删除」。
## 从锻造间返回/重进都会重建这个场景，所以新造的件自动出现，不用手动刷新。
## 统一来源（2026-12-30 用户定案）：与装配间托盘同走 `ModuleDefs` 一条路径——
## 这里列出的 = 托盘里有的，分两组：玩家锻造（data/forged，一文件一条，可删）
## 和主表模块（data/units/modules.json，只读——删游戏内容走版本管理，
## 不给游戏内删除入口，防误删）。
func _refresh_forged() -> void:
	if _forged_list == null:
		return
	for c in _forged_list.get_children():
		_forged_list.remove_child(c)
		c.queue_free()
	var forged_ids: Array = []
	var main_ids: Array = []
	for id in ModuleDefs.ids():
		if String(id).begins_with(ModuleDefs.FORGED_PREFIX):
			forged_ids.append(id)
		else:
			main_ids.append(id)
	# 第一组：玩家锻造（可删）。空组给一句指引，不再整个列表显得"空的"
	var g1 := Label.new()
	g1.text = "玩家锻造 · 可删（%s）" % ForgeFile.DIR
	g1.modulate = Color(0.85, 0.8, 0.6)
	_forged_list.add_child(g1)
	if forged_ids.is_empty():
		var none := Label.new()
		none.text = "（还没锻过——锻好的件存这里，托盘里同时出现）"
		none.modulate = Color(1.0, 1.0, 1.0, 0.5)
		_forged_list.add_child(none)
	for id in forged_ids:
		_forged_list.add_child(_module_row(id, true))
	# 第二组：主表模块（只读，与托盘同一份）
	var g2 := Label.new()
	g2.text = "主表模块 · 只读（data/units/modules.json）"
	g2.modulate = Color(0.85, 0.8, 0.6)
	_forged_list.add_child(g2)
	if main_ids.is_empty():
		var none2 := Label.new()
		none2.text = "（主表读不到模块？）"
		none2.modulate = Color(1.0, 0.7, 0.7, 0.8)
		_forged_list.add_child(none2)
	for id in main_ids:
		_forged_list.add_child(_module_row(id, false))


## 一行模块：显示名［N口］，tooltip = 完整 id；deletable 时带删除按钮。
func _module_row(id: StringName, deletable: bool) -> HBoxContainer:
	var row := HBoxContainer.new()
	var lab := Label.new()
	var ports := "?"
	var d = ModuleDefs.get_module(id)
	if d != null:
		ports = str(d.ports.size())
	lab.text = "%s［%s口］" % [ModuleDefs.label(id), ports]
	lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lab.clip_text = true
	lab.tooltip_text = String(id)
	row.add_child(lab)
	if deletable:
		# 编辑（2026-12-31 用户需求：只能删除重做太麻烦）——把落盘件读回画布继续改
		var edit := Button.new()
		edit.text = "编辑"
		edit.pressed.connect(_load_for_edit.bind(
			String(id).trim_prefix(ModuleDefs.FORGED_PREFIX)))
		row.add_child(edit)
		var del := Button.new()
		del.text = "删除"
		del.pressed.connect(_ask_delete_forged.bind(
			String(id).trim_prefix(ModuleDefs.FORGED_PREFIX)))
		row.add_child(del)
	return row


## 把一件已锻零件读回画布继续改。落盘数据本来就是「正向归一化到局部 +X」的
## 那一份（§24.2），所以正向箭头直接回 0°，形状/端口/功能圆逐字还原——
## 什么都不改再「锻造成型」一次 = 原样覆盖，幂等。
func _load_for_edit(name: String) -> void:
	var entry: Dictionary = ForgeFile.load_entry(name)
	if entry.is_empty():
		_show("读不到 %s（文件可能不在内容目录里）" % ForgeFile.rel_path(name), true)
		return
	var poly = entry.get("draw", {}).get("polygon", [])
	if not (poly is Array) or (poly as Array).size() < 3:
		_show("%s 没有形状数据（不是锻造间产物？）" % name, true)
		return
	_placing = {}
	_drag = {}
	_points = PackedVector2Array()
	for v in poly:
		_points.append(Vector2(float(v[0]), float(v[1])))
	_closed = true
	_crossings = []
	# 功能圆：type/at/preset 逐字还原（预设没落盘的旧件自然回落空 = 通用数值）
	_functions = []
	_selected_func = -1
	var fns = entry.get("forge", {}).get("functions", [])
	if fns is Array:
		for f in fns:
			var at: Array = f.get("at", [0.0, 0.0])
			var rec := {
				"type": StringName(String(f.get("type", ""))),
				"at": Vector2(float(at[0]), float(at[1])),
				"preset": String(f.get("preset", "")),
				"kind": String(f.get("kind", "")),
			}
			var fp = f.get("params", {})
			if fp is Dictionary and not (fp as Dictionary).is_empty():
				rec["params"] = (fp as Dictionary).duplicate(true)
			_functions.append(rec)
	_rebuild_param_panel()
	# 安装端口：id/angle 逐字还原，端口序号接着最大编号走
	_ports = []
	var mps = entry.get("mount", {}).get("ports", [])
	var seq := 0
	if mps is Array:
		for p in mps:
			var pid := String(p.get("id", ""))
			_ports.append({"id": pid, "angle": float(p.get("angle", 0.0))})
			if pid.begins_with("p") and pid.substr(1).is_valid_int():
				seq = maxi(seq, int(pid.substr(1)))
	_port_seq = seq
	_material = StringName(String(entry.get("material", "armor")))
	_forward_deg = 0.0
	# 轴对称件还原半边：完整环滤出作者半边，还原出的环与落盘环逐点对得上
	# 才进对称模式（对不上就按自由画处理，形状照样能改）。
	_sym_axis = &""
	_half = PackedVector2Array()
	var sym := String(entry.get("symmetric_axis", ""))
	if sym == "x" or sym == "y":
		var axis := StringName(sym)
		var half := _half_from_ring(_points, axis)
		var ring := ForgeSymmetry.half_to_polygon(half, axis)
		var ok := ring.size() == _points.size()
		if ok:
			for i in _points.size():
				if ring[i].distance_to(_points[i]) > 0.05:
					ok = false
					break
		if ok:
			_sym_axis = axis
			_half = half
			# 同步对称模式 UI（不打 toggled 信号，直接置态）
			if _sym_check != null:
				_sym_check.set_pressed_no_signal(true)
			for i in _axis_pick.item_count:
				if String(_axis_pick.get_item_metadata(i)) == sym:
					_axis_pick.select(i)
					break
	_name_edit.text = name
	_refresh_counts()
	_show("已载入「%s」——改完直接「锻造成型」，同名覆盖" % name, false)
	_set_hint("正在编辑「%s」：拖顶点/端口/功能圆改布局；锻造成型覆盖原件" % name, false)
	queue_redraw()


## 从完整闭合环还原作者半边（对称件重编辑）：镜像侧的点整个跳过（它们本
## 来就是镜像产物），轴上点与作者半边的点按环序保留。
func _half_from_ring(ring: PackedVector2Array, axis: StringName) -> PackedVector2Array:
	var out := PackedVector2Array()
	for p in ring:
		var on_half: bool = (p.y <= ForgeSymmetry.AXIS_EPS if String(axis) == "x"
				else p.x >= -ForgeSymmetry.AXIS_EPS)
		if not on_half:
			continue
		if out.size() > 0 and out[out.size() - 1].distance_to(p) <= 0.01:
			continue
		out.append(p)
	if out.size() > 1 and out[0].distance_to(out[out.size() - 1]) <= 0.01:
		out.remove_at(out.size() - 1)
	return out


## 删零件必须先问一句：文件删掉就找不回来了（已经装在车上的那辆车也会读不到这件）。
func _ask_delete_forged(name: String) -> void:
	var dlg := ConfirmationDialog.new()
	dlg.title = "删除零件"
	dlg.dialog_text = "删除零件「%s」？\n\n文件：%s\n\n删掉之后撤不回来；已经装了这件零件的载具会读不到它（装配台会拦在入口）。" % [
		name, ForgeFile.rel_path(name)]
	dlg.ok_button_text = "删除"
	dlg.cancel_button_text = "算了"
	dlg.confirmed.connect(func() -> void:
		_delete_forged(name)
		dlg.queue_free())
	dlg.canceled.connect(func() -> void: dlg.queue_free())
	add_child(dlg)
	dlg.popup_centered(Vector2i(470, 0))


func _delete_forged(name: String) -> void:
	var err := ForgeFile.discard(name)
	if not err.is_empty():
		_show("删除失败：%s" % err, true)
		return
	# 让 ModuleDefs 重新扫一遍：托盘（装配台）里那一件要立刻消失
	ModuleDefs.reload()
	_refresh_forged()
	_show("已删除 %s" % ForgeFile.rel_path(name), false)


func _refresh_counts() -> void:
	if _count_label == null:
		return
	if _points.is_empty():
		_count_label.text = "还没开始画"
		return
	var state := "已闭合" if _closed else "绘制中"
	# 带了武器能力预设的功能圆，把能力名亮出来（玩家一眼看出这件是什么枪）
	var preset_names: Array = []
	for f in _functions:
		var p := String(f.get("preset", "")) if f is Dictionary else ""
		if not p.is_empty():
			var disp := ModuleDefs.label(StringName(p))
			if disp != p and not preset_names.has(disp):
				preset_names.append(disp)
	var ability_note := (" · 能力: " + ", ".join(preset_names)) if not preset_names.is_empty() else ""
	if not String(_sym_axis).is_empty():
		_count_label.text = "%s · 半边 %d 点 · 完整 %d 顶点 · %d 个功能 · %d 个端口%s" % [
			state, _half.size(), _points.size(), _functions.size(), _ports.size(), ability_note]
	else:
		_count_label.text = "%s · %d 个顶点 · %d 个功能 · %d 个端口%s" % [
			state, _points.size(), _functions.size(), _ports.size(), ability_note]


func _on_material(index: int) -> void:
	_material = StringName(String(_mat_pick.get_item_metadata(index)))
	queue_redraw()


func _on_sym_toggle(on: bool) -> void:
	if _sym_check != null and _sym_check.button_pressed != on:
		_sym_check.set_pressed_no_signal(on)
	_sym_axis = StringName(String(_axis_pick.get_item_metadata(_axis_pick.selected))) if on else &""
	_reset_shape()
	_set_hint("轴对称模式：第一点点在轴一侧即镜像出第二点（第一条边垂直于对称轴）；只画半边，回车闭合" if on
		else "已切回自由绘制", false)


func _on_axis_selected(_index: int) -> void:
	if not String(_sym_axis).is_empty():
		_sym_axis = StringName(String(_axis_pick.get_item_metadata(_axis_pick.selected)))
		_reset_shape()
		_set_hint("对称轴已切换，只画半边轮廓", false)


## 半边点列 → 完整轮廓（每次编辑现算，保证逐点对称）
func _apply_half(half: PackedVector2Array) -> void:
	_half = half
	var full := ForgeSymmetry.half_to_polygon(_half, _sym_axis)
	if full.size() >= 3:
		var res := ForgeSymmetry.fix_shape(full, _sym_axis)
		_points = res["polygon"]
		_crossings = res["crossings"]
		if not _crossings.is_empty():
			_set_hint("这条边穿过了已有轮廓（红边就是交叉处）：Backspace 撤一步", true)
		elif int(res["carved"]) > 0:
			_set_hint("已自动削掉 %d 个凹角（镜像侧成对处理）：这里只能造凸形" % int(res["carved"]), false)
	else:
		_points = full
		_crossings = []
	_refresh_counts()
	queue_redraw()


func _add_symmetric_point(p: Vector2) -> void:
	# 首尾都不必落轴：第一点哪怕在轴外侧，也只在作者半边内取点，
	# 镜像侧立刻补出对称点，两点连线垂直于对称轴。
	p = ForgeSymmetry.clamp_to_half(p, _sym_axis)
	var first := _half.is_empty()
	var h := _half.duplicate()
	h.append(p)
	_apply_half(h)
	if first:
		if ForgeSymmetry.is_on_axis(p, _sym_axis):
			_set_hint("起点落在轴上：继续点半边轮廓（也可以先点在轴一侧）", false)
		else:
			_set_hint("已立刻镜像出第二点，第一条边垂直于对称轴；继续点半边轮廓", false)
	elif h.size() >= 2:
		_set_hint("青色虚线是自动镜像（跨轴边垂直于对称轴）：回车或点任意白点定稿，再放功能圆", false)


func _close_symmetric() -> void:
	if _half.size() < 2:
		_set_hint("半边至少 2 个点（点下第一点后镜像已补出第二点）", true)
		return
	var h := _half.duplicate()
	var full := ForgeSymmetry.half_to_polygon(h, _sym_axis)
	var res := ForgeSymmetry.fix_shape(full, _sym_axis)
	if String(res["error"]) != "" or not res["crossings"].is_empty():
		_set_hint("还不能闭合：%s" % (String(res["error"]) if String(res["error"]) != ""
			else "轮廓自交"), true)
		return
	if not ForgeSymmetry.is_symmetric(res["polygon"], _sym_axis, 0.6):
		_set_hint("削角破坏了对称性：调整顶点再闭合", true)
		return
	_half = h
	_points = res["polygon"]
	_crossings = []
	_closed = true
	_refresh_counts()
	_set_hint("轴对称形状定稿：功能圆自由摆放（只验可容纳性）· 端口成对镜像 · 正向固定 +X", false)
	queue_redraw()


func _set_hint(text: String, bad: bool) -> void:
	if _hint == null:
		return
	_hint.text = text
	_hint.modulate = Color(1.0, 0.55, 0.45) if bad else Color(1.0, 1.0, 1.0, 0.75)


func _show(text: String, bad: bool) -> void:
	if _result == null:
		return
	_result.text = text
	_result.modulate = Color(1.0, 0.55, 0.45) if bad else Color(0.70, 0.90, 0.75)


# ---------------------------------------------------------------- 自动参数面板（§29.27 S4）

func _select_func(index: int) -> void:
	_selected_func = index
	_rebuild_param_panel()
	queue_redraw()


func _clear_param_panel() -> void:
	if _param_panel == null:
		return
	for c in _param_panel.get_children():
		_param_panel.remove_child(c)
		c.queue_free()


## 选中功能圆 → 由能力注册表 + ability_param_schema 自动生成控件；
## 没有手写第二张参数表，新增能力自动出现在面板里。
func _rebuild_param_panel() -> void:
	_clear_param_panel()
	if _param_panel == null:
		return
	if _selected_func < 0 or _selected_func >= _functions.size():
		var tip := Label.new()
		tip.text = "点画布上的功能圆查看 / 修改参数"
		tip.modulate = Color(1.0, 1.0, 1.0, 0.55)
		_param_panel.add_child(tip)
		return
	var f: Dictionary = _functions[_selected_func]
	var t := StringName(String(f.get("type", "")))
	var preset := String(f.get("preset", ""))
	var head := Label.new()
	head.text = "%s（第 %d 个圆）" % [ForgeRules.label_of(t), _selected_func + 1]
	head.modulate = Color(0.95, 0.90, 0.70)
	_param_panel.add_child(head)

	if not f.has("params") or not (f["params"] is Dictionary):
		f["params"] = {}
	var params: Dictionary = f["params"]
	var types: Array = ForgeRules.circle_ability_types(t, preset, String(f.get("kind", "")))
	if types.is_empty():
		var none := Label.new()
		none.text = "（无能力参数）"
		_param_panel.add_child(none)
		return

	var note := Label.new()
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.modulate = Color(0.70, 0.85, 0.95)
	note.text = _stacking_note(types)
	_param_panel.add_child(note)

	var shown := {}
	for at in types:
		var sc: Dictionary = ModuleDefs.ability_param_schema(at)
		if sc.is_empty():
			continue
		var sec := Label.new()
		sec.text = "· %s" % ForgeRules.label_of(at)
		sec.modulate = Color(0.80, 0.90, 1.0)
		_param_panel.add_child(sec)
		# 参数按键名排序：面板顺序稳定，不依赖能力脚本里字典的书写顺序
		var keys: Array = sc.keys()
		keys.sort()
		for k in keys:
			var key := String(k)
			if shown.has(key):
				continue
			shown[key] = true
			_param_panel.add_child(_param_row(key, sc[k], params))
		# 弹药/飞行体是翻译键（指向模块 id），不在 param_meta 白名单里，单独给选择器
		var ab = ModuleDefs._new_ability(at, true)
		if ab != null:
			if "bullet_def" in ab:
				_param_panel.add_child(_module_ref_row("弹药", "bullet", params))
			if "launched_def" in ab:
				_param_panel.add_child(_module_ref_row("飞行体", "launched_def", params))

	var reset := Button.new()
	reset.text = "恢复默认参数"
	reset.pressed.connect(func() -> void:
		params.clear()
		_rebuild_param_panel()
		queue_redraw())
	_param_panel.add_child(reset)


## 叠加策略提示：唯一型多余圆当场提示，累加型显个数，独立型显并存。
func _stacking_note(types: Array) -> String:
	var notes: Array = []
	for at in types:
		var stack := ModuleDefs.ability_stacking(at)
		var n := 0
		for f in _functions:
			var fts: Array = ForgeRules.circle_ability_types(
				StringName(String(f.get("type", ""))), String(f.get("preset", "")),
				String(f.get("kind", "")))
			if fts.has(at):
				n += 1
		var policy := "独立型" if stack == &"per_instance" \
				else "累加型" if stack == &"sum" else "唯一型"
		var msg := "%s %s ×%d" % [policy, ForgeRules.label_of(at), n]
		if stack == &"unique" and n > 1:
			msg += "（多余，构建时只留 1 个）"
		notes.append(msg)
	return " · ".join(notes)


## 指向模块 id 的参数（bullet / launched_def）：从抛射体注册表生成下拉框。
func _module_ref_row(title: String, key: String, params: Dictionary) -> Control:
	var hb := HBoxContainer.new()
	var lb := Label.new()
	lb.text = title
	lb.custom_minimum_size = Vector2(56.0, 0.0)
	hb.add_child(lb)
	var ob := OptionButton.new()
	ob.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ob.add_item("（默认）")
	ob.set_item_metadata(0, "")
	var cur := String(params.get(key, ""))
	var ids: Array = []
	for id in ModuleDefs.ids():
		if ModuleDefs.is_ballistic(id):
			ids.append(String(id))
	ids.sort()
	for i in ids.size():
		var id: String = String(ids[i])
		var disp := ModuleDefs.label(StringName(id))
		if disp == id:
			disp = id.get_slice(":", 1)
		ob.add_item(disp)
		ob.set_item_metadata(i + 1, id)
		if id == cur:
			ob.select(i + 1)
	ob.item_selected.connect(func(i: int) -> void:
		var v := String(ob.get_item_metadata(i))
		if v.is_empty():
			params.erase(key)
		else:
			params[key] = v)
	hb.add_child(ob)
	return hb


## 一行参数控件：类型决定控件，范围/步长/枚举/单位全取自 schema。
func _param_row(key: String, row: Dictionary, params: Dictionary) -> Control:
	var title := String(row.get("label", key))
	var unit := String(row.get("unit", ""))
	if not unit.is_empty():
		title += " (%s)" % unit
	var dv = params.get(key, row.get("default"))
	var ty := int(row.get("type", -1))
	match ty:
		TYPE_BOOL:
			var cb := CheckButton.new()
			cb.text = title
			cb.button_pressed = bool(dv)
			cb.toggled.connect(func(on: bool) -> void: params[key] = on)
			return cb
		TYPE_INT, TYPE_FLOAT:
			var hb := HBoxContainer.new()
			var lb := Label.new()
			lb.text = title
			lb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			hb.add_child(lb)
			var sb := SpinBox.new()
			sb.min_value = float(row.get("min", -1000000.0))
			sb.max_value = float(row.get("max", 1000000.0))
			sb.step = float(row.get("step", 1.0 if ty == TYPE_INT else 0.01))
			if sb.step <= 0.0:
				sb.step = 0.01
			sb.value = float(dv)
			sb.custom_minimum_size = Vector2(88.0, 0.0)
			sb.value_changed.connect(func(v: float) -> void:
				params[key] = int(roundi(v)) if ty == TYPE_INT else v)
			hb.add_child(sb)
			return hb
		TYPE_STRING, TYPE_STRING_NAME:
			if row.has("enum") and row["enum"] is Array:
				var hb := HBoxContainer.new()
				var lb := Label.new()
				lb.text = title
				lb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				hb.add_child(lb)
				var ob := OptionButton.new()
				var opts: Array = row["enum"]
				for i in opts.size():
					ob.add_item(String(opts[i]))
					if String(opts[i]) == String(dv):
						ob.select(i)
				ob.item_selected.connect(func(i: int) -> void:
					var s := String(opts[i])
					params[key] = StringName(s) if ty == TYPE_STRING_NAME else s)
				hb.add_child(ob)
				return hb
		TYPE_VECTOR2:
			var hb := HBoxContainer.new()
			var lb := Label.new()
			lb.text = title
			lb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			hb.add_child(lb)
			var v: Vector2 = dv if dv is Vector2 else Vector2.ZERO
			var sx := SpinBox.new()
			var sy := SpinBox.new()
			for sb in [sx, sy]:
				sb.min_value = -5000.0
				sb.max_value = 5000.0
				sb.step = 0.5
				sb.custom_minimum_size = Vector2(62.0, 0.0)
			sx.value = v.x
			sy.value = v.y
			sx.value_changed.connect(func(x: float) -> void:
				var old: Vector2 = params.get(key, Vector2.ZERO) if params.get(key, Vector2.ZERO) is Vector2 else Vector2.ZERO
				params[key] = Vector2(x, old.y))
			sy.value_changed.connect(func(y: float) -> void:
				var old: Vector2 = params.get(key, Vector2.ZERO) if params.get(key, Vector2.ZERO) is Vector2 else Vector2.ZERO
				params[key] = Vector2(old.x, y))
			hb.add_child(sx)
			hb.add_child(sy)
			return hb
	# Array / Dictionary / 普通字符串：JSON 文本，解析成功才写回参数
	var hb := HBoxContainer.new()
	var lb := Label.new()
	lb.text = title
	lb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hb.add_child(lb)
	var le := LineEdit.new()
	le.text = JSON.stringify(dv)
	le.custom_minimum_size = Vector2(96.0, 0.0)
	le.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	le.tooltip_text = "JSON 值；非法或与参数类型不符时不生效"
	le.text_changed.connect(func(txt: String) -> void:
		var parsed = JSON.parse_string(txt)
		if parsed == null or typeof(parsed) != ty:
			le.tooltip_text = "JSON 无效（期望 %s）" % type_string(ty)
			return
		le.tooltip_text = "JSON 有效"
		params[key] = parsed)
	hb.add_child(le)
	return hb


# ---------------------------------------------------------------- 输入

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_mouse = event.position
		if not _drag.is_empty():
			_drag_move(event.position)
		queue_redraw()
		return
	if event is InputEventMouseButton:
		if not event.pressed:
			if event.button_index == MOUSE_BUTTON_LEFT and not _drag.is_empty():
				_drag_end()
			return
		match event.button_index:
			MOUSE_BUTTON_WHEEL_UP:
				_zoom_by(ZOOM_STEP)
			MOUSE_BUTTON_WHEEL_DOWN:
				_zoom_by(1.0 / ZOOM_STEP)
			MOUSE_BUTTON_LEFT:
				if not _placing.is_empty():
					_commit_placement(event.position)
				else:
					_on_left_press(event.position)
			MOUSE_BUTTON_RIGHT:
				if not _placing.is_empty():
					_cancel_placement()
				else:
					_on_right_press(event.position)
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE and not _placing.is_empty():
			_cancel_placement()
			return
		match event.keycode:
			KEY_ENTER, KEY_KP_ENTER:
				_close_shape()
			KEY_BACKSPACE:
				_undo_point()


func _zoom_by(f: float) -> void:
	_zoom = clampf(_zoom * f, ZOOM_MIN, ZOOM_MAX)
	queue_redraw()


func _on_left_press(pos: Vector2) -> void:
	if not _closed:
		if not String(_sym_axis).is_empty():
			# 完整环上任意白点都能定稿：玩家看不出哪个是「半边起点」
			if _half.size() >= 2 and _hit_vertex(pos) >= 0:
				_close_symmetric()
				return
			_add_symmetric_point(_to_local(pos))
			return
		# 点回起点 = 闭合（比"另设一个按钮"自然，也不容易误点）
		if _points.size() >= 3 and _to_screen(_points[0]).distance_to(pos) <= HIT_VERTEX:
			_close_shape()
			return
		_add_point(_to_local(pos))
		return
	# 已闭合：手柄优先（正向 > 功能圆 > 顶点），都不是才当成"在边上加端口"
	if _hit_forward(pos):
		if not String(_sym_axis).is_empty():
			_set_hint("轴对称件正向固定 +X（与对称轴对齐），保证落盘的对称轴的标签不错位", false)
			return
		_drag = {"kind": "forward"}
		return
	var k := _hit_func(pos)
	if k >= 0:
		_select_func(k)
		_drag = {"kind": "func", "index": k, "origin": _functions[k]["at"]}
		return
	var vi := _hit_vertex(pos)
	if vi >= 0:
		_drag = {"kind": "vertex", "index": vi}
		return
	if _hit_edge(pos) >= 0:
		_add_port(pos)


func _on_right_press(pos: Vector2) -> void:
	if not _closed:
		_undo_point()
		return
	var k := _hit_func(pos)
	if k >= 0:
		_functions.remove_at(k)
		if _selected_func == k:
			_selected_func = -1
		elif _selected_func > k:
			_selected_func -= 1
		_rebuild_param_panel()
		_refresh_counts()
		_set_hint("删掉了一个功能圆（腾出来的地方可以放别的）", false)
		queue_redraw()
		return
	var pi := _hit_port(pos)
	if pi >= 0:
		_ports.remove_at(pi)
		_refresh_counts()
		_set_hint("删掉了一个端口", false)
		queue_redraw()


# ---------------------------------------------------------------- 形状

func _add_point(p: Vector2) -> void:
	var trial := _points.duplicate()
	trial.append(p)
	var res := ForgeRules.fix_shape(trial)
	# 无论合不合法都用整理过的顶点：重合点/共线点不该堆在数据里
	_points = res["polygon"]
	_crossings = res["crossings"]
	if not _crossings.is_empty():
		_set_hint("这条边穿过了已有轮廓（红边就是交叉处）：Backspace 撤一步", true)
	elif int(res["carved"]) > 0:
		_set_hint("已自动削掉 %d 个凹角：这里只能造凸形" % int(res["carved"]), false)
	_refresh_counts()
	queue_redraw()


func _undo_point() -> void:
	if _closed:
		_set_hint("已经闭合了：改形状请拖顶点，想重来按「重画」", true)
		return
	if not String(_sym_axis).is_empty():
		if _half.is_empty():
			return
		var h := _half.duplicate()
		h.remove_at(h.size() - 1)
		_apply_half(h)
		_set_hint("撤回了一个点", false)
		return
	if _points.is_empty():
		return
	_points.remove_at(_points.size() - 1)
	_crossings = []
	_refresh_counts()
	_set_hint("撤回了一个点", false)
	queue_redraw()


func _close_shape() -> void:
	if _closed:
		return
	if not String(_sym_axis).is_empty():
		_close_symmetric()
		return
	var res := ForgeRules.fix_shape(_points)
	if String(res["error"]) != "":
		_set_hint("还不能闭合：%s" % String(res["error"]), true)
		return
	_points = res["polygon"]
	_crossings = []
	_closed = true
	_refresh_counts()
	_set_hint("形状定稿：点功能按钮放圆 · 点边缘加端口 · 拖黄箭头定正向", false)
	queue_redraw()


func _reset() -> void:
	_reset_shape()
	_set_hint("清空了，重新点形状", false)


## 只清形状/功能/端口，不动轴对称模式选择（模式切换与重画都要用）
func _reset_shape() -> void:
	_points = PackedVector2Array()
	_half = PackedVector2Array()
	_crossings = []
	_functions = []
	_selected_func = -1
	_ports = []
	_port_seq = 0
	_forward_deg = 0.0
	_closed = false
	_drag = {}
	_placing = {}
	_rebuild_param_panel()
	_show("", false)
	_refresh_counts()
	queue_redraw()


# ---------------------------------------------------------------- 拖拽

func _drag_move(pos: Vector2) -> void:
	match String(_drag.get("kind", "")):
		"vertex":
			_move_vertex(int(_drag["index"]), _to_local(pos))
		"func":
			var i := int(_drag["index"])
			var f: Dictionary = _functions[i]
			f["at"] = _to_local(pos)
			queue_redraw()
		"forward":
			if not String(_sym_axis).is_empty():
				return
			var c := ForgeRules.centroid(_points)
			_forward_deg = rad_to_deg((_to_local(pos) - c).angle())
			queue_redraw()


## 完整环的顶点下标 → 半边点列下标。对称模式下环长可能是 2k / 2k-1 / 2k-2，
## 且对称削角还会删点，所以统一用几何最近点（含镜像）定位，避免拖拽改错顶点。
func _half_index_for_full_point(index: int) -> int:
	var p: Vector2 = _points[index]
	var best := -1
	var bd := INF
	for i in _half.size():
		var q: Vector2 = _half[i]
		var d := minf(p.distance_to(q),
			p.distance_to(ForgeSymmetry.mirror_point(q, _sym_axis)))
		if d < bd:
			bd = d
			best = i
	return best


## 拖顶点：**每次移动都重新削角**，凹角当场被绷直；削不下去（自交）就不动。
## 轴对称模式下改的是半边点列（镜像侧自动跟），轴上首尾只沿轴滑。
func _move_vertex(index: int, p: Vector2) -> void:
	if index < 0 or index >= _points.size():
		return
	if not String(_sym_axis).is_empty():
		var hi := _half_index_for_full_point(index)
		if hi < 0 or hi >= _half.size():
			return
		var before_n := _points.size()
		var h := _half.duplicate()
		var np := ForgeSymmetry.clamp_to_half(p, _sym_axis)
		# 仅当这个端点本来就落在轴上时才沿轴滑；离轴端点自由拖动（仍限作者半边）
		if ForgeSymmetry.is_on_axis(_half[hi], _sym_axis):
			np = ForgeSymmetry.snap_to_axis(np, _sym_axis)
		h[hi] = np
		_apply_half(h)
		if _points.size() != before_n:
			_drag = {}
		return
	var trial := _points.duplicate()
	trial[index] = p
	var res := ForgeRules.fix_shape(trial)
	if String(res["error"]) != "":
		return
	var before := _points.size()
	_points = res["polygon"]
	_crossings = []
	if _points.size() != before:
		# 削角改了顶点数，下标已经不是原来那个点了：结束这次拖拽，别越拖越乱
		_drag = {}
	_refresh_counts()
	queue_redraw()


func _drag_end() -> void:
	var kind := String(_drag.get("kind", ""))
	if kind == "func":
		var i := int(_drag["index"])
		var f: Dictionary = _functions[i]
		if not _fits(i, f["at"]):
			f["at"] = _drag["origin"]
			_set_hint("这个功能圆放不进去（露边或与别的圆相交），已弹回原位", true)
	_drag = {}
	queue_redraw()


# ---------------------------------------------------------------- 拾取

func _hit_vertex(pos: Vector2) -> int:
	for i in _points.size():
		if _to_screen(_points[i]).distance_to(pos) <= HIT_VERTEX:
			return i
	return -1


func _hit_func(pos: Vector2) -> int:
	for i in range(_functions.size() - 1, -1, -1):
		var f: Dictionary = _functions[i]
		var r: float = maxf(HIT_FUNC, ForgeRules.radius_of(f["type"]) * _zoom)
		if _to_screen(f["at"]).distance_to(pos) <= r:
			return i
	return -1


func _hit_port(pos: Vector2) -> int:
	if _points.size() < 3:
		return -1
	for i in _ports.size():
		var at := _to_screen(ForgeRules.port_pos(_points, float(_ports[i]["angle"])))
		if at.distance_to(pos) <= HIT_PORT:
			return i
	return -1


func _hit_edge(pos: Vector2) -> int:
	var n := _points.size()
	var local := _to_local(pos)
	var best := HIT_EDGE / _zoom
	var idx := -1
	for i in n:
		var near := Geometry2D.get_closest_point_to_segment(local, _points[i], _points[(i + 1) % n])
		var d := local.distance_to(near)
		if d < best:
			best = d
			idx = i
	return idx


func _hit_forward(pos: Vector2) -> bool:
	if not _closed or _points.size() < 3:
		return false
	var c := _to_screen(ForgeRules.centroid(_points))
	var dir := Vector2.RIGHT.rotated(deg_to_rad(_forward_deg))
	return (c + dir * ARROW_LEN).distance_to(pos) <= HIT_FORWARD


# ---------------------------------------------------------------- 功能圆

## 点功能按钮：不直接落正中，而是进入摆放状态，鼠标带着圆预览。
## 武器清单按钮会带 `preset`（主表模块 id）：这个圆锻造成型时整组复制
## 该武器的 abilities/inputs，形状仍由玩家画。
func _add_function(t: StringName, preset: String = "", kind: String = "") -> void:
	if not _closed:
		# 镜像环看着已经是闭合多边形：直接顺手定稿，别再报「先闭合」
		if not String(_sym_axis).is_empty() and _half.size() >= 2:
			_close_symmetric()
			if not _closed:
				return
		else:
			_set_hint("先把形状闭合（点回起点或回车），再放功能", true)
			return
	_placing = {"type": t, "preset": preset, "kind": kind}
	_drag = {}
	var with_ability := (t == &"turret" or t == &"weapon" or t == &"missile") \
			and not preset.is_empty()
	_set_hint("移动鼠标摆放%s%s（绿=放得下，红=放不下）：左键放置，右键或 Esc 取消" % [
		ForgeRules.label_of(t),
		"（带能力：%s）" % ModuleDefs.label(StringName(preset)) if with_ability else "",
	], false)
	queue_redraw()


## 预览圆能不能落在 `at`（功能圆只判可容纳性，轴对称件也不要求成对）
func _preview_fits(t: StringName, at: Vector2) -> bool:
	return ForgeRules.circle_fits(_points, _functions, at, ForgeRules.radius_of(t))


func _cancel_placement() -> void:
	_placing = {}
	_set_hint("已取消摆放", false)
	queue_redraw()


func _commit_placement(pos: Vector2) -> void:
	var t: StringName = _placing.get("type", &"")
	var at := _to_local(pos)
	if not _preview_fits(t, at):
		_set_hint("%s 放不下：绿圈才落得下（整圆在内、不与别的圆相交）" % [
			ForgeRules.label_of(t)], true)
		return
	var placed := {"type": t, "at": at}
	var preset := String(_placing.get("preset", ""))
	if not preset.is_empty():
		placed["preset"] = preset
	var kind := String(_placing.get("kind", ""))
	if kind == "ability":
		placed["kind"] = kind
	_functions.append(placed)
	_placing = {}
	_select_func(_functions.size() - 1)
	_refresh_counts()
	_set_hint("放了一个%s%s（拖动改位置，右键删；功能圆只判可容纳性，轴对称件也不必成对）" % [
		ForgeRules.label_of(t),
		"，能力=%s" % ModuleDefs.label(StringName(preset)) if not preset.is_empty() else "",
	], false)
	queue_redraw()


## 这个圆能不能落在 `at`（把"自己"排除在外比较，拖自己也走得通）
func _fits(index: int, at: Vector2) -> bool:
	var others: Array = []
	for j in _functions.size():
		if j != index:
			others.append(_functions[j])
	return ForgeRules.circle_fits(_points, others, at, ForgeRules.radius_of(_functions[index]["type"]))


func _placeable(t: StringName, at: Vector2) -> bool:
	return ForgeRules.circle_fits(_points, _functions, at, ForgeRules.radius_of(t))


## 第一个放不下的功能圆（-1 = 全部合规）。锻造前必须为 -1：形状改小了就把圆挤出去了。
func _bad_function() -> int:
	for i in _functions.size():
		if not _fits(i, _functions[i]["at"]):
			return i
	return -1


func _add_port(pos: Vector2) -> void:
	var c := ForgeRules.centroid(_points)
	var ang := fposmod(rad_to_deg((_to_local(pos) - c).angle()), 360.0)
	_port_seq += 1
	_ports.append({"id": "p%d" % _port_seq, "angle": snappedf(ang, 0.01)})
	if not String(_sym_axis).is_empty():
		var mdir := ForgeSymmetry.mirror_point(
			Vector2(cos(deg_to_rad(ang)), sin(deg_to_rad(ang))), _sym_axis)
		var mang := fposmod(rad_to_deg(mdir.angle()), 360.0)
		if absf(snappedf(mang, 0.01) - snappedf(ang, 0.01)) > 0.02:
			_port_seq += 1
			_ports.append({"id": "p%d" % _port_seq, "angle": snappedf(mang, 0.01)})
	# 近轴镜像端口**当场**合并（2026-12-30 用户定案）：所见即所得，
	# 不等「锻造成型」。锻造时还会再兜一遍（顶点拖动会改端口位置）。
	var mres := ForgeSymmetry.merge_near_axis_ports(
		_ports, _points, _sym_axis, PORT_MERGE_DIST)
	var did_merge := int(mres["merged"]) > 0
	if did_merge:
		_ports = mres["ports"]
	_refresh_counts()
	_set_hint("加了一个端口（%.0f°）%s：位置由质心射线现算，右键可删%s" % [
		ang, "及镜像端口" if not String(_sym_axis).is_empty() else "",
		"；镜像对贴近轴线 → 已合并为轴上正中一个" if did_merge else ""], false)
	queue_redraw()


# ---------------------------------------------------------------- 锻造

func _on_forge() -> void:
	if not _closed:
		_show("还没闭合形状", true)
		return
	var res := ForgeSymmetry.fix_shape(_points, _sym_axis) if not String(_sym_axis).is_empty() \
		else ForgeRules.fix_shape(_points)
	if String(res["error"]) != "" or not res["crossings"].is_empty():
		_show("形状不合法：%s" % (String(res["error"]) if String(res["error"]) != ""
			else "轮廓自交"), true)
		return
	_points = res["polygon"]
	# 近轴镜像端口合并（轴对称件专属）：互相镜像且贴得很近的一对端口，
	# 换成轴线正中的一个。锻造时落定并直接改 UI 状态——所见即所得。
	if not String(_sym_axis).is_empty():
		var mres := ForgeSymmetry.merge_near_axis_ports(
			_ports, _points, _sym_axis, PORT_MERGE_DIST)
		if int(mres["merged"]) > 0:
			_ports = mres["ports"]
			_refresh_counts()
			queue_redraw()
	var bad := _bad_function()
	if bad >= 0:
		_show("第 %d 个功能圆放不下（露边或与别的圆相交）" % (bad + 1), true)
		return
	var name := _name_edit.text.strip_edges()
	if name.is_empty():
		_show("给零件起个名字", true)
		return
	# 正向归一化：形状、端口、功能记录一起转（§24.2），数据里不留"方向"字段
	var norm := ForgeRules.normalize_forward(_points, _ports, _forward_deg)
	var rot := -deg_to_rad(_forward_deg)
	var fns: Array = []
	for f in _functions:
		var at: Vector2 = f["at"]
		var fn := {"type": f["type"], "at": at.rotated(rot)}
		if f is Dictionary and String(f.get("kind", "")) == "ability":
			fn["kind"] = "ability"
		# 武器能力预设跟着功能圆走（2026-12-30）：build_entry 按它整组复制预设数据
		if f is Dictionary and not String(f.get("preset", "")).is_empty():
			fn["preset"] = String(f["preset"])
		# 自定义参数跟着功能圆落盘（§29.27 S4）：forge.functions[].params
		if f is Dictionary and f.get("params", {}) is Dictionary \
				and not (f["params"] as Dictionary).is_empty():
			fn["params"] = (f["params"] as Dictionary).duplicate(true)
		fns.append(fn)
	var sym: StringName = _sym_axis
	if not String(sym).is_empty() and not ForgeSymmetry.is_symmetric(_points, sym, 0.6):
		_show("轮廓不是轴对称的，不能按轴对称件锻造", true)
		return
	var entry: Dictionary = ForgeRules.build_entry(
		ForgeFile.file_name(name), norm["polygon"], _material, norm["ports"], fns, sym,
		_core_check != null and _core_check.button_pressed)
	var auto_port := (norm["ports"] as Array).is_empty()
	var err := ForgeFile.save(name, entry)
	if not err.is_empty():
		_show("锻造失败：%s" % err, true)
		return
	# 写完当场回读：文件写得出去、`ModuleDefs` 造得出来才算真造好
	var verr := ForgeFile.verify(name)
	if not verr.is_empty():
		_show("写出去的文件自己校验不过：%s" % verr, true)
		return
	_show("已锻造 → %s（装配间托盘里已经有了）%s" % [
		ProjectSettings.globalize_path(ForgeFile.abs_path(name)),
		"；没放安装端口，自动补了一个尾部端口（尾部朝后，可安装）" if auto_port else "",
	], false)
	_refresh_forged()




# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.07, 0.08, 0.10))
	# 画布原点（局部 (0,0)）：缩放以它为锚，形状不会跑
	draw_circle(_center, 2.5, Color(0.50, 0.55, 0.62, 0.55))
	# 轴对称模式的对称轴（青色虚线）：作者只画一侧，另侧实时镜像出来
	if not String(_sym_axis).is_empty():
		var a := Vector2.ZERO
		var b := Vector2.ZERO
		if String(_sym_axis) == "x":
			a = Vector2(0.0, _center.y)
			b = Vector2(size.x, _center.y)
		else:
			a = Vector2(_center.x, 0.0)
			b = Vector2(_center.x, size.y)
		var segs := 40
		for i in range(0, segs, 2):
			draw_line(a.lerp(b, float(i) / segs), a.lerp(b, float(i + 1) / segs),
				Color(0.35, 0.85, 0.95, 0.65), 1.5)

	var pts := PackedVector2Array()
	for p in _points:
		pts.append(_to_screen(p))

	if pts.size() >= 3:
		var fill: Color = ArtifactMaterialsScript.color(_material)
		fill.a = 0.22
		draw_colored_polygon(pts, fill)
	if pts.size() >= 2:
		if not _closed and not String(_sym_axis).is_empty():
			# 未定稿：作者半边画实线，自动镜像补出的边画青色虚线，
			# 免得镜像环看起来已经闭合、点功能却报「先闭合」
			var n := pts.size()
			var edges := n if n > 2 else 1
			for i in edges:
				var a := pts[i]
				var b := pts[(i + 1) % n]
				if _in_author_half(_points[i]) and _in_author_half(_points[(i + 1) % n]):
					draw_line(a, b, Color(1.0, 1.0, 1.0, 0.70), 1.8)
				else:
					var segs := 10
					for s in range(0, segs, 2):
						draw_line(a.lerp(b, float(s) / segs),
							a.lerp(b, float(s + 1) / segs),
							Color(0.45, 0.85, 0.95, 0.85), 1.6)
		else:
			var loop := pts.duplicate()
			if _closed:
				loop.append(pts[0])
			draw_polyline(loop, Color(1.0, 1.0, 1.0, 0.55), 1.5)

	# 自交的边标红：这就是"哪儿画坏了"，削角救不了它
	for pair in _crossings:
		var i := int(pair[0])
		var j := int(pair[1])
		draw_line(pts[i], pts[(i + 1) % pts.size()], Color(1.0, 0.3, 0.25, 0.95), 2.5)
		draw_line(pts[j], pts[(j + 1) % pts.size()], Color(1.0, 0.3, 0.25, 0.95), 2.5)

	for p in pts:
		draw_circle(p, 4.0, Color(0.85, 0.92, 1.0, 0.9))

	# 功能圆：绿 = 放得下，红 = 露边/压着别的圆（拖动时能直接看出来）
	for i in _functions.size():
		var f: Dictionary = _functions[i]
		var at := _to_screen(f["at"])
		var r: float = ForgeRules.radius_of(f["type"]) * _zoom
		var col := Color(0.35, 0.85, 0.60, 0.95) if _fits(i, f["at"]) else Color(1.0, 0.35, 0.30, 0.95)
		draw_arc(at, r, 0.0, TAU, 40, col, 2.0)
		draw_circle(at, 2.0, col)
		if i == _selected_func:
			draw_arc(at, r + 3.0, 0.0, TAU, 40, Color(1.0, 0.85, 0.35, 0.90), 1.6)

	# 摆放预览：跟着鼠标走，绿=可落位、红=放不下（轴对称件也不画镜像圆）
	if not _placing.is_empty():
		var t: StringName = _placing.get("type", &"")
		var at := _to_local(_mouse)
		var r: float = ForgeRules.radius_of(t) * _zoom
		var ok := _preview_fits(t, at)
		var col := Color(0.35, 0.85, 0.60, 0.95) if ok else Color(1.0, 0.35, 0.30, 0.95)
		_draw_place_ring(_to_screen(at), r, col)

	# 端口：黄点（位置由质心射线现算，与进场后完全一致）
	for p in _ports:
		var at := _to_screen(ForgeRules.port_pos(_points, float(p["angle"])))
		draw_circle(at, 4.5, Color(0.95, 0.80, 0.30, 0.95))

	if _closed and _points.size() >= 3:
		_draw_forward()


func _draw_place_ring(at: Vector2, r: float, col: Color) -> void:
	draw_arc(at, r, 0.0, TAU, 40, col, 2.5)
	draw_circle(at, 2.5, col)
	draw_line(at - Vector2(5.0, 0.0), at + Vector2(5.0, 0.0), col, 1.2)
	draw_line(at - Vector2(0.0, 5.0), at + Vector2(0.0, 5.0), col, 1.2)


## 正向箭头：**全程在屏幕坐标里画**（只有方向的旋转来自局部角度），
## 所以滚轮缩放时它的大小一动不动，永远是这个操作手柄的尺寸。
func _draw_forward() -> void:
	var dir := Vector2.RIGHT.rotated(deg_to_rad(_forward_deg))
	var c := _to_screen(ForgeRules.centroid(_points))
	draw_line(c, c + dir * ARROW_LEN, Color(1.0, 0.85, 0.35, 0.95), 2.0)
	var head := PackedVector2Array([
		c + dir * (ARROW_LEN + 6.0),
		c + dir.rotated(deg_to_rad(150.0)) * (ARROW_LEN - 5.0),
		c + dir.rotated(deg_to_rad(-150.0)) * (ARROW_LEN - 5.0),
	])
	draw_colored_polygon(head, Color(1.0, 0.85, 0.35, 0.85))
