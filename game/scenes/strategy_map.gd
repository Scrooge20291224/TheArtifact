extends Node2D

## 战略地图（DESIGN §25.12）：**独立的一层，不是关卡**。
##
## 与战术关的分工：
##   * 这里只有一张横纵网格 + 一艘在地图上走的船，不加载 `LevelLoader`、不摆 NPC；
##   * 战术关才是"关卡"：每格**第一次真正进关**时才按地形标签选模板，生成
##     `user://strategy/levels/<x>_<y>.json`，Enter 才带着它切到 arena。
##   * 巡航导弹（§25.14）：左键选中射程内的一格 → 进那一关点具体目标 →
##     回本图看着它飞过去 → 飞到才带着计划进关，导弹从对应边界进场。
##
## 三条判定口径（都收在 `engine/strategy/grid.gd` 里，方便单测）：
##   1. **位置是连续坐标，单位 = 格**。玩家不是"站在某个格指针上"，
##      所以贴边、跨线、斜走都是连续的；格只由 `floor(位置)` 派生。
##   2. **战略武器射程按坐标直线算**（圆，格为单位），**命中判定 = 落点所在格**。
##      打不到那么远时落点截在射程边上，判的仍是"那个落点落在哪一格"。
##   3. 每格**lazy 生成、之后不重写**：在图上走动不落盘，进入战术关那一刻才生成；
##      同格再进来直接复用已有文件。
##
## 绘制顺序：本节点自己 `_draw`（地面 → 格 → 线 → 范围 → 玩家），HUD 是 CanvasLayer。

