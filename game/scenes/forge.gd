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

var _center := Vector2.ZERO
var _zoom := ZOOM_DEFAULT
var _mouse := Vector2.ZERO

## 形状（局部坐标，**已经削过角**）。`_closed` = false 时还在画。
var _points := PackedVector2Array()
var _closed := false
## 自交边对（非空 = 当前轮廓不能用；界面把这些边标红）
var _crossings: Array = []
## 已放的功能圆：{type, at}
var _functions: Array = []
## 端口：{id, angle}
var _ports: Array = []
var _port_seq := 0
## 正向（局部角度，0 = +X）
var _forward_deg := 0.0
## 拖拽状态：{kind: "vertex"/"func"/"forward", index, origin}
var _drag: Dictionary = {}

var _material: StringName = &"armor"
var _mat_pick: OptionButton
## 已有零件列表（每行一个「名字 + 删除」）
var _forged_list: VBoxContainer
var _name_edit: LineEdit
var _count_label: Label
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
	if _hint != null:
		_hint.position = Vector2(16.0, size.y - 52.0)
		_hint.custom_minimum_size = Vector2(size.x - 32.0, 0.0)
	queue_redraw()


func _to_local(screen: Vector2) -> Vector2:
	return (screen - _center) / _zoom


func _to_screen(local: Vector2) -> Vector2:
	return _center + local * _zoom


# ---------------------------------------------------------------- 左侧面板

