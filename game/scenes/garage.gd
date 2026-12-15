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
## 产出与回读都走它（DESIGN §23.9）：装配台只负责"这辆车现在长什么样"，
## 文件格式、校验、写盘全在那一处，进场时读的是同一份代码。
const BuildFile = preload("res://game/prefabs/build_file.gd")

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
## 已装好的模块：{uid, def, xform, parent(uid), self_port, parent_port}
var _placed: Array = []
## 手上正拖着的模块：{def, xform, grab(局部抓取点), mirrored, snap}
var _held: Dictionary = {}
## 端口占用："uid:端口id" → true。**连接只认这个表**，不看几何。
var _used: Dictionary = {}
var _next_uid := 1
var _hint: Label
var _mouse := Vector2.ZERO
## 导出：载具名与结果提示（成功显示真实路径，失败显示原因）
var _name_edit: LineEdit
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
		if d == null or d.is_core or d.ballistic:
			continue
		if d.ports.is_empty():
			continue  # 没有端口的件不装配（弹药/雷达）
		var b := Button.new()
		b.text = "%s［%d 口］" % [ModuleDefs.label(id), d.ports.size()]
		b.tooltip_text = "端口：" + _port_text(d)
		b.pressed.connect(_spawn.bind(id))
		list.add_child(b)

	# 导出：装配台唯一会写文件的地方（DESIGN §23.9）
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	col.add_child(row)
	_name_edit = LineEdit.new()
	_name_edit.text = BuildFile.DEFAULT_NAME
	_name_edit.placeholder_text = "载具名"
	_name_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_name_edit)
	var save := Button.new()
	save.text = "导出 JSON"
	save.pressed.connect(_on_export)
	row.add_child(save)

	_export_label = Label.new()
	_export_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_export_label.custom_minimum_size = Vector2(216.0, 0.0)
	_export_label.modulate = Color(0.7, 0.9, 0.75)
	col.add_child(_export_label)

	var back := Button.new()
	back.text = "返回入口"
	back.pressed.connect(func(): get_tree().change_scene_to_file("res://engine/net/lobby/lobby.tscn"))
	col.add_child(back)

	_hint = Label.new()
	_hint.text = "点托盘 → 跟着鼠标 · 靠近绿点自动吸附 · 拿着滚轮转 15° · H 镜像（翻哪个轴自动选） · 空手滚轮缩放 · 按住已装好的拖远=拆下 · 空处松手=丢弃 · 左侧下方「导出 JSON」存成 data/builds/<名字>.json"
	_hint.modulate = Color(1.0, 1.0, 1.0, 0.75)
	add_child(_hint)


func _port_text(d) -> String:
	var names := PackedStringArray()
	for p in d.ports:
		names.append(String(p.id))
	return "/".join(names)


# ---------------------------------------------------------------- 导出

func _on_export() -> void:
	var err := _export_json(_name_edit.text)
	if err.is_empty():
		# 显示真实路径（不是 user:// 那种），玩家要能直接去文件夹里找到它
		_export_label.text = "已导出 → %s" % ProjectSettings.globalize_path(
			BuildFile.abs_path(_name_edit.text))
		_export_label.modulate = Color(0.70, 0.90, 0.75)
	else:
		_export_label.text = "导出失败：%s" % err
		_export_label.modulate = Color(1.0, 0.55, 0.45)


