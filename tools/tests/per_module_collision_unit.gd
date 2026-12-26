extends Node2D

## 【回归 · 弹体基类统一逐模块碰撞豁免（2026-12-26 用户定音）】
## 不是富尔顿特例：所有弹头对碰撞豁免都只认「命中模块是不是在发射器从属逻辑树上」。
## 用最普通的穿甲弹走真实 CombatService 生成 + 物理步进，验：
##   ① 打目标车上已归入玩家逻辑树的模块 → 直接穿过（不扣血、不阻挡）；
##   ② 打同一刚体上仍属敌方的模块 → 命中扣血；
##   ③ 一发弹先穿过己方模块、再命中同一刚体后方的敌方模块 → 不再整块豁免。
## 这三条同时覆盖「夺取对方炮塔后打它自己」：按模块而非按刚体判豁免。
##
## 用法：godot --headless --path . res://tools/tests/per_module_collision_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const GameSession = preload("res://game/scenes/game_session.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	ContentResolver.set_level_file("")
	GameSession.external_file = ""
	GameSession.level_id = &"dock_demo"
	var arena = ArenaViewScene.instantiate()
	add_child(arena)
	for _i in 30:
		await get_tree().physics_frame
	await _run(arena)
	print("[per_module_collision] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[per_module_collision] PASS  ", msg)
	else:
		_fail += 1
		print("[per_module_collision] FAIL  ", msg)


func _run(arena) -> void:
	var sim = arena.sim
	var p = sim.player_assembly
	var hull_def = ModuleDefs.get_module(&"core:demo_hull")
	var skirt_def = ModuleDefs.get_module(&"core:demo_skirt")
	var wl_def = ModuleDefs.get_module(&"core:wl1_link")
	var bullet_def = ModuleDefs.get_module(&"core:shell_semiauto")
	_ok(hull_def != null and skirt_def != null and wl_def != null and bullet_def != null,
		"前置：车体 / 侧裙 / 无线 / 普通穿甲弹定义都在")
	if hull_def == null or skirt_def == null or wl_def == null or bullet_def == null:
		return

	# 核心 + 侧裙 + 无线焊成同一刚体（强制对接后敌我同体的真实形状）
	var target = sim.bake.spawn_component([
		{"def": hull_def, "xform": Transform2D.IDENTITY},
		{"def": skirt_def, "xform": Transform2D(0.0, Vector2(0.0, 24.0))},
		{"def": wl_def, "xform": Transform2D(0.0, Vector2(0.0, -24.0))},
	])
	sim.assemblies.append(target)
	var hull = null
	var skirt = null
	for m in target.modules:
		if m.def.is_core:
			hull = m
		elif m.def.id == &"core:demo_skirt":
			skirt = m
	_ok(hull != null and skirt != null, "前置：靶车有一块核心 + 一块非核心模块")
	if hull == null or skirt == null:
		return

	# E9 手测车只有富尔顿装置，先接一块无线模块，活入侵关系才成立
	p.add_module(sim.bake.make_module(wl_def), Transform2D(0.0, Vector2(0.0, -50.0)))

	var my_core = p.control_core()
	_ok(my_core != null, "前置：玩家有活跃核心")
	# 用引擎既有拓扑把侧裙挂到玩家逻辑树（黑客模块控制后的真实形状）
	target.add_intrusion(p)
	skirt.connected_by = my_core
	_ok(target.owner_root(skirt) == my_core, "被控侧裙沿 owner_root 归到玩家核心")
	_ok(target.owner_root(hull) != my_core, "靶车核心仍不归玩家核心")

	var gun = p.control_core()
	var hp_hull0: float = hull.hp
	var hp_skirt0: float = skirt.hp

	# ① 普通弹打已归入玩家逻辑树的侧裙：穿过，两块模块都不扣血
	await _fire_and_step(sim, p, target, gun, bullet_def, Vector2(0.0, 24.0), 20)
	_ok(skirt.hp >= hp_skirt0 - 0.001 and hull.hp >= hp_hull0 - 0.001,
		"普通弹打被控模块：整块穿过，不扣血（%s / %s）" % [str(skirt.hp), str(hull.hp)])

	# ② 普通弹打仍属敌方的核心：命中扣血（同一块刚体，仅换命中模块）
	await _fire_and_step(sim, p, target, gun, bullet_def, Vector2.ZERO, 20)
	_ok(hull.hp < hp_hull0 - 0.001,
		"普通弹打同刚体未控模块：命中扣血（%.2f → %.2f）" % [hp_hull0, hull.hp])

	# ③ 侧裙挪到弹道前方：一发弹先穿过己方侧裙，再命中后方敌核心
	skirt.local_xform = Transform2D(0.0, Vector2(-26.0, 0.0))
	target.bake(target.modules)
	# bake 会重建模块与形状引用，重新取回
	for m in target.modules:
		if m.def.is_core:
			hull = m
		elif m.def.id == &"core:demo_skirt":
			skirt = m
	skirt.connected_by = my_core
	target.add_intrusion(p)
	_ok(target.owner_root(skirt) == my_core, "重烘后侧裙仍归玩家核心")
	var hp_hull1: float = hull.hp
	var hp_skirt1: float = skirt.hp
	await _fire_and_step(sim, p, target, gun, bullet_def, Vector2.ZERO, 20)
	_ok(skirt.hp >= hp_skirt1 - 0.001 and hull.hp < hp_hull1 - 0.001,
		"先碰己方模块再碰敌模块：只豁免己方，后方敌模块照常命中")
	_ok(sim.assemblies.has(target), "靶车未被整块错误豁免或误删")


## 从靶车左侧 90px 平射一发普通弹，跑到弹头越过靶车为止。
func _fire_and_step(sim, p, target, gun, bullet_def, aim_offset: Vector2, frames: int) -> void:
	target.linear_velocity = Vector2.ZERO
	target.angular_velocity = 0.0
	var from: Vector2 = target.global_position + Vector2(-90.0, 0.0) + aim_offset
	var to: Vector2 = target.global_position + aim_offset
	sim.combat.spawn_bullet(from, (to - from).normalized(), 900.0, bullet_def,
		TypesScript.Faction.PLAYER, p.fire_ignore(gun), 0.0)
	for _i in frames:
		await get_tree().physics_frame
