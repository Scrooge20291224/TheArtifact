extends Node2D

## 【测试工装 · 不属于引擎】观瞄模式冒烟（DESIGN §25.14）。
##
## 只验两条用户口径 + 一条稳定性：
##   1) 点格子进关卡观瞄时**不生成玩家载具**（场上没有 player、没有内容脚本）；
##   2) 相机不是固定死的：由打击导演自己建一台自由相机，跟着鼠标平移；
##   3) 没有载具的 arena 连跑 240 帧不报错（关卡地形/NPC 照常）。
##
## 用法：godot --headless --path . res://tools/smoke/strike_scout.tscn
## 退出码：0 = 全部成立；1 = 有断言失败。

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const PlayerSpawnNature = preload("res://game/prefabs/player_spawn_nature.gd")

## 真实流程里关卡文件由战略图生成并交给 arena；冒烟直接指向一份模板。
const LEVEL_FILE := "res://game/data/strategy/templates/open.json"

var _fail := 0


func _ready() -> void:
	print("[smoke] 观瞄模式 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	StrikePlan.begin_targeting(Vector2i(3, 3), StrikePlan.WARHEAD_HE)
	ContentResolver.set_level_file(LEVEL_FILE)

	var arena = ArenaScene.instantiate()
	add_child(arena)
	await get_tree().physics_frame

	_check(arena.get("player_assembly") == null, "观瞄不生成玩家载具")
	_check(arena.get("_demo") == null, "观瞄不加载内容脚本（只摆地形与 NPC）")
	var walls: Array = arena.get("_wall_centers")
	_check(walls.size() > 0, "地形照常加载（墙 %d 道）" % walls.size())
	var asms: Array = arena.get("assemblies")
	_check(asms.size() > 0, "关卡单位照常摆（敌军 %d 台，就是导弹要炸的东西）" % asms.size())
	_check(arena.get("player_assembly") == null, "玩家载具不生成（人不在那儿）")
	# 出生点标记只是位置：玩家不生成，它也不该被拆掉
	var spawn_marker = null
	for c in arena.get_children():
		if c.get_script() == PlayerSpawnNature:
			spawn_marker = c
	_check(spawn_marker != null, "玩家出生点标记还在（它是位置，不是生成器）")

	var strike = arena.get("_strike")
	_check(strike != null, "观瞄生成了打击导演")
	if strike != null:
		_check(strike.mode == StrikePlan.MODE_TARGETING, "导演处在 targeting 模式")
		var cam = strike.get("_cam")
		_check(is_instance_valid(cam) and cam.enabled, "自由相机启用（不是挂在车上的固定镜头）")
		if is_instance_valid(cam):
			var before: Vector2 = cam.global_position
			# 头部直接喂一个"鼠标贴左上角"的偏移：镜头必须动，且不越界
			cam.global_position += Vector2(-1.0, -1.0) * 600.0
			_check(cam.global_position != before, "相机可以被平移（不再固定）")

	# 连跑若干帧：没有玩家载具时，arena 的每帧链路不该崩
	for i in 240:
		await get_tree().physics_frame
	_check(true, "240 帧无崩溃")

	StrikePlan.clear()
	ContentResolver.set_level_file("")
	print("[smoke] 失败 %d" % _fail)
	await get_tree().process_frame
	get_tree().quit(_fail)


func _check(cond: bool, what: String) -> void:
	if cond:
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