const StrategyGrid = preload("res://engine/strategy/grid.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const Fleet = preload("res://engine/strategy/fleet.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")

const MAP_PATH := "data/strategy/map.json"
## 人在地图上站的位置（格单位）。**落盘**，和格副本 / 舰队一样属于战役进度：
## 战术关的状态存了、人却每次回到起点，等于"打下来的地还得重新走过去"。
const AVATAR_PATH := "user://strategy/avatar.json"
const ARENA := "res://game/scenes/arena.tscn"
## 进战术关之前先选编队（§26.12 P4）：这个场景的「出击」才真正切到 ARENA。
const DEPLOY_SELECT := "res://game/scenes/deploy_select.tscn"

const LOBBY := "res://engine/net/lobby/lobby.tscn"
## 舰队配置 / 装配间（§26.5）。从战略图进、回战略图，位置由 `_saved_pos` 记住。
const FLEET_CONFIG := "res://game/scenes/fleet_config.tscn"
## 巡航导弹在战略图上的飞行速度（格/秒）：只影响"看它飞过去"的节奏，不影响战术关里那一发。
const MISSILE_MAP_SPEED := 9.0

const C_BG := Color(0.055, 0.065, 0.085)
const C_CELL := Color(0.085, 0.100, 0.125)
const C_GENERATED := Color(0.115, 0.145, 0.175)
const C_CURRENT := Color(0.145, 0.255, 0.320)
const C_GRID := Color(0.22, 0.26, 0.30, 0.85)
const C_BORDER := Color(0.55, 0.68, 0.78)
const C_TAG := Color(0.62, 0.72, 0.78, 0.80)
const C_PLAYER := Color(0.85, 0.95, 1.0)
const C_RANGE := Color(0.40, 0.75, 0.95, 0.55)
const C_LAND := Color(1.0, 0.45, 0.35)
const C_MOUSE := Color(0.85, 0.90, 0.60, 0.90)

## 玩家位置跨场景保留：内存里这一份保证"同一局内不丢"，`AVATAR_PATH` 保证
## "关掉游戏再打开也不丢"。两者同源——`_remember()` 同时写这两处。
static var _saved_pos := Vector2.INF

var _map: Dictionary = {}
var _cols := 0
var _rows := 0
var _cell_px := 56.0
var _speed := 2.6
## 舰队速度（§26 P1）：`_speed` 的来源。
##   `known` = 账本里至少有一台自己能走的载具，`cells_per_s` 就是大地图速度；
##   否则退回 `map.json` 的 `move_speed`——那是**人自己走过去**的速度，
##   不是舰队速度（P4 之前玩家根本没有舰队，这条兜底必须留着，否则一步都走不动）。
var _fleet: Dictionary = {}
var _range := 5.0
## 玩家位置（格单位，连续）
var _pos := Vector2.ZERO
## 当前所在格（`floor(_pos)`，跨格只换标记，不生成关卡）
var _cell := Vector2i(-1, -1)
## 地图左上角在屏幕上的位置（随窗口居中）
var _origin := Vector2.ZERO
## **已经生成过**战术关的格：Vector2i → `ensure_level` 的结果（诊断 "路径 / 模板"）。
## 生成是 lazy 的：只有真正进战术关（Enter / 点目标 / 导弹抵达）那一刻才落盘，
## 在战略图上走过路过**不生成**，所以这张表里没有"只是路过"的格。
var _generated: Dictionary = {}
## 鼠标位置（格单位）、鼠标所在格、是否在地图里
var _mouse := Vector2.ZERO
var _mouse_cell := Vector2i(-1, -1)
var _mouse_inside := false
## 战略图上正在飞的那一枚：{from, to, cell, dir, t, dur, pos}（格单位）。
## 空 = 没有导弹在飞。
var _flight: Dictionary = {}
## 当前选的弹头（WARHEAD_*）。回关卡点目标时随计划带过去。
var _warhead := StrikePlan.WARHEAD_HE

var _title: Label
var _info: Label
var _status_label: Label
var _hint: Label
var _back: Button
var _fleet_btn: Button


## 重置战役进度（主菜单的"重置"键）：删光所有已生成的格，并把
## "回到战略图时站在哪"也清掉——否则重置后打开地图还会站在老位置。
## 模板不动，已经捕获的舰队也一起解散（§25.17：舰队是战役进度的一部分，
## 留着它就会出现"格全清了、船还在"这种半新半旧的存档）。
## 返回删掉的格文件数（给菜单显示）。
static func reset_campaign() -> int:
	_saved_pos = Vector2.INF
	if FileAccess.file_exists(AVATAR_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(AVATAR_PATH))
	Fleet.clear()
	# 舰队账本（§26）是同一份进度的另一个面：载具清单 + 资源桶。
	# 只清旧的 `fleet.json` 会留下"格清空了、账本里还有船"的半新半旧存档。
	PlayerFleet.clear()
	return StrategyLevelForge.clear_all()


func _ready() -> void:
	var text := ContentResolver.read_text(MAP_PATH)
	var parsed = JSON.parse_string(text) if not text.is_empty() else null
	if not (parsed is Dictionary):
		push_error("[strategy] 读不到战略地图 %s（%s）" % [MAP_PATH, ContentResolver.source_of(MAP_PATH)])
		return
	_map = parsed
	_cols = maxi(int(_map.get("cols", 0)), 1)
	_rows = maxi(int(_map.get("rows", 0)), 1)
	_cell_px = maxf(float(_map.get("cell_px", 56.0)), 8.0)
	_range = maxf(float(_map.get("weapon_range", 5.0)), 0.0)
	_refresh_speed()
	var start: Array = _map.get("player_start", [0.5, 0.5])
	_pos = Vector2(float(start[0]), float(start[1]))
	# 位置优先级：内存里的（同一局内刚走过）→ 盘上的（上次关掉游戏时站在哪）→ 出生点。
	if not _saved_pos.is_finite():
		_saved_pos = _read_avatar()
	if _saved_pos.is_finite():
		_pos = _saved_pos
	_pos = StrategyGrid.clamp_pos(_pos, _cols, _rows)
	# 从战术图"进出口 Nature"离开回来的：按"哪条边 + 沿边比例"把玩家点放到
	# 这一格的边境内侧（缩一点点，仍在这一格）。优先级高于上次记住的位置。
	var pending := CampaignPlan.take_exit()
	if not pending.is_empty():
		_pos = StrategyGrid.edge_position(
			pending.get("cell", _cell), pending.get("edge", &""),
			float(pending.get("ratio", 0.5)))
		_remember(_pos)
	# 已经生成过的格（上一局 / 上一轮的产物）：只用来上色与计数，不碰文件内容。
	for cell in StrategyLevelForge.existing_cells():
		_generated[cell] = {
			"ok": true, "created": false, "path": StrategyLevelForge.level_path(cell),
			"tag": StrategyLevelForge.tag_at(_map, cell), "template": "", "error": "",
		}
	_warhead = StrikePlan.warhead
	_build_ui()
	get_viewport().size_changed.connect(_layout)
	_layout()
	# 只记"当前站在哪一格"，**不在这里落盘**：出生格也一样，进关时才生成。
	_enter_cell(StrategyGrid.cell_of(_pos))
	# 开局把玩家自己的默认载具发进舰队账本（§26.12：账本里本来就该有它）。
	# 只发一次；玩家已有的船不动，重置战役后重新发。
	var starter := PlayerFleet.ensure_starter("player_demo", StrategyGrid.cell_of(_pos))
	if bool(starter["ok"]):
		print("[strategy] 初始载具入账：%s" % String(starter["id"]))
	print("[strategy] 战略地图 %d×%d · 起点 %s · 射程 %.1f 格 · 产物 %s"
		% [_cols, _rows, str(_pos), _range, ProjectSettings.globalize_path(StrategyLevelForge.OUT_DIR)])
	# 从关卡里点完目标回来：导弹该出场了（可见飞行，飞到目标格才加载那一关）。
	if StrikePlan.mode == StrikePlan.MODE_ARMED:
		_start_flight()


func _process(delta: float) -> void:
	if _map.is_empty():
		return
	# 导弹在飞的时候地图照常可以走（它是"已经发射出去"的东西，不该锁人）
	if not _flight.is_empty():
		_tick_flight(delta)
	var dir := Input.get_vector("left", "right", "up", "down")
	if dir == Vector2.ZERO:
		# 方向键不在 InputMap 里（WASD 才是），但战略图上用方向键更顺手，这里直接读键
		dir = Vector2(
			float(Input.is_key_pressed(KEY_RIGHT)) - float(Input.is_key_pressed(KEY_LEFT)),
			float(Input.is_key_pressed(KEY_DOWN)) - float(Input.is_key_pressed(KEY_UP)))
	if dir == Vector2.ZERO:
		return
	var before := _pos
	_pos = StrategyGrid.move(_pos, dir, _speed, delta, _cols, _rows)
	var moved := _pos.distance_to(before)
	if moved <= 0.0:
		return
	# 燃料按**轨迹长度**扣（§26.2，用户 2026-12-17 定）：走了多少就烧多少，不满一格也扣。
	# 每帧写盘太贵，这里只改内存；跨格 / 离开地图时统一 `save()`。
	var rate := PlayerFleet.fleet_fuel_per_cell()
	if rate > 0.0:
		var need := rate * moved
		var left := float(PlayerFleet.resources().get("fuel", 0.0))
		if need > left + 0.0001:
			_pos = before
			_set_status("燃料不够：走这 %.2f 格要 %.2f，桶里只剩 %.2f（去拆解 / 拾取补给）"
				% [moved, need, left])
			queue_redraw()
			return
		PlayerFleet.add_resource(&"fuel", -need, false)
	# 内存里逐帧记住（零成本）；**写盘**只在跨格与离开地图那两处做，不逐帧做 IO。
	_saved_pos = _pos
	var cell := StrategyGrid.cell_of(_pos)
	if cell != _cell:
		# 跨格 = 存档点：把这一路扣掉的燃料一并落盘
		PlayerFleet.save()
		_enter_cell(cell)
	else:
		_refresh()
	queue_redraw()


func _unhandled_input(event: InputEvent) -> void:
	if _map.is_empty():
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_ENTER, KEY_KP_ENTER:
				# 先标记已处理再切场景：`change_scene_to_file` 会把本节点从树上摘掉，
				# 之后再 `get_viewport()` 就是 null（Cannot call method on a null value）。
				get_viewport().set_input_as_handled()
				_enter_tactical()
			KEY_ESCAPE:
				get_viewport().set_input_as_handled()
				_back_to_lobby()
			KEY_1:
				_set_warhead(StrikePlan.WARHEAD_HE)
			KEY_2:
				_set_warhead(StrikePlan.WARHEAD_NUKE)
		return
	if event is InputEventMouseMotion:
		_update_mouse(event.position)
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		_update_mouse(event.position)
		if _mouse_inside:
			_pick_cell(_mouse_cell)


# ---------------------------------------------------------------- 移动 / 访问

## 走到某格：**只换"当前格"，不生成任何文件**。
## 关卡副本是 lazy 的——路过不算访问；真要进战术关时才 `ensure_level` 落盘。
## 因此图上亮色的格 = 已经有副本的格，与"走过就算"无关。
func _enter_cell(cell: Vector2i) -> void:
	_cell = cell
	var res: Dictionary = _generated.get(cell, {})
	if res.is_empty():
		_set_status("格 %d,%d · %s · 尚未生成（进关时才生成）"
			% [cell.x, cell.y, _tag_label(_tag_of(cell))])
	else:
		_set_status("格 %d,%d · %s · 已有战术关 %s"
			% [cell.x, cell.y, _tag_label(_tag_of(cell)), String(res.get("path", ""))])
	# 跨格 = 一个天然的存档点：写盘一次，比重开游戏时退回上一格好。
	_remember(_pos)
	_refresh()
	queue_redraw()


## Enter：带着当前格的关卡文件进战术关。切场景的方式与 lobby 的 `--level` 完全同一条路。
func _enter_tactical() -> void:
	var cell := _cell
	var res: Dictionary = _generated.get(cell, {})
	# 没记录（没进过这一格）、或文件被外部删掉 → 就在这一刻生成（lazy 的唯一入口）
	if res.is_empty() or not FileAccess.file_exists(String(res.get("path", ""))):
		res = StrategyLevelForge.ensure_level(_map, cell)
		_generated[cell] = res
	if not bool(res.get("ok", false)):
		_set_status("进不了格 %d,%d：%s" % [cell.x, cell.y, String(res.get("error", "未知原因"))])
		return
	_remember(_pos)
	var path := String(res["path"])
	ContentResolver.set_level_file(path)
	# 普通进关不是打击：把任何半截计划清掉，免得关卡里的导演误以为要打。
	StrikePlan.clear()
	# 战役进关：选**离玩家最近的那条边**，关卡里从那条边的进出口区随机出生。
	var edge := StrategyGrid.nearest_edge(_pos, cell)
	var ratio := StrategyGrid.edge_ratio(_pos, cell, edge)
	CampaignPlan.begin_player(cell, edge, ratio)
	print("[strategy] 进入战术关 %s（格 %d,%d · %s · 从%s %.2f 处进场）"
		% [path, cell.x, cell.y, _tag_label(_tag_of(cell)), CampaignPlan.edge_label(edge), ratio])
	# 先选出击编队（§26.12 P4）：这一格、这条边、这个比例已经定好，
	# 编队场景的「出击」直接进 ARENA；它只负责往 `CampaignPlan.deploy_ids` 里放列表。
	get_tree().change_scene_to_file(DEPLOY_SELECT)


func _back_to_lobby() -> void:
	_remember(_pos)
	# 战略地图是"局外"，回主菜单时必须撤掉关卡文件，免得下一次单人开局误用这一格。
	ContentResolver.set_level_file("")
	# 半截的打击计划也一并丢掉：观瞄/在飞状态不该跨出这一局。
	_flight.clear()
	StrikePlan.clear()
	get_tree().change_scene_to_file(LOBBY)


## 进舰队配置（装配间，§26.5 / §26.12）。位置先记住：那个场景返回时读的是
## 静态的 `_saved_pos`，所以回来还站在原处。
func _open_fleet_config() -> void:
	_remember(_pos)
	get_tree().change_scene_to_file(FLEET_CONFIG)


# ---------------------------------------------------------------- 位置落盘

## 记住人站在哪：**内存 + 盘**两处一起写。所有"要离开地图"的出口都走它，
## 所以下次进来（哪怕中间关过游戏）还是原地，不用从 `player_start` 重新走一遍。
static func _remember(p: Vector2) -> void:
	_saved_pos = p
	_write_avatar(p)


## 关掉窗口 / 切场景时兜底再写一次：`_process` 只更新内存，最后一小段没跨格的位移
## 就靠这一次落盘留住。
func _exit_tree() -> void:
	if _saved_pos.is_finite():
		_write_avatar(_saved_pos)
	# 逐帧扣的燃料只改了内存，离开地图时补一次落盘（§26.2）
	PlayerFleet.save()


static func _read_avatar() -> Vector2:
	if not FileAccess.file_exists(AVATAR_PATH):
		return Vector2.INF
	var f := FileAccess.open(AVATAR_PATH, FileAccess.READ)
	if f == null:
		return Vector2.INF
	var text := f.get_as_text()
	f.close()
	var doc = JSON.parse_string(text)
	if not (doc is Dictionary):
		push_error("[strategy] %s 不是合法 JSON 对象（当作没存过）" % AVATAR_PATH)
		return Vector2.INF
	var pos = doc.get("pos", [])
	if not (pos is Array) or (pos as Array).size() < 2:
		return Vector2.INF
	var p := Vector2(float(pos[0]), float(pos[1]))
	# 存档被改坏时宁可当作没存过，也不要拿一个 NaN / 无穷把整张地图算废。
	return p if p.is_finite() else Vector2.INF


static func _write_avatar(p: Vector2) -> void:
	if not p.is_finite():
		return
	var dir := AVATAR_PATH.get_base_dir()
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir)):
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(AVATAR_PATH, FileAccess.WRITE)
	if f == null:
		push_error("[strategy] 写不了 %s（错误码 %d）" % [AVATAR_PATH, FileAccess.get_open_error()])
		return
	f.store_string(JSON.stringify({
		"schema": 1,
		"pos": [p.x, p.y],
		"saved_at": Time.get_datetime_string_from_system(true),
	}, "\t", false) + "\n")
	f.close()


