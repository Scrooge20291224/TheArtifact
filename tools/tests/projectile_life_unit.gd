extends Node2D

## 【测试工装 · 不属于引擎】弹体生命周期：空气阻力 + 无害析构（2026-12-22 定音）。
##
## 直射弹不再有寿命：飞行减速只来自弹种 air_drag（Godot 线性阻尼，指数衰减），
## 速度跌破 ImpactRules.MIN_SPEED（伤害公式零伤线：低于它的命中恒为 0 伤害）
## 的当帧，引擎按"物理上无害"析构弹体——析构原因是"不可能造成伤害"，
## 不是"寿命到了"。榴弹保持真空抛体（闭式射程解 Howitzer.solve_lob 与
## 预览红线都依赖真空弹道），且由重力保证落地引爆，不走本析构。
##
## 用法：godot --headless --path . res://tools/tests/projectile_life_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")
const VehiclesScript = preload("res://game/prefabs/vehicles.gd")
const ImpactRules = preload("res://engine/sim/rules/impact_rules.gd")
## 纯物理生命周期测试用无 NPC、无地形的平地图：dock_demo 里开着一场
## NPC 实战，流弹与拦截会随机扫过测试航道（曾把测试榴弹半路打下来）。
const LEVEL_FILE := "res://tools/tests/levels/a1_flat.json"
const LEVEL_ID := &"a1_flat"

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[projectile_life] PASS  ", msg)
	else:
		_fail += 1
		print("[projectile_life] FAIL  ", msg)


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var shell = ModuleDefsScript.get_module(&"core:shell_semiauto")
	var grenade = ModuleDefsScript.get_module(&"core:grenade")
	# 硬编码物理步长（与 arc_unit 同款）：headless 下 get_physics_process_delta_time()
	# 曾返回异常大值，会让榴弹首帧 altitude 直接击穿地面引爆
	var dt := 1.0 / 60.0

	# 0) 数据口径：直射弹有阻力无寿命，榴弹真空（§29.9 阶段 6：阻力从形状
	#    涌现——def 数值口径换 shape_ratio × 基础系数；榴弹真空靠 is_lob
	#    引擎强制，不靠数值为 0，spawn 出来的弹体 damp 必须是 0）
	_ok(ModuleDef.air_drag_of(shell, 1000.0) > 0.0 and shell.projectile_lifetime == 0.0,
		"直射弹：形状阻力生效（820 速等效 damp %.2f/s）、不再配寿命"
			% ModuleDef.air_drag_of(shell, 820.0))
	_ok(grenade.grenade == true,
		"榴弹：曲射弹种（真空性由 is_lob 在弹体上强制，见下；6s 为兜底引信非寿命语义）")

	# 1) 阻力生效：0.5s 后速度应落在 v0·e^(−damp·t) 附近
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER)
	var b = sim.assemblies.back()
	var v0: float = b.linear_velocity.length()
	for i in 30:
		await get_tree().physics_frame
		if is_instance_valid(b):
			b.step_physics(dt)
	var v1: float = b.linear_velocity.length() if is_instance_valid(b) else 0.0
	_ok(is_instance_valid(b) and v1 < v0 * 0.8,
		"直射弹吃空气阻力（%.0f → %.0f px/s，0.5s）" % [v0, v1])
	# v² 衰减模型（§29.9）：damp(速度) = max(COEF·形状比·v, 低速基底)——变速
	# 过程，固定指数带不成立。期望值用**与引擎同一离散式**数值积分（每步 damp
	# 按当前速度取），0.4~0.6s 容差带判（headless 步进有抖动）。
	# COEF·形状比 由等效式反推：air_drag_of(1000) = max(COEF·w·1000, FLOOR)
	# → COEF·w = air_drag_of(1000)/1000（1000 速下 v² 项远大于基底）。
	var cw: float = ModuleDef.air_drag_of(shell, 1000.0) / 1000.0
	var v_exp := v0
	for i in 24:
		v_exp *= maxf(0.0, 1.0 - maxf(cw * v_exp, ModuleDef.SHAPE_DRAG_FLOOR) * (1.0 / 60.0))
	var v_exp_hi := v_exp
	for i in 6:
		v_exp_hi *= maxf(0.0, 1.0 - maxf(cw * v_exp_hi, ModuleDef.SHAPE_DRAG_FLOOR) * (1.0 / 60.0))
	_ok(is_instance_valid(b) and v1 > v_exp_hi * 0.97 and v1 < v_exp * 1.03,
		"衰减速率符合 v² 形状阻力（0.5s 期望 %.0f / 0.4s 期望 %.0f，实测 %.0f）"
			% [v_exp_hi, v_exp, v1])

	# 2) 榴弹真空：2D 平面速度全程恒定（y=450 航道在 dock_demo 全程无障碍，
	#    别用 y=300——那里有墙 [−30,280,360×40]，榴弹会撞墙引爆）
	var death := [Vector2.INF, -9.9, -9.9]
	sim.bus.assembly_destroyed.connect(func(body) -> void:
		if body != null:
			# 注意：destroy 时 modules 已被清空（见 arc_unit 同款陷阱），不能按弹种过滤
			death[0] = body.global_position
			death[1] = body.altitude
			death[2] = body.linear_velocity.length())
	sim.combat.spawn_bullet(Vector2(-500.0, 450.0), Vector2.RIGHT, 820.0,
		grenade, TypesScript.Faction.PLAYER, null, 400.0)
	var g = sim.assemblies.back()
	var gv0: float = g.linear_velocity.length()
	_ok(g.linear_damp == 0.0,
		"榴弹真空抛体（弹体 damp=%.1f，闭式射程解有效）" % g.linear_damp)
	for i in 30:
		await get_tree().physics_frame
		if is_instance_valid(g):
			g.step_physics(dt)
	var gv1: float = g.linear_velocity.length() if is_instance_valid(g) else -1.0
	_ok(is_instance_valid(g) and absf(gv1 - gv0) < 1.0,
		"榴弹 2D 速度恒定（%.1f → %.1f px/s）" % [gv0, gv1])
	if not is_instance_valid(g):
		print("[projectile_life] 榴弹死亡诊断: pos=%s alt=%.1f |v|=%.1f" % [
			str(death[0]), death[1], death[2]])

	# 3) 无害析构：速度跌破零伤线的当帧消失
	sim.combat.spawn_bullet(Vector2(-500.0, -300.0), Vector2.RIGHT,
		ImpactRules.MIN_SPEED + 2.0, shell, TypesScript.Faction.PLAYER)
	var slow = sim.assemblies.back()
	var frames := 0
	while is_instance_valid(slow) and frames < 120:
		await get_tree().physics_frame
		if is_instance_valid(slow):
			slow.step_physics(dt)
		frames += 1
	_ok(not is_instance_valid(slow) and frames <= 30,
		"速度跌破零伤线（%.0f）即被无害析构（%d 帧内）" % [ImpactRules.MIN_SPEED, frames])

	# 4) 出生就在零伤线以下：第一次结算即析构
	sim.combat.spawn_bullet(Vector2(-500.0, -500.0), Vector2.RIGHT,
		ImpactRules.MIN_SPEED - 2.0, shell, TypesScript.Faction.PLAYER)
	var dead = sim.assemblies.back()
	await get_tree().physics_frame
	if is_instance_valid(dead):
		dead.step_physics(dt)
	await get_tree().physics_frame
	_ok(not is_instance_valid(dead), "出生速度低于零伤线的弹立即析构")

	# 5) 回归保护：正常战斗速度的弹不会提前消失
	_ok(is_instance_valid(b) and b.linear_velocity.length() > ImpactRules.MIN_SPEED,
		"满速直射弹在阻力衰减下正常飞行（当前 %.0f px/s）" % (
			b.linear_velocity.length() if is_instance_valid(b) else 0.0))

	# 6) 同一台车上的不同武器，弹与弹**不互撞**（2026-12-23 用户实测）：
	#    车尾左右各装一座近防炮，两串弹出膛后弹道汇聚到同一点，
	#    以前按"同一把枪"豁免（`damage_source`），两座炮是两把枪 → 在半空互撞自毁，
	#    观感就是"拦截弹在载具前方一点消失"。判据改为"谁写得动这一发"（`ignore_core`）。
	sim.combat.spawn_bullet(Vector2(-400.0, -700.0), Vector2.RIGHT, 1500.0,
		shell, TypesScript.Faction.PLAYER)
	var twin_a = sim.assemblies.back()
	sim.combat.spawn_bullet(Vector2(400.0, -700.0), Vector2.LEFT, 1500.0,
		shell, TypesScript.Faction.PLAYER)
	var twin_b = sim.assemblies.back()
	# 模拟"同一台车的两座炮"：同一个控制核心、不同的枪
	var shared_core = twin_a.modules[0]
	twin_a.ignore_core = shared_core
	twin_b.ignore_core = shared_core
	var met := false
	for i in 40:
		await get_tree().physics_frame
		if is_instance_valid(twin_a):
			twin_a.step_physics(dt)
		if is_instance_valid(twin_b):
			twin_b.step_physics(dt)
		if is_instance_valid(twin_a) and is_instance_valid(twin_b) \
				and twin_a.position.x >= twin_b.position.x:
			met = true
	_ok(met and is_instance_valid(twin_a) and is_instance_valid(twin_b),
		"同车两座炮的弹迎面交汇也不互撞（%s / %s）" % [
			"存活" if is_instance_valid(twin_a) else "消失",
			"存活" if is_instance_valid(twin_b) else "消失"])

	# 7) 不同车的弹照常互撞（拦截不能因此失效）
	sim.combat.spawn_bullet(Vector2(-400.0, -900.0), Vector2.RIGHT, 1500.0,
		shell, TypesScript.Faction.HOSTILE)
	var foe = sim.assemblies.back()
	sim.combat.spawn_bullet(Vector2(400.0, -900.0), Vector2.LEFT, 1500.0,
		shell, TypesScript.Faction.PLAYER)
	var mine = sim.assemblies.back()
	foe.ignore_core = foe.modules[0]
	mine.ignore_core = shared_core
	for i in 40:
		await get_tree().physics_frame
		if is_instance_valid(foe):
			foe.step_physics(dt)
		if is_instance_valid(mine):
			mine.step_physics(dt)
	_ok(not is_instance_valid(foe) or not is_instance_valid(mine),
		"不同来源的弹照常互相拦截（不因豁免而失去拦截能力）")

	# 8) 动能弹撞地析构（2026-12-23 用户确认）：无爆炸战斗部的穿甲弹同样
	#    撞地即毁——`_detonate` 末行恒 `_destroy_self()`，`_explodes()` 只决定
	#    要不要先结清爆炸伤害，与弹种无关。对地剖面（z0=20 → z1=0、600px）
	#    走到落点即触发高度 ≤ 地表 → 析构，不许穿地飞走。
	var kd := [Vector2.INF, INF]
	sim.bus.assembly_destroyed.connect(func(body) -> void:
		if body != null:
			kd[0] = body.global_position
			kd[1] = body.altitude)
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER, null, 0.0, 20.0, 0.0, 600.0)
	var kb = sim.assemblies.back()
	var kf := 0
	while is_instance_valid(kb) and kf < 120:
		await get_tree().physics_frame
		if is_instance_valid(kb):
			kb.step_physics(dt)
		kf += 1
	# 形状阻力 1.14/s 下覆盖 600px 约 0.9~1.1s（54~66 帧），留余量判 80
	_ok(not is_instance_valid(kb) and kf <= 80,
		"动能弹（无爆炸战斗部）撞地析构（%d 帧内）" % kf)
	_ok(kd[1] <= 1.0 and absf(kd[0].x - 100.0) < 40.0,
		"析构点落在剖面终点地表（x=%.0f alt=%.1f，理论 x=100）" % [kd[0].x, kd[1]])

	# 9) 装配体级形状阻力（2027-01-01 用户实测纠偏）：聚合口径是**整装配体**
	#    投影宽 ÷ √总面积，不是逐模块取最大——同样的 6 块首上装甲
	#    （core:glacis，多边形 [(-6,-13),(4,-8),(4,8),(-6,13)]，面积 210），
	#    沿速度码成长条（y 向投影 26）阻力小，摊成宽排（y 向投影 156）阻力大。
	#    旧实现按单块形状比取最大（26/√210≈1.79 恒定），摆放怎么排都不变——
	#    正是用户报的"两者都在 0.3 左右"。
	var glacis = ModuleDefsScript.get_module(&"core:glacis")
	_ok(glacis != null, "首上装甲 core:glacis 取得到")
	if glacis != null:
		var row_specs: Array = []
		var stack_specs: Array = []
		for i in 6:
			row_specs.append({"def": glacis, "xform": Transform2D(0.0, Vector2(float(i) * 10.0, 0.0))})
			stack_specs.append({"def": glacis, "xform": Transform2D(0.0, Vector2(0.0, float(i) * 26.0))})
		var row_body = sim.combat.bake.spawn_component(row_specs)
		var stack_body = sim.combat.bake.spawn_component(stack_specs)
		var TEST_SPEED := 300.0
		var damp_row: float = row_body.shape_drag(Vector2.RIGHT, TEST_SPEED)
		var damp_stack: float = stack_body.shape_drag(Vector2.RIGHT, TEST_SPEED)
		# 闭式期望：长条 y 投影 26、宽排 y 投影 156，总面积 6×210=1260
		var exp_row: float = ModuleDef.SHAPE_DRAG_COEF * (26.0 / sqrt(1260.0)) * TEST_SPEED
		var exp_stack: float = ModuleDef.SHAPE_DRAG_COEF * (156.0 / sqrt(1260.0)) * TEST_SPEED
		_ok(damp_stack > damp_row * 4.0,
			"同料 6 块装甲：宽排阻力显著高于长条（%.2f/s vs %.2f/s）" % [damp_stack, damp_row])
		_ok(absf(damp_row - exp_row) < exp_row * 0.02,
			"长条阻力符合整装闭式期望（实测 %.3f vs 期望 %.3f）" % [damp_row, exp_row])
		_ok(absf(damp_stack - exp_stack) < exp_stack * 0.02,
			"宽排阻力符合整装闭式期望（实测 %.3f vs 期望 %.3f）" % [damp_stack, exp_stack])

	print("[projectile_life] 通过 %d · 失败 %d" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(_fail)
