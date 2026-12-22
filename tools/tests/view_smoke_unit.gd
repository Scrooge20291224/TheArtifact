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

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[view_smoke] view 层冒烟 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	await _v1_menu_list()
	await _v2_arena_loop()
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
	for i in 60:
		await get_tree().physics_frame
	var alive := 0
	for a in sim.assemblies:
		if is_instance_valid(a):
			alive += 1
	_ok(alive >= sim.assemblies.size() - 1, "60 物理帧后装配体存活 ≥ n-1（%d/%d）"
		% [alive, sim.assemblies.size()])
	_ok(is_instance_valid(sim.get("player_assembly")), "玩家在 60 物理帧后仍在场")
	view.queue_free()
	await get_tree().process_frame