# ---------------------------------------------------------------- 选格 / 巡航导弹打击

## 鼠标位置 → 格单位。地图外不算格（不画高亮、点击也不选格）。
func _update_mouse(screen: Vector2) -> void:
	_mouse = StrategyGrid.to_pos(screen, _cell_px, _origin)
	var map_px := Vector2(_cols, _rows) * _cell_px
	_mouse_inside = Rect2(_origin, map_px).has_point(screen)
	_mouse_cell = Vector2i(-1, -1)
	if _mouse_inside:
		_mouse_cell = StrategyGrid.cell_of(StrategyGrid.clamp_pos(_mouse, _cols, _rows))
	queue_redraw()


## 战略图点了一格：射程内才可打，然后**进这一格的战术关去点具体目标**。
## 射程仍是坐标直线（圆）、判定点取格中心——和"落点落在哪一格"同一套口径。
func _pick_cell(cell: Vector2i) -> void:
	if not StrategyGrid.in_bounds(cell, _cols, _rows):
		return
	if not _flight.is_empty():
		var flying: Vector2i = _flight["cell"]
		_set_status("上一枚还在飞（目标格 %d,%d）" % [flying.x, flying.y])
		return
	var aim := StrategyGrid.cell_center(cell)
	if not StrategyGrid.in_range(_pos, aim, _range):
		_set_status("格 %d,%d 超出射程（%.1f 格，射程 %.1f 格）"
			% [cell.x, cell.y, _pos.distance_to(aim), _range])
		return
	var res: Dictionary = StrategyLevelForge.ensure_level(_map, cell)
	_generated[cell] = res
	if not bool(res.get("ok", false)):
		_set_status("格 %d,%d 生成不了战术关：%s" % [cell.x, cell.y, String(res.get("error", ""))])
		return
	StrikePlan.begin_targeting(cell, _warhead)
	# 战略武器选点不是玩家进关：不能带任何"玩家进场"状态（也不生成玩家）。
	CampaignPlan.clear()
	_remember(_pos)
	ContentResolver.set_level_file(String(res["path"]))
	print("[strategy] 进关卡点目标：格 %d,%d · 弹头 %s · %s"
		% [cell.x, cell.y, StrikePlan.warhead_label(), String(res["path"])])
	get_tree().change_scene_to_file(ARENA)


