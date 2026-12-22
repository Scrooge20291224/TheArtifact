extends Node2D

## 【测试工装 · 不属于引擎】view 层冒烟（v0.0.5 重构 view 层验收）。
##
## 验两条链：
##   V1 主菜单：关卡清单能从内容 JSON 里列出来（内置表 + 单关文件）；
##   V2 对局闭环：主菜单 → 对局场景 → 玩家烘焙 + 关卡 JSON 加载 + 60 物理帧稳定，
##      控制器（玩家 Human + NPC VisionAI）逐帧 tick 不报错。
##
## 用法：godot --headless --path . res://tools/tests/view_smoke_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const MainMenuScene = preload("res://game/scenes/main_menu.tscn")
const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const GameSession = preload("res://game/scenes/game_session.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[view_smoke] view 层冒烟 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	await _v1_menu_list()
	await _v2_arena_loop()
	await _v3_slope_climb()
	print("[view_smoke] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[view_smoke] PASS  ", msg)
	else:
		_fail += 1
		print("[view_smoke] FAIL  ", msg)


## ---- V1 · 主菜单：关卡清单从内容 JSON 里来 ----
func _v1_menu_list() -> void:
	var menu = MainMenuScene.instantiate()
	add_child(menu)
	await get_tree().process_frame
	await get_tree().process_frame
	_ok(menu.get("_entries") is Array, "菜单清单是数组")
	var entries: Array = menu.get("_entries")
	_ok(entries.size() >= 1, "菜单至少列出一关（实际 %d）" % entries.size())
	var has_dock := false
	for e in entries:
		if e is Dictionary and String(e.get("id", "")) == "dock_demo":
			has_dock = true
	_ok(has_dock, "内置关 dock_demo 在清单里")
	# 输入映射在位（重构时丢了 [input] 段，表现为 WASD 无反应）
	for action in ["up", "down", "left", "right", "strafe_left", "strafe_right"]:
		_ok(ProjectSettings.has_setting("input/" + action), "输入动作 %s 已登记" % action)
	menu.queue_free()
	await get_tree().process_frame


## ---- V2 · 对局闭环：玩家 + JSON 关卡 + 控制器 tick + 物理稳定 ----
func _v2_arena_loop() -> void:
	GameSession.external_file = ""
	GameSession.level_id = &"dock_demo"
	var view = ArenaViewScene.instantiate()
	add_child(view)
	await get_tree().process_frame
	var sim = view.get("sim")
	_ok(sim != null, "对局视图创建了仿真宿主")
	if sim == null:
		return
	var player = sim.get("player_assembly")
	_ok(is_instance_valid(player), "玩家装配体已生成（player_demo 出厂清单）")
	_ok(sim.controllers.size() >= 7, "控制器数 ≥ 玩家+6 NPC（实际 %d）" % sim.controllers.size())
	_ok(is_instance_valid(view.get("_cam")), "相机已建立")
	_ok(view.get("_ground_cells").size() > 3000, "地面高度场已采样（%d 格）"
		% (view.get("_ground_cells") as Array).size())
	_ok(view.get("_low_rects").size() >= 1, "矮障碍已收集（%d）"
		% (view.get("_low_rects") as Array).size())
	# 视野遮蔽：Perception + FogLayer 已接线，可见多边形非空且黑幕启用
	var vision = view.get("_vision")
	_ok(vision != null and vision.get("fog") != null, "视野层已建立（Perception + FogLayer）")
	if vision != null and vision.get("fog") != null:
		var fog = vision.get("fog")
		_ok(bool(fog.get("enabled")), "黑幕处于启用状态")
		var poly: PackedVector2Array = fog.get("poly")
		_ok(poly.size() >= 3, "可见多边形已算出（%d 顶点）" % poly.size())
		# 墙后必须落进阴影：取一堵墙中心，从眼睛穿过它再往外一点，该点不应可见
		var occluded := 0
		var eye: Vector2 = fog.get("eye")
		for r in sim.nature_rects():
			var c: Vector2 = (r as Rect2).get_center()
			var dir: Vector2 = c - eye
			if dir.length() < 1.0:
				continue
			var behind: Vector2 = c + dir.normalized() * (r as Rect2).size.length()
			if not Geometry2D.is_point_in_polygon(behind, poly):
				occluded += 1
		_ok(occluded >= 1, "墙后点落进黑幕阴影（%d/%d 堵墙形成遮挡）"
			% [occluded, (sim.nature_rects() as Array).size()])
	# 移动闭环：按住 W 若干物理帧，玩家必须真的位移（验 step_physics 接线）
	var start_pos: Vector2 = player.global_position
	Input.action_press("up")
	for i in 30:
		# 鼠标瞄准已按出厂接线接管转向：把瞄准点放在车头正前方，避免 headless 默认鼠标(0,0)拉偏
		player.mouse_world = player.global_position + player.get_control_forward() * 300.0
		await get_tree().physics_frame
	Input.action_release("up")
	var moved: float = player.global_position.distance_to(start_pos)
	_ok(moved > 5.0, "按住 W 玩家载具产生位移（%.1f px）" % moved)
	for i in 30:
		await get_tree().physics_frame
	var alive := 0
	for a in sim.assemblies:
		if is_instance_valid(a):
			alive += 1
	_ok(alive >= sim.assemblies.size() - 1, "60 物理帧后装配体存活 ≥ n-1（%d/%d）"
		% [alive, sim.assemblies.size()])
	_ok(is_instance_valid(sim.get("player_assembly")), "玩家在 60 物理帧后仍在场")
	# 信号面板与出厂鼠标转向接线
	var sig = view.get("_signal")
	_ok(sig != null and sig.get("panel") != null, "信号面板已建立")
	if sig != null:
		_ok((sig.get("view").get("signal_inputs") as Array).size() > 0,
			"信号面板列出输入口（%d 路）"
			% (sig.get("view").get("signal_inputs") as Array).size())
	var hull_mod = null
	for m in player.modules:
		if String(m.def.id) == "core:demo_hull":
			hull_mod = m
			break
	var ov = player.get_signal_override(hull_mod, &"turn") if hull_mod != null else null
	_ok(ov != null and String(ov["semantic"]) == "steer",
		"出厂接线 hull.turn ← hull.steer（鼠标转向）；hull=%s ov=%s"
			% [str(hull_mod.def.id if hull_mod != null else null), str(ov)])
	view.queue_free()
	await get_tree().process_frame


## ---- V3 · 斜坡可爬：回归"跨带绝对门控误伤纵向爬升" ----
func _v3_slope_climb() -> void:
	var path := "res://tools/tests/terrain/levels/c_sight.json"
	ContentResolver.set_level_file(path)
	GameSession.external_file = path
	var view = ArenaViewScene.instantiate()
	add_child(view)
	await get_tree().process_frame
	var sim = view.get("sim")
	var p = sim.get("player_assembly")
	if sim == null or not is_instance_valid(p):
		_ok(false, "c_sight 关卡加载失败")
		view.queue_free()
		await get_tree().process_frame
		ContentResolver.set_level_file("")
		return
	# 放到南坡坡脚，车头朝北（沿坡纵向爬上台顶）；本用例只验地形通行，切回键盘转向
	for m in p.modules:
		if String(m.def.id) == "core:demo_hull":
			p.set_signal_override(m, &"turn", null, &"")
			break
	p.position = Vector2(-50.0, 780.0)
	p.rotation = deg_to_rad(-90.0)
	for i in 5:
		await get_tree().physics_frame
	var h0: float = sim.nature.height_at(p.global_position)
	Input.action_press("up")
	for i in 140:
		p.mouse_world = p.global_position + Vector2(0.0, -300.0)
		await get_tree().physics_frame
	Input.action_release("up")
	var h1: float = sim.nature.height_at(p.global_position)
	_ok(h1 > 150.0, "c_sight 南坡纵向爬升到台顶（%.1f → %.1f）" % [h0, h1])
	view.queue_free()
	await get_tree().process_frame
	ContentResolver.set_level_file("")
	GameSession.external_file = ""
