extends Node2D

## 【测试工装 · 不属于引擎】打击全流程换场冒烟（DESIGN §25.14）。
##
## 之前的冒烟都是"直接实例化 arena"，测不到真正的一环：**static 计划跨 `change_scene_to_file`
## 还在不在**。这里按玩家真实操作走一遍换场：
##   战略图 → 点格 → arena 观瞄（没有玩家载具）→ 点目标 → 回战略图（armed）
##   → 战略图放导弹（可见飞行）→ arena 观测打击（没有玩家载具、镜头跟弹）。
##
## 驱动器挂到 root 上（不是 current_scene），所以换场不会把它一起释放。
##
## 用法：godot --headless --path . res://tools/smoke/strike_flow.tscn
## 退出码：0 = 全部成立；1 = 有断言失败。

const STRATEGY := "res://game/scenes/strategy_map.tscn"
const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")


func _ready() -> void:
	var runner := Runner.new()
	runner.name = "StrikeFlowRunner"
	get_tree().root.add_child.call_deferred(runner)


class Runner extends Node:
	var _fail := 0

	func _ready() -> void:
		_drive()

	func _drive() -> void:
		print("[smoke] 打击全流程换场 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
		StrikePlan.clear()
		ContentResolver.set_level_file("")

		# ① 战略图：点射程内的一格（起点 (0.5,4.5)，格 (1,4) 距离 1.5 格）
		get_tree().change_scene_to_file(STRATEGY)
		var sm = await _wait_scene("StrategyMap", 240)
		_check(sm != null, "进入战略图")
		if sm == null:
			return _finish()
		sm.call("_pick_cell", Vector2i(1, 4))

		var arena = await _wait_scene("Arena", 300)
		_check(arena != null, "点格后换场到 arena")
		_check(StrikePlan.mode == StrikePlan.MODE_TARGETING,
			"计划跨场景存活：mode = %s" % StrikePlan.mode)
		if arena != null:
			_check(arena.get("player_assembly") == null, "观瞄换场后**没有**玩家载具")
			_check(arena.get("_strike") != null, "观瞄导演在")

		# ② 在关卡里点目标（直接操作计划，等价于左键点一下之后回图）
		StrikePlan.set_target(Vector2(0.62, 0.44))
		ContentResolver.set_level_file("")
		get_tree().change_scene_to_file(STRATEGY)

		sm = await _wait_scene("StrategyMap", 300)
		_check(sm != null, "回到战略图")
		if sm == null:
			return _finish()
		var flight: Dictionary = sm.get("_flight")
		_check(not flight.is_empty() or StrikePlan.mode == StrikePlan.MODE_STRIKE,
			"战略图接手计划并放出导弹（%s）" % StrikePlan.mode)

		arena = await _wait_scene("Arena", 900)
		_check(arena != null, "导弹抵达后换场到 arena")
		_check(StrikePlan.mode == StrikePlan.MODE_STRIKE, "这一趟是打击而不是普通进关")
		if arena != null:
			_check(arena.get("player_assembly") == null, "观测打击**没有**玩家载具")
			var strike = arena.get("_strike")
			_check(strike != null, "打击导演在")
			if strike != null:
				_check(is_instance_valid(strike.get("_cam")), "观测打击自带相机")
				_check(is_instance_valid(strike.get("_missile")) or bool(strike.get("_done")),
					"导弹在飞或已落地")
				var asms: Array = arena.get("assemblies")
				_check(asms.size() > 1, "打击格里的敌军照常在（共 %d 台，含导弹）" % asms.size())
		_finish()

	func _wait_scene(name_want: String, max_frames: int):
		for i in max_frames:
			await get_tree().process_frame
			var cur = get_tree().current_scene
			if cur != null and cur.name == name_want:
				return cur
		return null

	func _check(cond: bool, what: String) -> void:
		if cond:
			print("[smoke] PASS  %s" % what)
		else:
			_fail += 1
			print("[smoke] FAIL  %s" % what)

	func _finish() -> void:
		StrikePlan.clear()
		ContentResolver.set_level_file("")
		print("[smoke] 失败 %d" % _fail)
		await get_tree().process_frame
		get_tree().quit(_fail)