func _set_warhead(w: String) -> void:
	_warhead = w
	StrikePlan.warhead = w
	_set_status("弹头：%s（1 = 常规 · 2 = 核）" % StrikePlan.warhead_label(w))
	_refresh()


## 导弹在战略图上起飞：从玩家位置直线飞向"目标格内那个点"。
## 方向也在这里定下来——进关卡后从哪一侧边界进场，就是它飞来的那一侧。
func _start_flight() -> void:
	var cell := StrikePlan.cell
	var to := Vector2(cell) + StrikePlan.target_uv
	var from := _pos
	var dist := from.distance_to(to)
	var dir := (to - from).normalized() if dist > 0.001 else Vector2.RIGHT
	_flight = {
		"from": from, "to": to, "cell": cell, "dir": dir, "pos": from,
		"t": 0.0, "dur": maxf(dist / MISSILE_MAP_SPEED, 0.35),
	}
	var line := "巡航导弹发射：格 %d,%d · 弹头 %s · 飞行 %.1fs" % [
		cell.x, cell.y, StrikePlan.warhead_label(), float(_flight["dur"])]
	print("[strategy] " + line)
	_set_status(line)
	_refresh()
	queue_redraw()


func _tick_flight(delta: float) -> void:
	var dur := maxf(float(_flight["dur"]), 0.001)
	var t := minf(float(_flight["t"]) + delta, dur)
	_flight["t"] = t
	_flight["pos"] = Vector2(_flight["from"]).lerp(Vector2(_flight["to"]), t / dur)
	if t >= dur - 0.0001:
		_arrive()


