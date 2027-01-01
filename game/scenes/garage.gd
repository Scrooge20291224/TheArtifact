extends Control

## 载具装配台（DESIGN §23 · 实验版）：**纯配置界面，没有物理**。
##
## 交互就是这么几条：
##   * 基准车体固定在屏幕正中，不动——它是这局装配的原点；
##   * 左键点托盘里的模块 → 它跟着鼠标走；
##   * 靠近任意一个**空闲端口**（绿点）就自动吸附，预览就是最终位姿，松开落位；
##   * 按住已经装好的模块拖远 → 从车上拿下来（子件就地留在屏幕上，可以再捡起来）；
##   * 滚轮转 15°，H 镜像（翻哪个轴由吸附自动选，镜像件是运行时派生对象，不落盘）。
##
## 位姿算法全在 `ModuleDef` 那一侧：端口位置与法线由多边形现算（§23.3），
## 吸附只做一件事——让两块的端口点重合、法线相反：
##   rot = angle(-目标法线) - angle(自己的法线)
##   pos = 目标端口点 - 自己的端口点.rotated(rot)
##
## 还没做：重叠提示、撤销。

const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
## 装配模型（§23.4）：托盘件怎么摆、怎么吸附，与装配间（§26.13）共用同一份。
const BuildPlan = preload("res://game/prefabs/build_plan.gd")
## 产出与回读都走它（DESIGN §23.9）：装配台只负责"这辆车现在长什么样"，
## 文件格式、校验、写盘全在那一处，进场时读的是同一份代码。
const BuildFile = preload("res://game/prefabs/build_file.gd")
## 内容根读文件：与 `BuildFile` 同一条纪律（data/builds 可能来自外置目录或 pck）。
const ContentResolver = preload("res://game/framework/content_resolver.gd")

## 吸附半径（屏幕像素）。太小手感黏不上，太大又会隔空吸。
const SNAP_DIST := 46.0
## 滚轮一次转多少度（与 DESIGN §23 的角度约定一致）
const ROT_STEP := 15.0
## 没拿模块时滚轮缩放画布（拿着的时滚轮是转角度）
const ZOOM_STEP := 1.15
const ZOOM_MIN := 0.5
const ZOOM_MAX := 3.0
## 固定不动的基准车体
const CORE_ID := &"core:demo_hull"

var _center := Vector2.ZERO
## 摆好的件全在模型里（`{def, xform, row, fixed}`）；端口占用由几何算，不再另存表。
var _plan := BuildPlan.new()
## 手上正拖着的模块：{def, xform, grab(局部抓取点), mirror, snap}
var _held: Dictionary = {}
var _hint: Label
var _mouse := Vector2.ZERO
## 读写配置：载具名、已导出列表、结果提示（成功显示真实路径，失败显示原因）
var _name_edit: LineEdit
var _saved_opt: OptionButton
var _del_saved_btn: Button
var _delete_saved_dialog: ConfirmationDialog
var _export_label: Label
## 画布缩放：只影响"看"，所有几何运算都在装配坐标系里做，所以放大不会让吸附变难
var _zoom := 1.0


func _ready() -> void:
	# 根节点不吃鼠标：空白处的左键要能落到 `_unhandled_input`；托盘按钮自己消费自己的点击
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_ui()
	_place_core()
	resized.connect(_on_resized)
	_on_resized()


func _on_resized() -> void:
	_center = size * 0.5
	if _hint != null:
		_hint.position = Vector2(16.0, size.y - 34.0)
	queue_redraw()


## 屏幕坐标 → 装配坐标（缩放只在画的时候用，几何运算一律用装配坐标）
func _to_local(screen_pos: Vector2) -> Vector2:
	return (screen_pos - _center) / _zoom


# ---------------------------------------------------------------- 托盘

