extends Node2D

## 【测试工装 · 不属于引擎】巡航导弹端到端冒烟（DESIGN §25.14）。
##
## 真起一个 arena，带一份 `strike` 计划，然后盯三件事：
##   1) 弹体真的生成了，**一开始就在空中层**（只有对空弹能拦）且高度 > `H_AIR`；
##   2) 它自己降到地面高度、在目标点附近引爆；
##   3) 收尾时目标是**被析构**的，核弹头还多出一片"不做遮挡减伤"的辐射区。
##
## 用法：godot --headless --path . res://tools/smoke/strike_flight.tscn
## 退出码：0 = 全部成立；1 = 有断言失败。

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const CruiseMissile = preload("res://game/prefabs/cruise_missile.gd")
const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

## 真实流程里关卡文件由战略图生成并交给 arena；冒烟直接指向一份模板。
const LEVEL_FILE := "res://game/data/strategy/templates/open.json"

const MAX_FRAMES := 900

var _fail := 0
var _arena = null
var _strike = null


func _ready() -> void:
	print("[smoke] 巡航导弹端到端 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	# 计划：从左边飞进来，打场地中心偏右一点，核弹头（顺带验第二段辐射）
	StrikePlan.begin_targeting(Vector2i(3, 3), StrikePlan.WARHEAD_NUKE)
	StrikePlan.set_target(Vector2(0.55, 0.5))
	StrikePlan.begin_strike(Vector2.RIGHT, StrikePlan.WARHEAD_NUKE)
	ContentResolver.set_level_file(LEVEL_FILE)

	_arena = ArenaScene.instantiate()
	add_child(_arena)
	await get_tree().physics_frame
	_arena = _arena  # keep

	_strike = _arena.get("_strike")
	_check(_strike != null, "arena 按计划生成了打击导演")
	if _strike == null:
		_finish()
		return
	_check(_strike.mode == StrikePlan.MODE_STRIKE, "导演处在 strike 模式")
	_check(_arena.get("player_assembly") == null, "观测打击**不生成玩家载具**")
	_check(is_instance_valid(_strike.get("_cam")), "观测打击自带相机（不跟车）")
	var asms: Array = _arena.get("assemblies")
	var missiles := 0
	for a in asms:
		if is_instance_valid(a) and not a.modules.is_empty() \
				and String(a.modules[0].def.id).begins_with("core:cruise_missile"):
			missiles += 1
	_check(missiles == 1, "场上正好一枚巡航导弹（实际 %d）" % missiles)
	_check(asms.size() > missiles, "关卡敌军照常在场，等着被炸（共 %d 台）" % asms.size())

	var missile = _strike.get("_missile")
	_check(is_instance_valid(missile), "巡航导弹弹体已生成")
	if is_instance_valid(missile):
		_check(missile.has_altitude, "弹体走高度通道（榴弹那套积分器）")
		_check(missile.altitude > Types.H_AIR,
			"进场高度 %.0f > 空中层阈值 %.0f" % [missile.altitude, Types.H_AIR])
		_check(missile.collision_layer == Types.LAYER_AIR,
			"弹体在 AIR 层（只有对空拦截打得到）")

	# 飞一段：镜头必须跟着弹走，而不是钉在出生点
	var cam = _strike.get("_cam")
	var followed := false
	for i in 45:
		await get_tree().physics_frame
		if is_instance_valid(missile) and is_instance_valid(cam):
			if cam.global_position.distance_to(missile.global_position) < 500.0:
				followed = true
	_check(followed, "镜头跟着导弹（不是固定在某个点上）")

	# 等它自己飞完（下降到 0 → 引擎引爆）
	var frames := 0
	while frames < MAX_FRAMES:
		frames += 1
		await get_tree().physics_frame
		if bool(_strike.get("_done")):
			break
	_check(bool(_strike.get("_done")), "%d 帧内完成打击（实际 %d）" % [MAX_FRAMES, frames])
	_check(not bool(_strike.get("_shot_down")), "不是被拦截掉的（是落地引爆）")

	var target = _strike.get("_target")
	_check(not is_instance_valid(target), "巡航导弹爆炸后 TargetNature 已析构")

	var rad := _radiation_radius()
	_check(rad > 0.0, "核弹头补出了一片辐射区（半径 %.0f）" % rad)
	_check(absf(rad - float(CruiseMissile.radiation_spec()["radius"])) < 0.5,
		"辐射区半径与参数表一致")
	_check(float(_strike.get("_rad_radius")) > 0.0, "辐射区有可见范围（导演画得出圈）")

	# 核辐射是"低 DoT 但真的在掉血"：圈里的敌军过一会儿血量应该下降
	var enemy_hp_before := _enemy_hp_total()
	for i in 75:
		await get_tree().physics_frame
	var enemy_hp_after := _enemy_hp_total()
	_check(enemy_hp_after < enemy_hp_before - 0.5,
		"辐射区里的敌军在掉血（%.1f → %.1f）" % [enemy_hp_before, enemy_hp_after])

	_finish()


## 场上半径最大的那片长寿命伤害区（核辐射）。
func _radiation_radius() -> float:
	var best := 0.0
	for c in _arena.get_children():
		if c is DamageNature and float(c.lifetime) > 1.0:
			best = maxf(best, float(c.get("_radius")))
	return best


## 除导弹外所有在场单位的血量总和（用来验证辐射真的在扣血）。
func _enemy_hp_total() -> float:
	var sum := 0.0
	for a in _arena.get("assemblies"):
		if not is_instance_valid(a) or a.modules.is_empty():
			continue
		if String(a.modules[0].def.id).begins_with("core:cruise_missile"):
			continue
		for m in a.modules:
			sum += maxf(float(m.hp), 0.0)
	return sum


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
