extends Node2D

## 【测试工装 · 不属于引擎】可破坏平台 = 地形子类 统一收口（2026-12-29）。
##
## 背景（用户需求 + 局部更新提示）：可破坏高台（厚墙）要能**通过斜坡上去**，
## 与无敌高台复用同一套邻差门控代码。做法：可破坏砖的通行区域不再标
## no_climb——车与地形同一套门控（Godot 碰撞例外是成对的，车与弹各自管理
## 自己与砖块的那一对，互不干扰）；邻差模型对砖块**局部更新**：
##   * 受损（变矮）：height_changed 信号 → 该砖区域代表高度跟随 → 门控降档
##     （打矮到一档内直接可爬）；
##   * 坍塌（消失）：destroyed 信号 → 区域从 pass_regions 与区域网格摘除
##     （洞 = 车弹都放行）。
## 无敌砖（hp≤0，含边界）保持 no_climb 纯物理（母舰出界豁免不被门控翻转动掉）。
##
## 验证链（正式关卡 platform_climb）：
##   1. 区域语义：可破坏砖可爬 · body = 砖本体 · 代表高度 = 满高；
##   2. 登顶：车沿斜坡物理开上台顶；
##   3. 正面直爬：2 档门控挡住（满高 100 → tier 2 > 底盘 1 档）；
##   4. 局部更新·受损：砖打矮 → 区域代表高度 = 现高 → 降到 1 档（可爬）；
##   5. 局部更新·坍塌：砖塌 → 区域摘除（网格 + 表）→ region_at(洞) = null；
##   6. 无敌砖：no_climb 保持 true（门控跳过，纯物理）。
##
## 用法：godot --headless --path . res://tools/tests/destructible_platform_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const VehiclePrefabsScript = preload("res://game/prefabs/vehicles.gd")
const TypesScript = preload("res://engine/core/types.gd")
const NatureBlockerScript = preload("res://engine/sim/world/nature_blocker.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const LEVEL_FILE := "res://tools/tests/levels/platform_climb.json"
const LEVEL_ID := &"platform_climb"

const EPS := 0.01

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[platform] PASS  ", msg)
	else:
		_fail += 1
		print("[platform] FAIL  ", msg)


func _step(sim, frames: int, dt: float, all := true) -> void:
	for _f in frames:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if is_instance_valid(a) and (all or a.get("is_ballistic") == true):
				a.step_physics(dt)


func _frame(throttle: float) -> InputFrame:
	var f := InputFrame.new()
	f.throttle = throttle
	return f


func _find_region_by_center(sim, p: Vector2):
	for reg in sim.nature.pass_regions:
		if (reg as Object).get("own_rect") != null \
				and (reg.own_rect as Rect2).get_area() > 0.0 \
				and (reg.own_rect as Rect2).has_point(p):
			return reg
	return null


func _spawn_car(sim, pos: Vector2, rot_deg: float):
	var prefab: Dictionary = VehiclePrefabsScript.get_prefab(
		&"player_demo", TypesScript.Faction.PLAYER)
	var car = sim.bake.spawn_component(prefab["specs"])
	car.global_position = pos
	car.rotation = deg_to_rad(rot_deg)
	sim.assemblies.append(car)
	# 测试车没有真玩家：claim 槽位绑核心，油门从槽位帧灌进去
	# （未绑核心的默认输入是零帧——无人兵器语义，直接写 input_frame 不生效）。
	# 绑定目标 = 默认输入帧的取帧主体（signal_source 的根核心）：
	# controller_module 为空时回落车体第一块（player_demo 的 hull 就是核心）。
	var core = car.controller_module if car.controller_module != null else car.modules[0]
	var slot: int = sim.players.claim_slot()
	sim.players.bind_core(core, slot)
	car.set_meta(&"test_slot", slot)
	return car


func _drive(car, throttle: float) -> void:
	var f := InputFrame.new()
	f.throttle = throttle
	sim_players_set_frame(car, f)


func sim_players_set_frame(car, f: InputFrame) -> void:
	var players = car.players
	if players != null:
		players.set_frame(int(car.get_meta(&"test_slot", -1)), f)


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var dt := 1.0 / 60.0

	# ---- 1) 区域语义：可破坏砖可爬 ----
	var reg_brick = sim.nature.region_at(Vector2(700.0, 100.0))
	_ok(reg_brick != null and reg_brick.brick != null,
		"平台砖进通行区域且带 brick 回指（局部更新锚点）")
	_ok(reg_brick != null and not reg_brick.no_climb,
		"可破坏砖可爬（不标 no_climb，与地形同一套邻差门控）")
	_ok(reg_brick != null and absf(reg_brick.height - 100.0) < EPS,
		"砖区域代表高度 = 满高 100（实测 %.1f）" % (reg_brick.height if reg_brick != null else NAN))
	var blocker = reg_brick.brick if reg_brick != null else null
	_ok(reg_brick != null and reg_brick.body == blocker,
		"砖区域 body = 砖块 NatureBlocker 本体（成对例外，车弹互不干扰）")
	_ok(blocker is NatureBlockerScript and (blocker as NatureBlockerScript).destructible(),
		"平台砖可破坏（wall 材质 hp>0）")

	# ---- 2) 登顶：车沿斜坡物理开上台顶 ----
	var car = _spawn_car(sim, Vector2(80.0, 0.0), 0.0)
	var reached := false
	var max_h := 0.0
	for i in 900:
		if not is_instance_valid(car):
			break
		_drive(car, 1.0)
		await _step(sim, 1, dt)
		max_h = maxf(max_h, TerrainRulesScript.height_at(sim.nature, car.global_position))
		if car.global_position.x > 640.0 \
				and TerrainRulesScript.height_at(sim.nature, car.global_position) > 99.0:
			var on_top = sim.nature.region_at(car.global_position)
			if on_top != null and on_top.brick != null:
				reached = true
				break
	_ok(reached,
		"车沿斜坡开上可破坏平台顶（x>640 且 h>99 且站在砖区域上，峰值 h=%.0f）" % max_h)
	_ok(max_h > 90.0, "爬坡过程中高度持续抬升（峰值 %.0f）" % max_h)
	if is_instance_valid(car):
		_drive(car, 0.0)
	# 登顶车让位（spawn_component 固定出生在原点附近，清场防干扰）
	if is_instance_valid(car):
		car.queue_free()
		sim.assemblies.erase(car)
	await _step(sim, 2, dt)

	# ---- 3) 正面直爬被 2 档门控挡住 ----
	var ram = _spawn_car(sim, Vector2(1400.0, 0.0), 180.0)
	await _step(sim, 1, dt)
	for i in 300:
		if not is_instance_valid(ram):
			break
		_drive(ram, 1.0)
		await _step(sim, 1, dt)
	var ram_x: float = ram.global_position.x if is_instance_valid(ram) else -1e9
	_ok(is_instance_valid(ram) and ram_x > 810.0,
		"满高正面直爬被挡在墙外（最终 x=%.0f > 810，2 档 > 底盘 1 档）" % ram_x)
	_ok(TerrainRulesScript.slope_tier(100.0, 50.0) == 2
		and ModuleDefScript.chassis_max_tier(&"tracked") == 1,
		"门控依据：满高 100 → 2 档，履带/未知底盘 1 档（挡）")
	if is_instance_valid(ram):
		ram.queue_free()
		sim.assemblies.erase(ram)
	await _step(sim, 2, dt)

	# ---- 4) 局部更新·受损：砖打矮 → 区域代表高度跟随 ----
	var n_regions0: int = sim.nature.pass_regions.size()
	var victim = sim.nature.region_at(Vector2(700.0, 300.0))
	_ok(victim != null and victim.brick != null,
		"选定南端砖（(700,300)）作为受试区域")
	var blk = victim.brick if victim != null else null
	if blk != null:
		blk.take_damage(80.0)  # hp 160→80 → 高度 100→50
		_ok(absf(victim.height - 50.0) < EPS,
			"受损信号局部更新：区域代表高度 100 → %.1f（= 砖块现高）" % victim.height)
		_ok(TerrainRulesScript.slope_tier(victim.height, 50.0) == 1,
			"打矮到 50 → 1 档（≤ 底盘 1 档，正面可直接爬）")
		_ok(absf(TerrainRulesScript.height_at(sim.nature, Vector2(700.0, 300.0)) - 50.0) < EPS,
			"高度模型同步：height_at(砖) = %.1f（弹/视线/黑幕同一口径）"
				% TerrainRulesScript.height_at(sim.nature, Vector2(700.0, 300.0)))

	# ---- 5) 局部更新·坍塌：砖塌 → 区域整体摘除 ----
	if blk != null:
		blk.take_damage(80.0)  # hp → 0 → destroyed + 区域摘除
		var gone := true
		for reg in sim.nature.pass_regions:
			if reg == victim:
				gone = false
		_ok(gone, "坍塌信号局部更新：区域已从 pass_regions 摘除")
		_ok(sim.nature.region_at(Vector2(700.0, 300.0)) == null,
			"洞位放行：region_at(塌砖) = null（车弹判定都查不到阻挡）")
		_ok(sim.nature.pass_regions.size() == n_regions0 - 1,
			"区域总数 %d → %d（恰好 -1，无重建）"
				% [n_regions0, sim.nature.pass_regions.size()])
		_ok(not is_instance_valid(blk) or float(blk.hp) <= 0.0,
			"砖块本体已塌（hp≤0，物理阻挡随之消失）")

	# ---- 6) 无敌砖：no_climb 保持（纯物理，门控跳过） ----
	var reg_inv = sim.nature.region_at(Vector2(1130.0, -750.0))
	_ok(reg_inv != null and reg_inv.no_climb,
		"无敌高墙（wall_boundary height=100）区域保持 no_climb（纯物理阻挡）")
	_ok(reg_inv != null and reg_inv.brick == null,
		"无敌砖不进局部更新登记（brick 回指为空）")
	_ok(absf(TerrainRulesScript.height_at(sim.nature, Vector2(1130.0, -750.0)) - 100.0) < EPS,
		"无敌墙高度进高度模型（弹体判挡照常消费）")

	print("[platform] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	get_tree().quit(1 if _fail > 0 else 0)