## 飞到了：带着弹头与进场方向进那一格的战术关，导弹在关卡里从边界飞进来。
func _arrive() -> void:
	var cell: Vector2i = _flight["cell"]
	var dir: Vector2 = _flight["dir"]
	var res: Dictionary = StrategyLevelForge.ensure_level(_map, cell)
	_generated[cell] = res
	if not bool(res.get("ok", false)):
		_flight.clear()
		StrikePlan.clear()
		_set_status("打击取消：格 %d,%d 生成不了战术关（%s）"
			% [cell.x, cell.y, String(res.get("error", ""))])
		queue_redraw()
		return
	StrikePlan.begin_strike(dir, _warhead)
	CampaignPlan.clear()
	_remember(_pos)
	ContentResolver.set_level_file(String(res["path"]))
	print("[strategy] 导弹抵达格 %d,%d → 进关（进场方向 %s）· %s"
		% [cell.x, cell.y, str(dir), String(res["path"])])
	get_tree().change_scene_to_file(ARENA)


# ---------------------------------------------------------------- 界面

func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)

	_title = _make_label(layer, 22)
	_title.position = Vector2(18.0, 10.0)
	_info = _make_label(layer, 14)
	_info.position = Vector2(18.0, 42.0)
	_status_label = _make_label(layer, 13)
	_status_label.position = Vector2(18.0, 68.0)
	_status_label.modulate = Color(1.0, 0.86, 0.62)
	_hint = _make_label(layer, 13)
	_hint.modulate = Color(0.75, 0.82, 0.88)
	_hint.text = "WASD / 方向键 移动（连续坐标，格只做判定）· 左键 选格打击（射程 %.1f 格，进关卡点目标）· 1 常规 / 2 核弹头 · Enter 进入本格战术关 · Esc 回主菜单" % _range

	_back = Button.new()
	_back.text = "回主菜单"
	_back.pressed.connect(_back_to_lobby)
	layer.add_child(_back)

	_fleet_btn = Button.new()
	_fleet_btn.text = "舰队配置"
	_fleet_btn.pressed.connect(_open_fleet_config)
	layer.add_child(_fleet_btn)