## 把当前车写成 `data/builds/<名字>.json`。"" = 成功，否则是给人看的原因。
## 顺序就是 `_placed` 的顺序（车体永远第一）：`mate.to` 用的正是这个下标。
## 位置写**最终位姿**（吸附已经解好的），`mate` 另记一份端口配对供 1:1 校验。
func _export_json(name: String) -> String:
	var index_of := {}
	for i in _placed.size():
		index_of[int(_placed[i].uid)] = i
	var mods: Array = []
	for it in _placed:
		var mate := {"to": -1, "self": "", "other": ""}
		var parent := int(it.parent)
		if parent >= 0 and index_of.has(parent):
			mate = {
				"to": int(index_of[parent]),
				"self": String(it.self_port),
				"other": String(it.parent_port),
			}
		mods.append({
			"module": String(it.def.id),
			"role": _role_of(it),
			"mirror": _mirror_value(it.def),
			"pos": [snappedf(it.xform.origin.x, 0.01), snappedf(it.xform.origin.y, 0.01)],
			"rot": snappedf(rad_to_deg(it.xform.get_rotation()), 0.01),
			"mate": mate,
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
	for ab in it.def.abilities:
		if ab is Abilities.TurretAI:
			return "turret"
	return ""


## 导出的镜像字段：没镜像写 `false`，镜像了写轴（`"y"` 左右 / `"x"` 上下）。
static func _mirror_value(d) -> Variant:
	var axis := String(d.mirror_axis)
	return false if axis.is_empty() else axis


# ---------------------------------------------------------------- 放置与抓取

func _place_core() -> void:
	var d = ModuleDefs.get_module(CORE_ID)
	if d == null:
		push_error("[garage] 基准车体 %s 造不出来" % String(CORE_ID))
		return
	_placed.append({
		"uid": _next_uid, "def": d, "xform": Transform2D(0.0, Vector2.ZERO),
		"parent": -1, "self_port": "", "parent_port": "", "fixed": true,
	})
	_next_uid += 1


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


## 左键按下：从车上"拿下来"（先释放它占的两个端口，再变成手上的模块）。
func _grab_at(pos: Vector2) -> void:
	if not _held.is_empty():
		return
	for i in range(_placed.size() - 1, -1, -1):
		var it: Dictionary = _placed[i]
		if bool(it.get("fixed", false)):
			continue  # 基准车体固定不动，抓不起来
		var local: Vector2 = it.xform.affine_inverse() * _to_local(pos)
		if not Geometry2D.is_point_in_polygon(local, it.def.polygon):
			continue
		_release_links(it)
		_placed.remove_at(i)
		_held = {
			"def": it.def, "xform": it.xform, "grab": local,
			"mirror": it.def.mirror_axis,
		}
		_update_held()
		queue_redraw()
		return


## 断开一块模块的所有连接：自己那两个端口、以及"挂在我身上"的子件（子件不跟着消失，
## 就地留在屏幕上，父引用清空——它们还在，只是不再焊着）。
func _release_links(it: Dictionary) -> void:
	if not String(it.self_port).is_empty():
		_used.erase("%d:%s" % [int(it.uid), String(it.self_port)])
	if int(it.parent) >= 0:
		_used.erase("%d:%s" % [int(it.parent), String(it.parent_port)])
	for other in _placed:
		if int(other.parent) != int(it.uid):
			continue
		_used.erase("%d:%s" % [int(other.uid), String(other.self_port)])
		other.parent = -1
		other.self_port = ""
		other.parent_port = ""


func _free_ports() -> Array:
	var out: Array = []
	for it in _placed:
		for p in it.def.ports:
			if _used.has("%d:%s" % [int(it.uid), String(p.id)]):
				continue
			out.append({
				"uid": int(it.uid), "id": String(p.id),
				"pos": it.xform * p.pos,
				"normal": p.normal.rotated(it.xform.get_rotation()),
			})
	return out


## 拖拽过程中算一次吸附。判据分两步，为的是"吸到你指的那个插座，用的是你转到前面的那张脸"：
##   ① 先用**鼠标**挑空闲端口（超过 SNAP_DIST 不吸）——所以指着车尾不会跳到车头；
##   ② 再用**离那个插座最近**的自身端口去插——转一下模块，贴上去的面就跟着换。
## 第二步如果也按鼠标挑，端口到光标的距离几乎一样（抓着模块中心），就会永远用同一个面。
func _update_held() -> void:
	if _held.is_empty():
		return
	var m := _to_local(_mouse)
	var target: Dictionary = {}
	var best_d := SNAP_DIST
	for f in _free_ports():
		var d: float = m.distance_to(f.pos)
		if d < best_d:
			best_d = d
			target = f
	if target.is_empty():
		_held.erase("snap")
		return
	var p = null
	var pd := INF
	for cand in _held.def.ports:
		var dist: float = (_held.xform * cand.pos).distance_to(Vector2(target.pos))
		if dist < pd:
			pd = dist
			p = cand
	if p == null:
		_held.erase("snap")
		return
	# 镜像件：**翻哪个轴不让玩家记**，由插座法线算（§23.8）——
	# 挂到车顶那对插座和车底那对，正确答案正好相反，背下来不如算出来。
	var mir := StringName(_held.get("mirror", &""))
	if not String(mir).is_empty():
		var ax := ModuleDefs.upright_axis(_held.def.id, p.id, Vector2(target.normal))
		if not String(ax).is_empty() and ax != mir:
			var nd = ModuleDefs.get_module(_held.def.id, {}, -1, ax)
			var np = nd.port(p.id) if nd != null else null
			if np != null:
				_held.def = nd
				_held["mirror"] = ax
				p = np
	# 法线相反、端口点重合：公式在 ModuleDef 那一侧（与以后的自动拼装共用一份）
	_held["snap"] = {
		"parent": int(target.uid), "parent_port": String(target.id), "self_port": String(p.id),
		"xform": ModuleDef.mated_xform(p, target.pos, target.normal),
	}


## 松开左键：吸附上了就落位，否则丢掉（拖到空白处松手 = 取消）。
func _drop() -> void:
	if _held.is_empty():
		return
	var snap = _held.get("snap")
	if snap == null:
		_held = {}
		queue_redraw()
		return
	var uid := _next_uid
	_next_uid += 1
	_placed.append({
		"uid": uid, "def": _held.def, "xform": snap["xform"],
		"parent": int(snap["parent"]), "self_port": String(snap["self_port"]),
		"parent_port": String(snap["parent_port"]),
	})
	_used["%d:%s" % [uid, String(snap["self_port"])]] = true
	_used["%d:%s" % [int(snap["parent"]), String(snap["parent_port"])]] = true
	_held = {}
	queue_redraw()


func _rotate_held(deg: float) -> void:
	if _held.is_empty():
		return
	var xf: Transform2D = _held.xform
	# Transform2D 没有可写的 rotation 属性，绕自身原点转就重造一个
	_held.xform = Transform2D(xf.get_rotation() + deg_to_rad(deg), xf.origin)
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

	for it in _placed:
		_draw_module(it.def, it.xform, 1.0)

	if not _held.is_empty():
		var snap = _held.get("snap")
		var xf: Transform2D = snap["xform"] if snap != null else _held.xform
		_draw_module(_held.def, xf, 1.0 if snap != null else 0.55)
		for p in _held.def.ports:
			draw_circle(_center + (xf * p.pos) * _zoom, 3.0, Color(1.0, 0.82, 0.25, 0.9))

	# 空闲端口：绿点 + 朝外短线（短线就是法线，玩家看不见也得让调试看得见）
	for f in _free_ports():
		var at: Vector2 = _center + f.pos * _zoom
		draw_circle(at, 3.5, Color(0.35, 0.9, 0.55, 0.9))
		draw_line(at, at + f.normal * 12.0, Color(0.35, 0.9, 0.55, 0.6), 1.5)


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
