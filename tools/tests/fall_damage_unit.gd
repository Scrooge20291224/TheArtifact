extends Node2D

## 【测试工装 · 不属于引擎】坠落伤害（B5）触发回归（2026-12-29）。
##
## 背景（用户报"掉落的坠落伤害没了"）：实修发现门控代码违反自己注释
## "向下永远放行，跳崖自由"——车心出界后尾部环形探针仍看到刚离开的高
## 区域，gate = 区域高 − 0 = +200 → 挡 → 砖块/地形本体当墙把车拍回台内
## 或向前弹飞；弹回重跨时坠落冷却（0.3s）吞掉第二次结算——玩家看到的
## "坠落"没有掉血。修复：运动方向背后的探针豁免（驶离侧永远放行，
## 车头迎面探针照常门控，倒车撞崖/迎面爬墙不受影响）。
##
## 本关一次跑完两种台（无敌常数层 / 可破坏砖台），验证统一复用后
## 坠落伤害同源同额、出场干净（前缘模块 x 无回退）。
##
## 用法：godot --headless --path . res://tools/tests/fall_damage_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const VehiclePrefabsScript = preload("res://game/prefabs/vehicles.gd")
const TypesScript = preload("res://engine/core/types.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const LEVEL_FILE := "res://tools/tests/levels/fall_damage.json"
const LEVEL_ID := &"fall_damage"
const DT := 1.0 / 60.0

const EDGE_A := 600.0    # 无敌台东缘
const EDGE_B := 1600.0   # 可破坏台东缘

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[fall] PASS  ", msg)
	else:
		_fail += 1
		print("[fall] FAIL  ", msg)


func _step(sim, frames: int, dt: float) -> void:
	for _f in frames:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if is_instance_valid(a):
				a.step_physics(dt)


func _throttle(car, t: float) -> void:
	var f := InputFrame.new()
	f.throttle = t
	if car.players != null:
		car.players.set_frame(int(car.get_meta(&"test_slot", -1)), f)


func _spawn_car(sim, pos: Vector2, rot_deg: float):
	var prefab: Dictionary = VehiclePrefabsScript.get_prefab(
		&"player_demo", TypesScript.Faction.PLAYER)
	var car = sim.bake.spawn_component(prefab["specs"])
	car.global_position = pos
	car.rotation = deg_to_rad(rot_deg)
	sim.assemblies.append(car)
	# 测试车没有真玩家：claim 槽位绑核心，油门从槽位帧灌进去
	# （未绑核心的默认输入是零帧——无人兵器语义，直接写 input_frame 不生效）。
	# 绑定目标 = controller_module，为空回落车体第一块（player_demo 的 hull 就是核心）。
	var core = car.controller_module if car.controller_module != null else car.modules[0]
	var slot: int = sim.players.claim_slot()
	sim.players.bind_core(core, slot)
	car.set_meta(&"test_slot", slot)
	return car


## 前缘模块的世界 x（车体最前点）。原点重锚（残骸被打掉后 bake 重算
## 分量参考系）不影响它——模块世界位置在重锚时保持不变。
func _front_x(car) -> float:
	var best := -INF
	for m in car.modules:
		best = maxf(best, car.module_world_position(m).x)
	return best


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var dt := 1.0 / 60.0

	# ---- 0) 判据纯函数 sanity（量级契约）----
	_ok(TerrainRulesScript.fall_damage_per_module(2, 1.0, 20.0) == 0.0,
		"2 档骤降（<150px）零伤害——矮台下来不伤")
	_ok(TerrainRulesScript.fall_damage_per_module(3, 1.0, 20.0) == 20.0
		and TerrainRulesScript.fall_damage_per_module(3, 0.0, 20.0) == 0.0,
		"3 档触发：轮式全额 20/模块，悬浮 0（全免疫）")

	# ---- 1) 双台路线：驶离 → 触发 → 不回退 ----
	var car = _spawn_car(sim, Vector2(80.0, 0.0), 0.0)
	var hp0 := _total_hp(car)
	var falls := 0            # 检测到的坠落结算次数
	var last_hp := hp0
	var a_drop := 0.0
	var b_drop := 0.0
	# 幸存模块各自追踪 x 回退：整车被拍回 = 所有幸存模块一起回退；
	# 坠落打死模块 = 被打的消失、幸存者世界位置不动（重锚也不动它们）。
	# 前缘/尾缘都会被模块死亡干扰，逐模块追踪才是干净的判据。
	var last_mx := {}
	var backslide := 0.0
	for i in 1500:
		if not is_instance_valid(car):
			break
		_throttle(car, 1.0)
		await _step(sim, 1, dt)
		if not is_instance_valid(car):
			break
		for m in car.modules:
			var mx: float = car.module_world_position(m).x
			var prev = last_mx.get(m)
			if prev != null:
				backslide = maxf(backslide, float(prev) - mx)
			last_mx[m] = mx
		var hp := _total_hp(car)
		if hp < last_hp - 0.5:
			falls += 1
			if falls == 1:
				a_drop = last_hp - hp
			else:
				b_drop = last_hp - hp
		last_hp = hp
	_ok(_front_x(car) > EDGE_B + 5.0,
		"车沿双斜坡连续登顶并驶离两座台（无敌台 + 可破坏台，前缘 x=%.0f）" % _front_x(car))
	_ok(falls >= 2, "两次坠落都结算了坠落伤害（共 %d 次掉血事件）" % falls)
	_ok(a_drop > 20.0, "无敌台坠落掉血 %.0f（每模块 20×系数，多模块叠加）" % a_drop)
	_ok(b_drop > 10.0, "可破坏台坠落掉血 %.0f（与地形同一套 B5 判据）" % b_drop)
	_ok(backslide < 10.0,
		"出场幸存模块无整体回退（最大 %.1f px < 10——门控不再把车拍回台内）" % backslide)

	# ---- 2) 单次坠落只结算一次（冷却语义；弹回重跨不再吃第二次）----
	_ok(falls <= 3, "坠落结算次数克制（%d 次，冷却期内不重复扣）" % falls)

	print("[fall] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	get_tree().quit(1 if _fail > 0 else 0)


func _total_hp(car) -> float:
	var s := 0.0
	for m in car.modules:
		s += m.hp
	return s