func _make_label(parent: Node, font_size: int) -> Label:
	var lab := Label.new()
	lab.add_theme_font_size_override("font_size", font_size)
	parent.add_child(lab)
	return lab


func _layout() -> void:
	if _map.is_empty():
		return
	var vp := get_viewport_rect().size
	var map_px := Vector2(_cols, _rows) * _cell_px
	# 地图居中、略往下：上面留给标题，下面留给提示行
	_origin = ((vp - map_px) * 0.5 + Vector2(0.0, 18.0)).round()
	if _hint != null:
		_hint.position = Vector2(18.0, vp.y - 32.0)
	if _back != null:
		_back.position = Vector2(vp.x - 124.0, 12.0)
		_back.custom_minimum_size = Vector2(108.0, 32.0)
	if _fleet_btn != null:
		_fleet_btn.position = Vector2(vp.x - 244.0, 12.0)
		_fleet_btn.custom_minimum_size = Vector2(112.0, 32.0)
	queue_redraw()


func _refresh() -> void:
	if _title == null:
		return
	_refresh_speed()
	_title.text = "战略地图 · %d × %d 格" % [_cols, _rows]
	_info.text = "位置 (%.2f, %.2f) · 格 (%d,%d) %s · 已生成 %d / %d · 射程 %.1f 格 · 弹头 %s · %s" % [
		_pos.x, _pos.y, _cell.x, _cell.y, _tag_label(_tag_of(_cell)),
		_generated.size(), _cols * _rows, _range, StrikePlan.warhead_label(_warhead),
		_speed_text()]