func _build_ui() -> void:
	var side := PanelContainer.new()
	side.position = Vector2(12.0, 12.0)
	side.custom_minimum_size = Vector2(250.0, 0.0)
	add_child(side)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 6)
	side.add_child(col)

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

	# 功能：一个功能一个圆，半径固定（§24.3）
	var func_title := Label.new()
	func_title.text = "功能（点一下出一个圆）"
	col.add_child(func_title)
	for t in ForgeRules.FUNCTION_ORDER:
		var b := Button.new()
		var r := ForgeRules.radius_of(t)
		b.text = "%s · 半径 %.0f" % [ForgeRules.label_of(t), r]
		b.tooltip_text = "整圆要落在形状里，且不能与别的圆相交"
		b.pressed.connect(_add_function.bind(t))
		col.add_child(b)

	_count_label = Label.new()
	_count_label.modulate = Color(0.75, 0.8, 0.85)
	col.add_child(_count_label)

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

	# 已有零件：能造就必须能删——玩家不该为了删一件去翻 AppData（那还是隐藏目录）
	var list_title := Label.new()
	list_title.text = "已有零件（%s）" % ForgeFile.DIR
	col.add_child(list_title)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(226.0, 92.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	col.add_child(scroll)
	_forged_list = VBoxContainer.new()
	_forged_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_forged_list.add_theme_constant_override("separation", 2)
	scroll.add_child(_forged_list)
	_refresh_forged()

	var back := Button.new()
	back.text = "返回入口"
	back.pressed.connect(func(): get_tree().change_scene_to_file("res://engine/net/lobby/lobby.tscn"))
	col.add_child(back)

	_hint = Label.new()
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.modulate = Color(1.0, 1.0, 1.0, 0.75)
	add_child(_hint)
	_refresh_counts()
	_set_hint("左键逐点点出形状，点回起点或回车闭合；凹角会自动削平（只能造凸形）", false)


## 列出内容目录里现有的锻造件（`data/forged/*.json`），每行一个「名字 + 删除」。
## 从锻造间返回/重进都会重建这个场景，所以新造的件自动出现，不用手动刷新。
func _refresh_forged() -> void:
	if _forged_list == null:
		return
	for c in _forged_list.get_children():
		_forged_list.remove_child(c)
		c.queue_free()
	var files := ContentResolver.list_files(ForgeFile.DIR)
	if files.is_empty():
		var none := Label.new()
		none.text = "（还没有）"
		none.modulate = Color(1.0, 1.0, 1.0, 0.5)
		_forged_list.add_child(none)
		return
	for f in files:
		var n := f.get_file().get_basename()
		var row := HBoxContainer.new()
		var lab := Label.new()
		lab.text = n
		lab.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lab.clip_text = true
		lab.tooltip_text = ForgeFile.rel_path(n)
		row.add_child(lab)
		var del := Button.new()
		del.text = "删除"
		del.pressed.connect(_ask_delete_forged.bind(n))
		row.add_child(del)
		_forged_list.add_child(row)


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
	_count_label.text = "%s · %d 个顶点 · %d 个功能 · %d 个端口" % [
		state, _points.size(), _functions.size(), _ports.size()]


func _on_material(index: int) -> void:
	_material = StringName(String(_mat_pick.get_item_metadata(index)))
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
				_on_left_press(event.position)
			MOUSE_BUTTON_RIGHT:
				_on_right_press(event.position)
		return
	if event is InputEventKey and event.pressed and not event.echo:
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
		# 点回起点 = 闭合（比"另设一个按钮"自然，也不容易误点）
		if _points.size() >= 3 and _to_screen(_points[0]).distance_to(pos) <= HIT_VERTEX:
			_close_shape()
			return
		_add_point(_to_local(pos))
		return
	# 已闭合：手柄优先（正向 > 功能圆 > 顶点），都不是才当成"在边上加端口"
	if _hit_forward(pos):
		_drag = {"kind": "forward"}
		return
	var k := _hit_func(pos)
	if k >= 0:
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
	_points = PackedVector2Array()
	_crossings = []
	_functions = []
	_ports = []
	_port_seq = 0
	_forward_deg = 0.0
	_closed = false
	_drag = {}
	_show("", false)
	_refresh_counts()
	_set_hint("清空了，重新点形状", false)
	queue_redraw()


# ---------------------------------------------------------------- 拖拽

func _drag_move(pos: Vector2) -> void:
	match String(_drag.get("kind", "")):
		"vertex":
			_move_vertex(int(_drag["index"]), _to_local(pos))
		"func":
			var f: Dictionary = _functions[int(_drag["index"])]
			f["at"] = _to_local(pos)
			queue_redraw()
		"forward":
			var c := ForgeRules.centroid(_points)
			_forward_deg = rad_to_deg((_to_local(pos) - c).angle())
			queue_redraw()


## 拖顶点：**每次移动都重新削角**，凹角当场被绷直；削不下去（自交/面积不够）就不动。
func _move_vertex(index: int, p: Vector2) -> void:
	if index < 0 or index >= _points.size():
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

func _add_function(t: StringName) -> void:
	if not _closed:
		_set_hint("先把形状闭合（点回起点或回车），再放功能", true)
		return
	var at := _to_local(_mouse)
	if not _placeable(t, at):
		at = ForgeRules.centroid(_points)
	if not _placeable(t, at):
		_set_hint("%s 放不下：半径 %.0f 太大，或者形状已经被占满了" % [
			ForgeRules.label_of(t), ForgeRules.radius_of(t)], true)
		return
	_functions.append({"type": t, "at": at})
	_refresh_counts()
	_set_hint("放了一个%s（拖动改位置，右键删）" % ForgeRules.label_of(t), false)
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
	_refresh_counts()
	_set_hint("加了一个端口（%.0f°）：位置由质心射线现算，右键可删" % ang, false)
	queue_redraw()


# ---------------------------------------------------------------- 锻造

func _on_forge() -> void:
	if not _closed:
		_show("还没闭合形状", true)
		return
	var res := ForgeRules.fix_shape(_points)
	if String(res["error"]) != "":
		_show("形状不合法：%s" % String(res["error"]), true)
		return
	_points = res["polygon"]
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
		fns.append({"type": f["type"], "at": at.rotated(rot)})
	var entry: Dictionary = ForgeRules.build_entry(
		ForgeFile.file_name(name), norm["polygon"], _material, norm["ports"], fns)
	var err := ForgeFile.save(name, entry)
	if not err.is_empty():
		_show("锻造失败：%s" % err, true)
		return
	# 写完当场回读：文件写得出去、`ModuleDefs` 造得出来才算真造好
	var verr := ForgeFile.verify(name)
	if not verr.is_empty():
		_show("写出去的文件自己校验不过：%s" % verr, true)
		return
	_show("已锻造 → %s（装配间托盘里已经有了）" % ProjectSettings.globalize_path(
		ForgeFile.abs_path(name)), false)
	_refresh_forged()




# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.07, 0.08, 0.10))
	# 画布原点（局部 (0,0)）：缩放以它为锚，形状不会跑
	draw_circle(_center, 2.5, Color(0.50, 0.55, 0.62, 0.55))

	var pts := PackedVector2Array()
	for p in _points:
		pts.append(_to_screen(p))

	if pts.size() >= 3:
		var fill: Color = ArtifactMaterialsScript.color(_material)
		fill.a = 0.22
		draw_colored_polygon(pts, fill)
	if pts.size() >= 2:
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

	# 端口：黄点（位置由质心射线现算，与进场后完全一致）
	for p in _ports:
		var at := _to_screen(ForgeRules.port_pos(_points, float(p["angle"])))
		draw_circle(at, 4.5, Color(0.95, 0.80, 0.30, 0.95))

	if _closed and _points.size() >= 3:
		_draw_forward()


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
