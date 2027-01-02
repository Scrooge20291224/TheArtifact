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

	# 0) 数据口径（§29.30 统一移动阻力）：弹体减速走库仑摩擦（μ = 第五档底盘
	#    系数），不再配寿命；榴弹真空性由 is_lob 在弹体上强制
	_ok(ModuleDef.air_drag_of(shell, 1000.0) > 0.0 and shell.projectile_lifetime == 0.0,
		"直射弹：统一阻力口径下仍有微弱减速（1000 速等效 damp %.4f/s）、不再配寿命"
			% ModuleDef.air_drag_of(shell, 1000.0))
	_ok(grenade.grenade == true,
		"榴弹：曲射弹种（真空性由 is_lob 在弹体上强制，见下；6s 为兜底引信非寿命语义）")

	# 1) §29.30 用户定案验收：弹体尖细（摩擦面小）+ 质量低（正压力小）
	#    → 摩擦力极小，和实际的子弹一样——0.5s 内速度几乎不衰减。
	#    闭式期望：恒减速 a = μ·FRICTION_G·face（μ 取第五档空串系数）。
	var a_exp: float = ModuleDef.chassis_mu(ModuleDef.CHASSIS_NONE) \
		* ModuleDef.FRICTION_G * shell.shape_ratio(Vector2.RIGHT)
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER)
	var b = sim.assemblies.back()
	var v0: float = b.linear_velocity.length()
	for i in 30:
		await get_tree().physics_frame
		if is_instance_valid(b):
			b.step_physics(dt)
	var v1: float = b.linear_velocity.length() if is_instance_valid(b) else 0.0
	_ok(is_instance_valid(b) and v1 > v0 * 0.99,
		"弹体摩擦极小（%.0f → %.0f px/s，0.5s 衰减 <1%%，与真子弹一致）" % [v0, v1])
	var v_exp := v0 - a_exp * 0.5
	_ok(is_instance_valid(b) and absf(v1 - v_exp) < maxf(2.0, v0 * 0.01),
		"衰减符合恒减速闭式期望（a=%.2f/s²，期望 %.1f 实测 %.1f）" % [a_exp, v_exp, v1])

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

	# 3) 零伤线口径（§29.30）：弹体摩擦极小，速度不再**自然衰减**到零伤线
	#    （旧 FLOOR 基底的收尾职责已由寿命/撞地/拦截接管）；零伤线只拦
	#    「出生就慢」的弹（见 4）与被撞判定。低速直射弹照常飞。
	sim.combat.spawn_bullet(Vector2(-500.0, -300.0), Vector2.RIGHT,
		ImpactRules.MIN_SPEED + 2.0, shell, TypesScript.Faction.PLAYER)
	var slow = sim.assemblies.back()
	var frames := 0
	while is_instance_valid(slow) and frames < 30:
		await get_tree().physics_frame
		if is_instance_valid(slow):
			slow.step_physics(dt)
		frames += 1
	_ok(is_instance_valid(slow),
		"零伤线以上的低速弹不再自然衰减析构（摩擦极小，%d 帧存活）" % frames)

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
	# 统一阻力下弹几乎匀速，600px 约 0.6s（36 帧），留余量判 80
	_ok(not is_instance_valid(kb) and kf <= 80,
		"动能弹（无爆炸战斗部）撞地析构（%d 帧内）" % kf)
	_ok(kd[1] <= 1.0 and absf(kd[0].x - 100.0) < 40.0,
		"析构点落在剖面终点地表（x=%.0f alt=%.1f，理论 x=100）" % [kd[0].x, kd[1]])

	# 9) 装配体级等效摩擦面（§29.30）：聚合口径是**整装配体**投影宽 ÷ √总面积，
	#    不是逐模块取最大——同样的 6 块首上装甲（core:glacis，
	#    多边形 [(-6,-13),(4,-8),(4,8),(-6,13)]，面积 210），沿滑动方向码成长条
	#    （y 向投影 26）摩擦面小，摊成宽排（y 向投影 156）摩擦面大——横移失稳
	#    后阻力暴增、自己刹住是涌现行为。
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
		var face_row: float = row_body.slide_face(Vector2.RIGHT)
		var face_stack: float = stack_body.slide_face(Vector2.RIGHT)
		# 闭式期望：长条 y 投影 26、宽排 y 投影 156，总面积 6×210=1260
		var exp_row: float = 26.0 / sqrt(1260.0)
		var exp_stack: float = 156.0 / sqrt(1260.0)
		_ok(face_stack > face_row * 4.0,
			"同料 6 块装甲：宽排摩擦面显著高于长条（%.2f vs %.2f）" % [face_stack, face_row])
		_ok(absf(face_row - exp_row) < exp_row * 0.02,
			"长条摩擦面符合整装闭式期望（实测 %.3f vs 期望 %.3f）" % [face_row, exp_row])
		_ok(absf(face_stack - exp_stack) < exp_stack * 0.02,
			"宽排摩擦面符合整装闭式期望（实测 %.3f vs 期望 %.3f）" % [face_stack, exp_stack])
		# 9b) 车体系锚定（2027-01-02 用户指认：同等投影宽度下屏幕横移比竖移快
		#     ——旧实现投影轴没随车转，摩擦面锚死在屏幕轴上）。车体转 90° 后
		#     沿车长滑（屏幕纵向）的面必须与转前沿车长滑（屏幕横向）一致，
		#     横着滑（屏幕横向）则取宽面——面跟车走，不看屏幕罗盘。
		row_body.global_rotation = PI * 0.5
		var face_fwd_rot: float = row_body.slide_face(Vector2.UP)
		var face_side_rot: float = row_body.slide_face(Vector2.RIGHT)
		row_body.global_rotation = 0.0
		# 转后沿车长滑的面 = 转前的窄面（26/√1260）；转后横着滑的面 = 长条
		# 自身长轴投影（x 向 60/√1260，比窄面宽 2.3 倍——面跟车走）。
		var exp_side_rot: float = 60.0 / sqrt(1260.0)
		_ok(absf(face_fwd_rot - face_row) < exp_row * 0.02,
			"车体系锚定：转 90° 后沿车长滑的面与转前一致（%.3f vs %.3f）" % [face_fwd_rot, face_row])
		_ok(absf(face_side_rot - exp_side_rot) < exp_side_rot * 0.02,
			"车体系锚定：转 90° 后横着滑取宽面（%.3f vs 期望 %.3f）" % [face_side_rot, exp_side_rot])

	print("[projectile_life] 通过 %d · 失败 %d" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(_fail)