func _build_ui() -> void:
	var side := PanelContainer.new()
	side.position = Vector2(12.0, 12.0)
	side.custom_minimum_size = Vector2(240.0, 0.0)
	add_child(side)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	side.add_child(col)

	var title := Label.new()
	title.text = "模块托盘"
	col.add_child(title)

	# 托盘现在有近二十件，窄屏会顶出屏幕：装进滚动容器，列表长了也能翻
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(216.0, 380.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(scroll)
	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.add_theme_constant_override("separation", 4)
	scroll.add_child(list)

	for id in ModuleDefs.ids():
		var d = ModuleDefs.get_module(id)
		if d == null or d.ballistic:
			continue
		if d.ports.is_empty():
			continue  # 没有端口的件不装配（弹药/雷达）
		var b := Button.new()
		if d.is_core:
			# 核心件也能起步建车（2026-12-18「从任意一颗核心起步」）：点它 =
			# 清空装配、以它为基准车体重新开始，不再固定死 core:demo_hull
			b.text = "［核心］%s［%d 口］" % [ModuleDefs.label(id), d.ports.size()]
			b.tooltip_text = "点它 = 清空装配，以这颗核心为基准车体重新起步\n端口：" + _port_text(d)
			b.pressed.connect(_restart_from_core.bind(id))
		else:
			b.text = "%s［%d 口］" % [ModuleDefs.label(id), d.ports.size()]
			b.tooltip_text = "端口：" + _port_text(d)
			b.pressed.connect(_spawn.bind(id))
		list.add_child(b)

	# 读写配置：装配台唯一会写文件的地方（DESIGN §23.9）；同名保存即覆盖。
	_name_edit = LineEdit.new()
	_name_edit.text = BuildFile.DEFAULT_NAME
	_name_edit.placeholder_text = "载具名"
	col.add_child(_name_edit)

	var io_row := HBoxContainer.new()
	io_row.add_theme_constant_override("separation", 4)
	col.add_child(io_row)
	var load := Button.new()
	load.text = "加载 JSON"
	load.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	load.pressed.connect(_on_import)
	io_row.add_child(load)
	var save := Button.new()
	save.text = "导出 JSON"
	save.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	save.pressed.connect(_on_export)
	io_row.add_child(save)

	# 已导出的配置：与入口界面载具下拉同一份清单，点选即填名并加载
	var saved_row := HBoxContainer.new()
	saved_row.add_theme_constant_override("separation", 4)
	col.add_child(saved_row)
	_saved_opt = OptionButton.new()
	_saved_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_saved_opt.tooltip_text = "已导出的配置：选中即载入装配台"
	_saved_opt.item_selected.connect(_on_saved_selected)
	saved_row.add_child(_saved_opt)
	_del_saved_btn = Button.new()
	_del_saved_btn.text = "删除"
	_del_saved_btn.tooltip_text = "删除下拉里选中的已导出载具 JSON"
	_del_saved_btn.pressed.connect(_on_delete_saved)
	saved_row.add_child(_del_saved_btn)
	_refresh_saved()

	_export_label = Label.new()
	_export_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_export_label.custom_minimum_size = Vector2(216.0, 0.0)
	_export_label.modulate = Color(0.7, 0.9, 0.75)
	col.add_child(_export_label)

	var back := Button.new()
	back.text = "返回入口"
	back.pressed.connect(func(): get_tree().change_scene_to_file("res://game/scenes/main_menu.tscn"))
	col.add_child(back)

	_hint = Label.new()
	_hint.text = "点托盘 → 跟着鼠标 · 靠近绿点自动吸附 · 拿着滚轮转 15° · H 镜像（翻哪个轴自动选） · 空手滚轮缩放 · 按住已装好的拖远=拆下 · 空处松手=丢弃 · 左侧下方按名字「加载 JSON」或点已导出列表回读，「导出 JSON」同名保存即覆盖 data/builds/<名字>.json"
	_hint.modulate = Color(1.0, 1.0, 1.0, 0.75)
	add_child(_hint)


func _port_text(d) -> String:
	var names := PackedStringArray()
	for p in d.ports:
		names.append(String(p.id))
	return "/".join(names)


# ---------------------------------------------------------------- 读写 build 文件

func _on_export() -> void:
	var err := _export_json(_name_edit.text)
	if err.is_empty():
		# 显示真实路径（不是 user:// 那种），玩家要能直接去文件夹里找到它
		_export_label.text = "已导出 → %s（同名覆盖）" % ProjectSettings.globalize_path(
			BuildFile.abs_path(_name_edit.text))
		_export_label.modulate = Color(0.70, 0.90, 0.75)
		_refresh_saved()
	else:
		_export_label.text = "导出失败：%s" % err
		_export_label.modulate = Color(1.0, 0.55, 0.45)


func _on_import() -> void:
	var err := _import_json(_name_edit.text)
	if err.is_empty():
		_export_label.text = "已加载 → %s（同名导出即覆盖）" % ProjectSettings.globalize_path(
			BuildFile.abs_path(_name_edit.text))
		_export_label.modulate = Color(0.70, 0.90, 0.75)
	else:
		_export_label.text = "加载失败：%s" % err
		_export_label.modulate = Color(1.0, 0.55, 0.45)


## 列出 `data/builds/*.json`（与入口界面的载具下拉同一份清单）。
## 每次进装配台都会重建场景，新导出的文件自动出现，不用手动刷新。
func _refresh_saved() -> void:
	if _saved_opt == null:
		return
	_saved_opt.clear()
	_saved_opt.add_item("已导出的配置（点选加载）")
	for rel in ContentResolver.list_files(BuildFile.DIR):
		if not rel.ends_with(".json"):
			continue
		_saved_opt.add_item(rel.get_file().get_basename())
	if _del_saved_btn != null:
		_del_saved_btn.disabled = _saved_opt.selected <= 0


func _on_saved_selected(idx: int) -> void:
	if _del_saved_btn != null:
		_del_saved_btn.disabled = idx <= 0
	if idx <= 0:
		return
	_name_edit.text = _saved_opt.get_item_text(idx)
	_on_import()


## 删掉下拉里选中的已导出配置：与主菜单载具下拉、锻造间删除同一条纪律。
func _on_delete_saved() -> void:
	var idx := _saved_opt.selected
	if idx <= 0:
		return
	var name := _saved_opt.get_item_text(idx)
	if _delete_saved_dialog == null:
		_delete_saved_dialog = ConfirmationDialog.new()
		_delete_saved_dialog.title = "删除已导出的配置"
		_delete_saved_dialog.ok_button_text = "删除"
		_delete_saved_dialog.cancel_button_text = "取消"
		_delete_saved_dialog.confirmed.connect(_do_delete_saved)
		add_child(_delete_saved_dialog)
	_delete_saved_dialog.dialog_text = "删除载具「%s」？\n\n文件：%s\n\n删掉之后撤不回来；引用了这台车的关卡会读不到它。" % [
		name, BuildFile.rel_path(name)]
	_delete_saved_dialog.set_meta(&"target", name)
	_delete_saved_dialog.popup_centered(Vector2i(460, 200))


func _do_delete_saved() -> void:
	var name := String(_delete_saved_dialog.get_meta(&"target", ""))
	if name.is_empty():
		return
	var err := BuildFile.discard(name)
	if not err.is_empty():
		_export_label.text = "删除失败：%s" % err
		_export_label.modulate = Color(1.0, 0.55, 0.45)
		return
	if BuildFile.selected == name:
		BuildFile.selected = ""
	_refresh_saved()
	_export_label.text = "已删除 %s" % BuildFile.rel_path(name)
	_export_label.modulate = Color(0.70, 0.90, 0.75)


## 读一份已导出的 json → 还原到 `_plan`。"" = 成功，否则是给人看的原因。
## 读走 ContentResolver、校验走 BuildFile.validate（与进场读的是同一条纪律），
## 还原顺序照 json 里的 modules（下次导出 mate.to 下标仍然对得上）；
## role=hull 标 fixed，保持"基准车体固定不动"的交互语义。
func _import_json(name: String) -> String:
	var rel := BuildFile.rel_path(name)
	if not ContentResolver.exists(rel):
		return "没有 %s" % rel
	var text := ContentResolver.read_text(rel)
	if text.strip_edges().is_empty():
		return "%s 读不出来或内容为空" % rel
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return "%s 不是合法的 JSON 对象" % rel
	var bad := BuildFile.validate(parsed)
	if not bad.is_empty():
		return "这份配置不可用：%s" % bad
	var items: Array = []
	for m in parsed.get("modules", []):
		var mid := StringName(String(m.get("module", "")))
		var axis := ModuleDefs.mirror_axis_of(m.get("mirror", false))
		var d = ModuleDefs.get_module(mid, {}, -1, axis)
		if d == null:
			return "%s 的模块 %s 造不出来" % [rel, String(mid)]
		var p = m.get("pos", [0.0, 0.0])
		var xf := Transform2D(deg_to_rad(float(m.get("rot", 0.0))),
			Vector2(float(p[0]), float(p[1])))
		items.append({"def": d, "xform": xf, "row": {},
			"fixed": String(m.get("role", "")) == "hull"})
	_plan.items = items
	_held = {}
	queue_redraw()
	return ""


## 把当前车写成 `data/builds/<名字>.json`。"" = 成功，否则是给人看的原因。
## 顺序就是 `_plan.items` 的顺序（车体永远第一）：`mate.to` 用的正是这个下标。
## 位置写**最终位姿**（吸附已经解好的），`mate` 另记一份端口配对供 1:1 校验。
func _export_json(name: String) -> String:
	# 端口配对由模型几何推出来（§23.4），不用在放置时另记一份
	var mate_of := {}
	for m in _plan.mates():
		mate_of[int(m["b"])] = {"to": int(m["a"]), "self": String(m["b_port"]),
			"other": String(m["a_port"])}
	var mods: Array = []
	for i in _plan.items.size():
		var it: Dictionary = _plan.items[i]
		mods.append({
			"module": String(it.def.id),
			"role": _role_of(it),
			"mirror": _mirror_value(it.def),
			"pos": [snappedf(it.xform.origin.x, 0.01), snappedf(it.xform.origin.y, 0.01)],
			"rot": snappedf(rad_to_deg(it.xform.get_rotation()), 0.01),
			"mate": mate_of.get(i, {"to": -1, "self": "", "other": ""}),
		})
	var data := {
		"schema": BuildFile.SCHEMA,
		"id": name.strip_edges(),
		"comment": "装配台导出（garage.gd）。mirror = 镜像派生件（§23.8，不落盘、只记轴：false / \"y\" 左右 / \"x\" 上下）；mate.to 是 modules 数组下标。",
		"vision": BuildFile.DEFAULT_VISION,
		"exported": Time.get_datetime_string_from_system(),
		"modules": mods,
	}
	var err := BuildFile.save(name, data)
	if not err.is_empty():
		return err
	# 写完当场回读：坏文件宁可现在报出来，也不要在进场那一刻才炸
	var bad := BuildFile.check(name)
	if not bad.is_empty():
		return "写出去的文件自己校验不过：%s" % bad
	return ""


## 这一块的装配角色：固定不动的基准车体 = 车体（核心），带炮塔 AI 的 = 炮塔。
## 其余不标（进场时它们只是焊在车上的模块）。
func _role_of(it: Dictionary) -> String:
	if bool(it.get("fixed", false)):
		return "hull"
	if ModuleAbility.first_of(it.def, Abilities.TurretAI) != null:
		return "turret"
	return ""


## 导出的镜像字段：没镜像写 `false`，镜像了写轴（`"y"` 左右 / `"x"` 上下）。
static func _mirror_value(d) -> Variant:
	var axis := String(d.mirror_axis)
	return false if axis.is_empty() else axis


# ---------------------------------------------------------------- 放置与抓取

func _place_core() -> void:
	var d = ModuleDefs.get_module(CORE_ID) if ModuleDefs.has(CORE_ID) else null
	if d == null:
		# 基准车体不在了（内容目录被清过/裁剪过）：回退到第一颗可用核心
		# （2026-12-18 用户定案「新建载具从任意一颗核心起步」，装配台同一原则）。
		for id in ModuleDefs.ids():
			var cand = ModuleDefs.get_module(id)
			if cand != null and cand.is_core and not cand.ports.is_empty():
				d = cand
				break
	if d == null:
		if _hint != null:
			_hint.text = "内容目录里没有核心件——先去锻造间勾「核心零件」锻一颗，托盘点它起步"
		push_warning("[garage] 找不到任何核心件（%s 也不在）" % String(CORE_ID))
		return
	# 基准车体固定不动：`fixed = true` 的件抓不起来
	_plan.add(d, Transform2D(0.0, Vector2.ZERO), {}, true)


## 从托盘点一颗核心件：清空当前装配，改以它为基准车体重新起步。
func _restart_from_core(id: StringName) -> void:
	var d = ModuleDefs.get_module(id)
	if d == null or not d.is_core:
		return
	_held = {}
	_plan.items.clear()
	_plan.add(d, Transform2D(0.0, Vector2.ZERO), {}, true)
	if _hint != null:
		_hint.text = "以「%s」为基准车体重新起步：继续点托盘往上拼" % ModuleDefs.label(id)
	queue_redraw()


## 托盘点一下：模块从鼠标位置开始跟着走（还没落位）。
func _spawn(id: StringName) -> void:
	var d = ModuleDefs.get_module(id)
	if d == null:
		return
	_held = {
		"def": d, "xform": Transform2D(0.0, _to_local(_mouse)),
		"grab": Vector2.ZERO, "mirror": &"",
	}
	_update_held()
	queue_redraw()


## 左键按下：从车上"拿下来"（几何上不再重合，端口自然就空出来了）。
func _grab_at(pos: Vector2) -> void:
	if not _held.is_empty():
		return
	var i := _plan.index_at(_to_local(pos))
	if i < 0:
		return
	var it: Dictionary = _plan.items[i]
	var local: Vector2 = (it.xform as Transform2D).affine_inverse() * _to_local(pos)
	_plan.remove_at(i)
	_held = {
		"def": it.def, "xform": it.xform, "grab": local,
		"mirror": it.def.mirror_axis,
	}
	_update_held()
	queue_redraw()


## 拖拽过程中算一次吸附。判据在 `BuildPlan.snap`（与装配间共用同一份）：
## 先按鼠标挑空闲端口，再用离插座最近的自身端口去插；镜像轴由插座法线算（§23.8）。
func _update_held() -> void:
	if _held.is_empty():
		return
	var snap: Dictionary = _plan.snap(_held.def, _held.xform, _to_local(_mouse),
		BuildPlan.SNAP_DIST, _held.get("mirror", &""))
	if snap.is_empty():
		_held.erase("snap")
		return
	# 镜像件换定义时就地换（`snap` 已经把轴算好并挑出该用的那份定义）
	_held.def = snap["def"]
	_held["mirror"] = snap["mirror"]
	_held["snap"] = snap


## 松开左键：吸附上了就落位，否则丢掉（拖到空白处松手 = 取消）。
func _drop() -> void:
	if _held.is_empty():
		return
	var snap = _held.get("snap")
	if snap == null:
		_held = {}
		queue_redraw()
		return
	_plan.add(_held.def, snap["xform"])
	_held = {}
	queue_redraw()


func _rotate_held(deg: float) -> void:
	if _held.is_empty():
		return
	_held.xform = BuildPlan.rotated(_held.xform, deg)
	_update_held()
	queue_redraw()


## 缩放画布，锚点是屏幕正中（基准车体）：车体永远不动，只是周围看得更清楚或更远。
func _zoom_by(factor: float) -> void:
	_zoom = clampf(_zoom * factor, ZOOM_MIN, ZOOM_MAX)
	queue_redraw()


## H：把手上的件变成镜像件 / 变回来。**翻哪个轴不用玩家管**——吸附时按"贴上去最正"
## 自动选（`ModuleDefs.upright_axis`）：挂车顶那对插座和车底那对，正确答案正好相反，
## 记这个等于让人记住旋转矩阵。镜像在数据层派生（§23.8），这里只是换一份定义。
func _flip_held() -> void:
	if _held.is_empty():
		return
	var id: StringName = _held.def.id
	# 轴对称件按 H 镜像不改变自身（45 卡）：形状本来就是镜像不变的，
	# 派生镜像副本只会把推力/舷别翻错。
	if not String(_held.def.symmetric_axis).is_empty():
		_hint.text = "轴对称件：按 H 镜像不改变自身（关于 %s 轴已对称）" \
			% String(_held.def.symmetric_axis)
		return
	var cur := StringName(_held.get("mirror", &""))
	var want: StringName = &"" if not String(cur).is_empty() else &"y"
	var d = ModuleDefs.get_module(id, {}, -1, want)
	if d == null:
		return
	_held.def = d
	_held["mirror"] = want
	_update_held()
	queue_redraw()


# ---------------------------------------------------------------- 输入

func _input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_mouse = event.position
		if not _held.is_empty():
			# 手上那块跟着鼠标走：抓取点保持在鼠标下
			var xf: Transform2D = _held.xform
			xf.origin = _to_local(_mouse) - Vector2(_held.grab).rotated(xf.get_rotation())
			_held.xform = xf
			_update_held()
			queue_redraw()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_grab_at(event.position)
			else:
				_drop()
		elif event.pressed:
			# 拿着模块：滚轮转角度；空手：滚轮缩放画布
			if event.button_index == MOUSE_BUTTON_WHEEL_UP:
				if _held.is_empty():
					_zoom_by(ZOOM_STEP)
				else:
					_rotate_held(ROT_STEP)
			elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				if _held.is_empty():
					_zoom_by(1.0 / ZOOM_STEP)
				else:
					_rotate_held(-ROT_STEP)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_H:
			_flip_held()


# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.08, 0.09, 0.11))
	# 基准点：车体永远在这儿（缩放以它为锚点，所以它不会跑）
	draw_circle(_center, 3.0, Color(0.55, 0.65, 0.75, 0.8))
	draw_arc(_center, SNAP_DIST * _zoom, 0.0, TAU, 48, Color(0.5, 0.6, 0.7, 0.10), 1.0)

	for it in _plan.items:
		_draw_module(it.def, it.xform, 1.0)

	if not _held.is_empty():
		var snap = _held.get("snap")
		var xf: Transform2D = snap["xform"] if snap != null else _held.xform
		_draw_module(_held.def, xf, 1.0 if snap != null else 0.55)
		for p in _held.def.ports:
			draw_circle(_center + (xf * p.pos) * _zoom, 3.0, Color(1.0, 0.82, 0.25, 0.9))

	# 空闲端口：绿点 + 朝外短线（短线就是法线，玩家看不见也得让调试看得见）
	for f in _plan.free_ports():
		var at: Vector2 = _center + (f["pos"] as Vector2) * _zoom
		draw_circle(at, 3.5, Color(0.35, 0.9, 0.55, 0.9))
		draw_line(at, at + (f["normal"] as Vector2) * 12.0, Color(0.35, 0.9, 0.55, 0.6), 1.5)


func _draw_module(d, xf: Transform2D, alpha: float) -> void:
	var pts := PackedVector2Array()
	for p in d.polygon:
		pts.append(_center + (xf * p) * _zoom)
	if pts.size() < 3:
		return
	var fill: Color = d.color
	fill.a = alpha
	draw_colored_polygon(pts, fill)
	var loop := pts.duplicate()
	loop.append(pts[0])
	draw_polyline(loop, Color(1.0, 1.0, 1.0, 0.55 * alpha), 1.5)
	# 炮管也画出来：不画的话"这根炮朝哪"只能导出进游戏才知道，
	# 而镜像后炮管朝后正是这样被发现的（§23.8）
	if d.barrel_len > 0.0:
		var dir: Vector2 = xf.basis_xform(Vector2.RIGHT).normalized()
		var base: Vector2 = _center + (xf * Vector2.ZERO) * _zoom
		var half: Vector2 = Vector2(-dir.y, dir.x) * (d.barrel_width * 0.5 * _zoom)
		var tip: Vector2 = base + dir * (d.barrel_len * _zoom)
		draw_colored_polygon(PackedVector2Array([
			base + half, tip + half, tip - half, base - half]),
			Color(0.13, 0.13, 0.16, alpha))