## 大地图速度 = 舰队巡航速度（§26.2）。账本每换一次（捕获 / 运载 / 改装）都要重算，
## 所以这里不做缓存，> 跨格与刚进地图时各算一次，成本只是几次乘加。
func _refresh_speed() -> void:
	_fleet = PlayerFleet.fleet_cruise()
	if _fleet.is_empty():
		return
	if bool(_fleet.get("known", false)) and float(_fleet.get("cells_per_s", 0.0)) > 0.0:
		_speed = float(_fleet["cells_per_s"])
		return
	# 没有舰队 / 全被运载 / 还没测速 / 走不动 —— 退回"人自己走"的速度。
	_speed = maxf(float(_map.get("move_speed", 2.6)), 0.1)


## HUD 那一截：舰队速度 + 瓶颈 + 燃料余量/每格消耗（§26.2）。
## 玩家看不出"运一台车有没有用"就白做了（§26.5）。
func _speed_text() -> String:
	var fuel := float(PlayerFleet.resources().get("fuel", 0.0))
	var burn := PlayerFleet.fleet_fuel_per_cell()
	var tail := " · 燃料 %.1f（%.2f/格）" % [fuel, burn] if burn > 0.0 else " · 燃料 %.1f" % fuel
	if _fleet.is_empty():
		return "步行 %.2f 格/秒%s" % [_speed, tail]
	if bool(_fleet.get("known", false)) and float(_fleet.get("cells_per_s", 0.0)) > 0.0:
		return "舰队 %.2f 格/秒 · 瓶颈 %s%s" % [_speed,
			_short_id(String(_fleet.get("bottleneck", ""))), tail]
	var reason := String(_fleet.get("reason", ""))
	if reason.is_empty():
		reason = "舰队走不动"
	return "步行 %.2f 格/秒（%s）%s" % [_speed, reason, tail]


