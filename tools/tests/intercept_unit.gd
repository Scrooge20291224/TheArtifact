extends Node2D

## 【测试工装 · 不属于引擎】弹体互拦 + 直射高度剖面（2026-12-22 二定音）。
##
## 定音第 6 条：高度差在 Types.INTERCEPT_TOL 以内、俯视投影相遇的弹体
## **互相撞击拦截**——不管各自是曲射还是直射、对空还是对地打出来的。
## 高度差超容差就是从头顶/脚下飞过，谁也拦不着谁。
## 直射弹走瞄准高度剖面：对地剖面在瞄准点地表引爆（落点即弹着），
## 对空剖面爬向 (瞄准点, H_SKY) 全程不落地。
##
## 用法：godot --headless --path . res://tools/tests/intercept_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")
## 纯弹体测试用无 NPC、无地形的平地图（同 projectile_life 口径）
const LEVEL_FILE := "res://tools/tests/terrain/levels/a1_flat.json"
const LEVEL_ID := &"a1_flat"

const GRENADE_G := 800.0  # 榴弹重力（modules.json），alt(t)=z0+v_a·t−½g·t²

var _pass := 0
var _fail := 0
var _deaths: Array = []  # [{pos, alt}]


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[intercept] PASS  ", msg)
	else:
		_fail += 1
		print("[intercept] FAIL  ", msg)


func _step(sim, frames: int, dt: float, watch: Array = []) -> void:
	for _f in frames:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if is_instance_valid(a) and a.get("is_ballistic") == true:
				a.step_physics(dt)


func _grenade_alt(t: float, v_a: float, z0 := 20.0) -> float:
	return z0 + v_a * t - 0.5 * GRENADE_G * t * t


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var shell = ModuleDefsScript.get_module(&"core:shell_semiauto")
	var grenade = ModuleDefsScript.get_module(&"core:grenade")
	# 硬编码物理步长（headless 下 delta 异常大，见 projectile_life 同款陷阱）
	var dt := 1.0 / 60.0
	sim.bus.assembly_destroyed.connect(func(body) -> void:
		if body != null:
			_deaths.append({"pos": body.global_position, "alt": body.altitude}))

	# ── 1) 容差内互拦：两发平飞直射弹相向，高度差 0 ≤ INTERCEPT_TOL ──
	_deaths.clear()
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER)
	var a1 = sim.assemblies.back()
	sim.combat.spawn_bullet(Vector2(500.0, 0.0), Vector2.LEFT, 1000.0,
		shell, TypesScript.Faction.PLAYER)
	var b1 = sim.assemblies.back()
	await _step(sim, 60, dt)
	_ok(not is_instance_valid(a1) and not is_instance_valid(b1),
		"容差内（Δalt=0）相向直射弹双双互拦引爆")
	var mid := -1.0
	if _deaths.size() == 2:
		mid = absf(_deaths[0]["pos"].x - _deaths[1]["pos"].x)
	_ok(_deaths.size() == 2 and mid >= 0.0 and mid < 80.0,
		"互拦爆点重合（相距 %.0f px）" % mid)

	# ── 2) 容差外穿过：拦截弹 alt=200 剖面平飞 vs 低空弹 alt=20，差 180 ──
	sim.combat.spawn_bullet(Vector2(-500.0, -200.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER)
	var low2 = sim.assemblies.back()
	sim.combat.spawn_bullet(Vector2(500.0, -200.0), Vector2.LEFT, 1000.0,
		shell, TypesScript.Faction.PLAYER, null, 0.0, 200.0, 200.0, 1000.0)
	var high2 = sim.assemblies.back()
	_ok(is_instance_valid(high2) and absf(high2.altitude - 200.0) < 5.0,
		"aim 剖面平飞：弹沿 aim_z0=200 直线保高（alt=%.0f）" % (
			high2.altitude if is_instance_valid(high2) else -9.9))
	await _step(sim, 40, dt)
	var crossed2: bool = is_instance_valid(low2) and is_instance_valid(high2) \
		and low2.global_position.x > high2.global_position.x
	_ok(crossed2, "容差外（Δalt=180 > %d）交错穿行，互不拦截" % int(TypesScript.INTERCEPT_TOL))

	# ── 3) 直射对地剖面：z0=20 → z1=0，aim_dist=500，落点即弹着 ──
	_deaths.clear()
	sim.combat.spawn_bullet(Vector2(-500.0, 300.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER, null, 0.0, 20.0, 0.0, 500.0)
	var ag = sim.assemblies.back()
	await _step(sim, 80, dt)
	var hit_x: float = _deaths[0]["pos"].x if _deaths.size() > 0 else -9999.0
	_ok(not is_instance_valid(ag) and absf(hit_x - 0.0) < 30.0,
		"对地剖面在瞄准点地表引爆（弹着 x=%.0f，目标 0）" % hit_x)

	# ── 4) 直射对空剖面：z0=20 → z1=H_SKY，爬升全程不落地 ──
	sim.combat.spawn_bullet(Vector2(-500.0, -300.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER, null, 0.0, 20.0, TypesScript.H_SKY, 800.0)
	var aa = sim.assemblies.back()
	await _step(sim, 60, dt)
	_ok(is_instance_valid(aa) and aa.altitude > 300.0,
		"对空剖面爬升（1s 后 alt=%.0f），平地上空不误炸" % (
			aa.altitude if is_instance_valid(aa) else -9.9))

	# ── 5) 直射弹拦上升段榴弹（容差内）：相遇时榴弹 alt≈45，差 25 ──
	#    无阻力解析：t*=0.15s 相遇于 x≈-377，榴弹 alt=20+200t−400t²
	_deaths.clear()
	sim.combat.spawn_bullet(Vector2(-500.0, 100.0), Vector2.RIGHT, 820.0,
		grenade, TypesScript.Faction.PLAYER, null, 200.0)
	var g5 = sim.assemblies.back()
	sim.combat.spawn_bullet(Vector2(-227.0, 100.0), Vector2.LEFT, 1000.0,
		shell, TypesScript.Faction.PLAYER)
	var i5 = sim.assemblies.back()
	await _step(sim, 45, dt)
	_ok(not is_instance_valid(g5) and not is_instance_valid(i5),
		"直射弹拦下上升段榴弹（曲射/直射一视同仁）")
	var g_alt := -9.9
	if _deaths.size() > 0:
		for d in _deaths:
			if d["alt"] > g_alt:
				g_alt = d["alt"]
	_ok(_deaths.size() >= 1 and g_alt > 15.0 and g_alt < 90.0,
		"拦点高度在容差带内（最高死亡 alt=%.0f，解析 41~50）" % g_alt)

	# ── 6) 容差外对照：榴弹爬得高（相遇时 alt≈101，差 81），拦不到 ──
	sim.combat.spawn_bullet(Vector2(-500.0, 200.0), Vector2.RIGHT, 820.0,
		grenade, TypesScript.Faction.PLAYER, null, 600.0)
	var g6 = sim.assemblies.back()
	sim.combat.spawn_bullet(Vector2(-227.0, 200.0), Vector2.LEFT, 1000.0,
		shell, TypesScript.Faction.PLAYER)
	var i6 = sim.assemblies.back()
	await _step(sim, 45, dt)
	var crossed6: bool = is_instance_valid(g6) and is_instance_valid(i6) \
		and i6.global_position.x < g6.global_position.x
	_ok(crossed6, "高空榴弹（Δalt≈81 > 容差）从拦截弹头顶飞过")

	print("[intercept] 通过 %d · 失败 %d" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(_fail)
