extends Node2D

## 导弹飞行回归（2026-12-31 用户实测"按 G 直接消失"）。
##
## 背景：无害析构看物理能力——弹体出生速度 0 < 零伤线 40，第一帧就被当
## 无害弹销毁，玩家看到的是"导弹消失而不是飞出去"。修复 = 载体 Missile
## 能力自带出膛装药初速（launch_speed ≥ MIN_SPEED），发射路径读它写初速。
##
## 本场景 headless 复刻发射全链：玩家车（核心 + 挂载导弹）+ 敌车，
## 按视图 `_launch_missiles` 的同一套步骤出弹，tick 3 秒物理帧，
## 断言弹体活着、越飞越快、确实在逼近目标。
## 用法：godot --headless --path . res://tools/tests/missile_flight_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const CombatServiceScript = preload("res://engine/sim/rules/combat_service.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

var _pass := 0
var _fail := 0
var _bake = null
var combat = null
# CombatService.host 指向本节点；游戏里它是 ArenaSim（有 nature 字段），
# 探针同构补一份（与 _bake.nature 同一实例），spawn_bullet 的剖面覆盖才生效。
var nature = null


func _ready() -> void:
	print("[missile] 导弹飞行回归 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var bus = EventBusScript.new()
	var life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	# 没有真地形：挂空 NatureStack（pass_regions = 空表），出膛判挡才有东西可读
	_bake.nature = NatureStack.new()
	nature = _bake.nature
	life.bake_ref = weakref(_bake)
	# 出膛协议入口（与游戏同一套：出生宽限 / 发射高度 / 直射剖面 / prime_motion）
	combat = CombatServiceScript.new()
	combat.host = self
	combat.bus = bus
	combat.bake = _bake
	combat.lifecycle = life

	var carrier_def = ModuleDefs.get_module(&"core:m1_missile")
	_ok(carrier_def != null, "M0 挂载导弹模块 core:m1_missile 存在")
	if carrier_def == null:
		_finish()
		return

	# 玩家车：核心 + 挂载导弹；敌车放 400px 外
	var player = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.PLAYER},
		{"def": carrier_def, "faction": Types.Faction.PLAYER},
	])
	var enemy = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.HOSTILE},
	])
	if player == null or enemy == null:
		_ok(false, "M0a 玩家车/敌车 spawn 失败")
		_finish()
		return
	player.global_position = Vector2(-200, 0)
	# 1300px 外：出膛 500×0.8s 抛射段走 400px，还剩 ~900px 给点火加速段——
	# 敌车放太近（400px）弹在抛射段就撞上了，M6「点火后在加速」永远量不到
	enemy.global_position = Vector2(1100, 0)

	# ---- 复刻视图 _launch_missiles 的发射步骤 ----
	var carrier = null
	var missile_module = null
	for m in player.modules:
		for a in m.def.abilities:
			if a is AbilitiesScript.Missile:
				carrier = a
				missile_module = m
	_ok(carrier != null and missile_module != null, "M1 玩家车上有 Missile 载体能力")
	if carrier == null:
		_finish()
		return
	_ok(carrier.launched_def != null, "M2 载体引用飞行态弹种（launched_def）")
	_ok(carrier.launch_speed >= 300.0,
		"M3 抛射初速 ≥ 300（2026-12-31 定案加大，实测 %.0f）" % carrier.launch_speed)
	_ok(carrier.ignition_delay >= 0.5,
		"M9 发动机点火延迟 ≥ 0.5s（抛射段惯性直飞，实测 %.2fs）" % carrier.ignition_delay)
	# 射程定案（2026-12-31 用户"进一步延长射程"方便测试）：自毁引信 4s→12s→20s，
	# 极限射程 ≈ 抛射 500×0.8s + 加速到 900 ≈ 1.7 万像素
	var fly_def = ModuleDefs.get_module(&"core:m1_missile_fly")
	var fuse_life: float = fly_def.projectile_lifetime if fly_def != null else 0.0
	_ok(fuse_life >= 20.0, "M8 自毁引信寿命 ≥ 20s（射程定案，实测 %.0fs）" % fuse_life)

	var world_xf: Transform2D = player.module_world_xform(missile_module)
	var forward: Vector2 = world_xf.x.normalized()
	# 与视图 _launch_missiles 同一套：正规出膛协议（spawn_bullet）+ 直射剖面
	# 剖面 z1 取目标地表高——导弹末端降回命中区间，从车顶掠过不算打中
	var z0: float = ModuleAbility.muzzle_eye_z(player)
	var aim_dist: float = maxf(world_xf.origin.distance_to(enemy.global_position), 60.0)
	var z1: float = z0
	if _bake.nature != null:
		z1 = TerrainRulesScript.height_at(_bake.nature, enemy.global_position)
	var v_h: float = ModuleAbility.shot_vh(carrier.launch_speed, z0, z1, aim_dist)
	var shot = combat.spawn_bullet(world_xf.origin, forward, v_h,
		carrier.launched_def, missile_module.faction, player, 0.0,
		z0, z1, aim_dist, carrier.bullet_schedule)
	_ok(shot != null and shot.is_ballistic, "M4 飞行态弹体 spawn（launch 打标 → is_ballistic）")
	if shot == null:
		_finish()
		return
	var shot_module = shot.modules[0]
	shot_module.set_state(&"homing_target", enemy.modules[0])
	shot_module.set_state(&"homing_accel", carrier.accel)
	shot_module.set_state(&"homing_vmax", carrier.max_speed)
	shot_module.set_state(&"homing_turn", carrier.turn_rate)
	# 与视图 _launch_missiles 同一套：抛射段点火倒计时
	shot_module.set_state(&"homing_ignition", carrier.ignition_delay)

	# ---- tick 最多 3 秒物理帧：命中目标就提前收工 ----
	var spawn_pos: Vector2 = shot.global_position
	var v0: float = shot.linear_velocity.length()
	var enemy_body = enemy.modules[0]
	var enemy_hp0: float = enemy_body.hp
	var alive_frames := 0
	var max_speed := v0
	var coast_v := -1.0
	var died_near := false
	for i in 180:
		await get_tree().physics_frame
		var s_ok: bool = is_instance_valid(shot) and shot.is_inside_tree()
		if s_ok:
			shot.step_physics(1.0 / 60.0)
			max_speed = maxf(max_speed, shot.linear_velocity.length())
			# 第 24 帧（0.4s）还在抛射段（点火延迟 0.8s）：惯性 = 速度不变
			if i == 24:
				coast_v = shot.linear_velocity.length()
			alive_frames = i
		# 全员防 freed：任何一台车都可能被爆炸打瘫析构（那正是命中证据）
		if is_instance_valid(player) and player.is_inside_tree():
			player.step_physics(1.0 / 60.0)
		if is_instance_valid(enemy) and enemy.is_inside_tree():
			enemy.step_physics(1.0 / 60.0)
		if not s_ok:
			# 弹体没了：看它是不是死在目标附近（命中爆炸）
			died_near = is_instance_valid(enemy) \
				and spawn_pos.distance_to(enemy.global_position) < 500.0
			break
		if not is_instance_valid(enemy):
			break  # 目标被打没：命中无疑
	_ok(alive_frames >= 10, "M5 弹体起飞（活过前 10 帧，无害析构不吃出生弹，实际 %d 帧）"
		% alive_frames)
	var enemy_hurt: bool = (not is_instance_valid(enemy)) \
		or (not enemy.modules.is_empty() and enemy.modules[0].hp < enemy_hp0 - 0.5)
	var dist1 := INF
	if is_instance_valid(shot) and is_instance_valid(enemy):
		dist1 = shot.global_position.distance_to(enemy.global_position)
	print("[missile] 速度 %.0f → 峰值 %.0f · 敌车 HP %.1f → %.1f · 末距 %s"
		% [v0, max_speed, enemy_hp0,
		(enemy.modules[0].hp if is_instance_valid(enemy) and not enemy.modules.is_empty() else -1.0),
		str(dist1)])
	_ok(max_speed > v0 + 100.0, "M6 点火后 Homing 在加速（%.0f → 峰值 %.0f）" % [v0, max_speed])
	# M10 判的是"未提前点火"（速度没有被推着涨），不是真空惯性——阶段 6 后
	# 弹体吃形状阻力 + 低速基底 0.5/s，500 速抛射 0.4s ≈ 500·e^(−0.2) ≈ 409，
	# 掉 18% 是物理本相。带上限（不许加速）与下限（不许被异常拖垮）。
	_ok(coast_v > 0.0 and coast_v < v0 * 1.02 and coast_v > v0 * 0.75,
		"M10 抛射段未提前点火（0.4s 时速度 %.0f，出膛 %.0f，只许慢不许快）" % [coast_v, v0])
	_ok(enemy_hurt or (dist1 != INF and dist1 < 100.0),
		"M7 命中目标或抵近（敌车受伤=%s 末距=%.0f）" % [str(enemy_hurt), dist1])

	# ---- 场景二：导弹炮（2026-12-31 用户需求：连发测试工具，不走解除对接）----
	var gun_def = ModuleDefs.get_module(&"core:m2_missile_gun")
	_ok(gun_def != null, "G0 导弹炮模块 core:m2_missile_gun 存在")
	if gun_def == null:
		_finish()
		return
	var gun_body = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.PLAYER},
		{"def": gun_def, "faction": Types.Faction.PLAYER},
		{"def": ModuleDefs.get_module(&"core:r1_radar"), "faction": Types.Faction.PLAYER},
	])
	if gun_body == null:
		_ok(false, "G0a 导弹炮车 spawn 失败")
		_finish()
		return
	gun_body.global_position = Vector2(-200, 0)
	var gun_module = null
	var radar_module = null
	for m in gun_body.modules:
		if ModuleAbility.first_of(m.def, AbilitiesScript.Weapon) != null:
			gun_module = m
		if ModuleAbility.first_of(m.def, AbilitiesScript.Radar) != null:
			radar_module = m
	_ok(gun_module != null and radar_module != null, "G1 炮车上有武器模块和雷达模块")
	if gun_module == null or radar_module == null:
		_finish()
		return

	# G2 没接线：照常开火，弹体不追踪（直飞哑弹）
	var fly_def2 = ModuleDefs.get_module(&"core:m1_missile_fly")
	var shot_dumb = combat.spawn_bullet(Vector2(-160, 0), Vector2.RIGHT, 400.0,
		fly_def2, Types.Faction.PLAYER, gun_body, 0.0, 20.0, 20.0, 400.0, {}, gun_module)
	_ok(shot_dumb != null and shot_dumb.modules[0].get_state(&"homing_target", null) == null,
		"G2 没接线：导弹炮照常出膛，弹体不带追踪目标（直飞）")

	# G3 接线 + 雷达锁定：出膛就装定目标，剖面改指向目标
	var enemy2 = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.HOSTILE}])
	if enemy2 == null:
		_ok(false, "G3a 敌车 spawn 失败")
		_finish()
		return
	enemy2.global_position = Vector2(200, 0)
	radar_module.set_state(&"radar_lock", enemy2.modules[0])
	gun_body.signal_overrides[gun_body._override_key(gun_module, &"lock")] = {"module": radar_module}
	var shot_guided = combat.spawn_bullet(Vector2(-160, 0), Vector2.UP, 400.0,
		fly_def2, Types.Faction.PLAYER, gun_body, 0.0, 20.0, 20.0, 400.0, {}, gun_module)
	_ok(shot_guided != null
		and shot_guided.modules[0].get_state(&"homing_target", null) == enemy2.modules[0],
		"G3 接线+雷达锁：出膛装定锁定目标（朝上打也会拐向目标）")
	var tasm = enemy2
	var tpos: Vector2 = tasm.module_world_position(enemy2.modules[0])
	_ok(absf(shot_guided.aim_dist - maxf(Vector2(-160, 0).distance_to(tpos), 60.0)) < 1.0,
		"G4 剖面改指向锁定目标（aim_dist %.0f）" % shot_guided.aim_dist)

	# G5 tick 3 秒：拐弯命中（发射方向朝上 = 纯拐弯考核）
	var enemy_hp2: float = enemy2.modules[0].hp
	var hit := false
	var g5_spawn: Vector2 = shot_guided.global_position
	for i in 180:
		await get_tree().physics_frame
		if is_instance_valid(shot_guided) and shot_guided.is_inside_tree():
			shot_guided.step_physics(1.0 / 60.0)
			if i % 30 == 0:
				var alt_v: Variant = shot_guided.get("v_altitude")
				var alt: float = float(alt_v) if alt_v != null else -1.0
				print("[missile] G5 f%d pos=%s v=%.0f dir=%.1f° alt=%.1f"
					% [i, str(shot_guided.global_position.round()),
					shot_guided.linear_velocity.length(),
					rad_to_deg(shot_guided.linear_velocity.angle()) if shot_guided.linear_velocity.length() > 1.0 else -999.0,
					alt])
		if is_instance_valid(gun_body) and gun_body.is_inside_tree():
			gun_body.step_physics(1.0 / 60.0)
		if is_instance_valid(enemy2) and enemy2.is_inside_tree():
			enemy2.step_physics(1.0 / 60.0)
		if (not is_instance_valid(enemy2)) or enemy2.modules.is_empty() \
				or enemy2.modules[0].hp < enemy_hp2 - 0.5:
			hit = true
			break
		if not (is_instance_valid(shot_guided) and shot_guided.is_inside_tree()):
			print("[missile] G5 弹体第 %d 帧消失（出膛点 %s，敌车 %s）"
				% [i, str(g5_spawn), str(enemy2.global_position if is_instance_valid(enemy2) else Vector2.INF)])
			break
	_ok(hit, "G5 朝上发射拐弯命中敌车（敌车 HP %.1f → %.1f）" % [enemy_hp2,
		enemy2.modules[0].hp if is_instance_valid(enemy2) and not enemy2.modules.is_empty() else -1.0])
	_finish()


func _finish() -> void:
	print("[missile] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[missile] PASS  %s" % what)
	else:
		_fail += 1
		print("[missile] FAIL  %s" % what)