## id 形如 `npc:scout@3,4` → 取中间那段给 HUD 看，别把整串塞进一行。
func _short_id(id: String) -> String:
	var s := id
	if s.contains(":"):
		s = s.substr(s.find(":") + 1)
	if s.contains("@"):
		s = s.substr(0, s.find("@"))
	return s if not s.is_empty() else id


func _set_status(text: String) -> void:
	if _status_label != null:
		_status_label.text = text


func _tag_of(cell: Vector2i) -> String:
	return StrategyLevelForge.tag_at(_map, cell)


func _tag_label(tag: String) -> String:
	var labels: Dictionary = _map.get("tag_labels", {})
	return String(labels.get(tag, tag))


# ---------------------------------------------------------------- 绘制

func _draw() -> void:
	if _map.is_empty():
		return
	var font := ThemeDB.fallback_font
	var map_px := Vector2(_cols, _rows) * _cell_px
	draw_rect(Rect2(_origin, map_px), C_BG)
	# 格：先铺底色，再标非默认地形（默认地形不用每格都写一遍字，太吵）
	for y in _rows:
		for x in _cols:
			var cell := Vector2i(x, y)
			var r := StrategyGrid.cell_rect(cell, _cell_px, _origin)
			var c := C_CELL
			if _generated.has(cell):
				c = C_GENERATED
			if cell == _cell:
				c = C_CURRENT
			draw_rect(r, c)
			var tag := _tag_of(cell)
			if tag != String(_map.get("default_tag", "open")):
				draw_string(font, r.position + Vector2(5.0, 14.0), _tag_label(tag),
					HORIZONTAL_ALIGNMENT_LEFT, -1, 10, C_TAG)
	# 网格线
	for x in _cols + 1:
		var px := _origin.x + x * _cell_px
		draw_line(Vector2(px, _origin.y), Vector2(px, _origin.y + map_px.y), C_GRID, 1.0)
	for y in _rows + 1:
		var py := _origin.y + y * _cell_px
		draw_line(Vector2(_origin.x, py), Vector2(_origin.x + map_px.x, py), C_GRID, 1.0)
	# 鼠标格
	if _mouse_inside and StrategyGrid.in_bounds(_mouse_cell, _cols, _rows):
		draw_rect(StrategyGrid.cell_rect(_mouse_cell, _cell_px, _origin), C_MOUSE, false, 1.5)
	# 射程圆（格 → 像素，圆心是玩家）
	var center := StrategyGrid.to_px(_pos, _cell_px, _origin)
	draw_arc(center, _range * _cell_px, 0.0, TAU, 96, C_RANGE, 1.5)
	# 巡航导弹在飞：发射点 → 目标格内那一点的直线 + 弹头位置 + 目标圈
	if not _flight.is_empty():
		var frm: Vector2 = StrategyGrid.to_px(_flight["from"], _cell_px, _origin)
		var dst: Vector2 = StrategyGrid.to_px(_flight["to"], _cell_px, _origin)
		var fly: Vector2 = StrategyGrid.to_px(_flight["pos"], _cell_px, _origin)
		var fc: Vector2i = _flight["cell"]
		draw_rect(StrategyGrid.cell_rect(fc, _cell_px, _origin), C_LAND, false, 2.0)
		draw_line(frm, dst, C_LAND, 1.5)
		draw_arc(dst, 7.0, 0.0, TAU, 20, C_LAND, 1.5)
		draw_circle(fly, 4.5, C_PLAYER)
		draw_circle(fly, 7.0, C_LAND, false, 1.5)
	# 玩家
	draw_circle(center, 7.0, C_PLAYER)
	draw_circle(center, 9.0, C_PLAYER, false, 1.5)
	draw_rect(Rect2(_origin, map_px), C_BORDER, false, 2.0)
