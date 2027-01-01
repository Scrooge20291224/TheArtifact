extends Node2D

## 【测试工装 · 不属于引擎】直射弹 vs 地形高度区（c_sight 高台）。
##
## 回归点：弹体曾复载具的"通行例外"，中心一进高台区域就把台体例外加回来，
## 导致低地打向高崖的子弹偶尔从台体内部穿过去；且地形体是 CollisionPolygon2D，
## 法线求不出来、装甲比穿透也没封。现在弹体按弹道高度独立判挡、地形恒不可贯穿。
##
## 用法：godot --headless --path . res://tools/tests/terrain/ballistic_terrain_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")

const LEVEL_FILE := "res://tools/tests/levels/arc_wall.json"
const CLIFF_X := -300.0
# 西侧瞭望坡（a=(-550,650) dir=(1,0) L=250 H=180）：坡脚在 x=-550，
# 坡面沿 x 线性升到 180；平飞高度 20（地表 0 + EYE_H）应在 h=180t/250=20
# 即 x≈-522 处越线引爆，而不是被坡的外缘（邻接式代表高度）挡在 -550。

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[ballistic_terrain] PASS  ", msg)
	else:
		_fail += 1
		print("[ballistic_terrain] FAIL  ", msg)


func _ready() -> void:
	ContentResolver.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(&"c_sight")
	var def = ModuleDefsScript.get_module(&"core:shell_semiauto")
	# §29.10 物理判定：semiauto（m≈0.125、口径 8）1000 速正对砖墙（A=20）
	# 穿甲压力 15600 ≥ PEN_K×20=2600 → 判穿——地形恒不可穿的语义由引擎强制
	# （is_terrain 豁免），不靠弹种没有穿透能力。
	var verdict: String = ImpactRules.resolve_penetration(
		0.1248, 8.0, 20.0, Vector2(1000.0, 0.0), Vector2(-1.0, 0.0))
	_ok(verdict == "pierce", "测试弹对砖墙物理判穿（%s），地形仍由引擎恒拦" % verdict)

	# 1) 平地正对 180 高台西崖连发：全部停在崖外，不得穿入台体
	var low_shots: Array = []
	for y in [-400.0, -200.0, 0.0, 200.0, 400.0]:
		sim.combat.spawn_bullet(Vector2(-700.0, y), Vector2.RIGHT, 1000.0,
			def, TypesScript.Faction.PLAYER)
		low_shots.append({"y": y, "asm": sim.assemblies.back()})
	# 2) 贴崖掠射（跳弹回归）：shell_semiauto 跳弹极限 15°，掠射角必须 ≤ 15°。
	#    从南侧发射、方向几乎正北只偏东 12°（掠射角 = asin(|vx|/|v|) = 12°），
	#    在 y≈-365 处蹭上西崖垂直面 → 应跳弹折返（法线取 CollisionPolygon2D 边）。
	sim.combat.spawn_bullet(Vector2(-350.0, -600.0),
		Vector2(sin(deg_to_rad(12.0)), cos(deg_to_rad(12.0))).normalized(),
		1000.0, def, TypesScript.Faction.PLAYER)
	var graze = sim.assemblies.back()
	# 3) 台顶平飞：应从自己脚下的台体上方飞过
	sim.combat.spawn_bullet(Vector2(-250.0, 400.0), Vector2.RIGHT, 1000.0,
			def, TypesScript.Faction.PLAYER)
	var top = sim.assemblies.back()
	# 4) 缓坡飞越：平射西侧瞭望坡（发射点决定，非目标区域代表高度）——
	#    坡脚入射点低于弹道应放行，坡面爬升越线（x≈-522）才就地引爆
	sim.combat.spawn_bullet(Vector2(-700.0, 650.0), Vector2.RIGHT, 1000.0,
			def, TypesScript.Faction.PLAYER)
	var ramp = sim.assemblies.back()

	# 60 帧：空气阻力（air_drag 0.8）下掠射弹 ~17 帧到崖沿，留足观测余量
	var bounced := false
	var ramp_last_x := -INF
	for _f in 60:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if a.get("is_ballistic") == true:
				a.step_physics(get_physics_process_delta_time())
		if is_instance_valid(graze) and graze.linear_velocity.x < -100.0:
			bounced = true
		if is_instance_valid(ramp):
			ramp_last_x = ramp.global_position.x
	_ok(bounced, "12° 贴崖掠射发生跳弹（掠射角 ≤ 跳弹极限 15°）")

	var breached := 0
	for s in low_shots:
		var a = s["asm"]
		if is_instance_valid(a) and a.global_position.x > CLIFF_X + 25.0:
			breached += 1
	_ok(breached == 0, "低地射向 180 高台：0/%d 发穿入台体" % low_shots.size())
	_ok(is_instance_valid(top) and top.global_position.x > CLIFF_X + 250.0,
		"台顶平飞的子弹越过脚下台体（x=%.1f）" % (
			top.global_position.x if is_instance_valid(top) else -9999.0))
	_ok(not is_instance_valid(ramp) and ramp_last_x > -545.0 and ramp_last_x <= -450.0,
		"缓坡飞越：越过坡脚（x>-550）并在坡面越线处引爆（最后位置 x=%.1f）" % ramp_last_x)

	print("[ballistic_terrain] 通过 %d · 失败 %d" % [_pass, _fail])
	ContentResolver.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(_fail)
