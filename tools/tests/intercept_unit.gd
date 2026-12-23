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
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const VehiclesScript = preload("res://game/prefabs/vehicles.gd")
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
			_deaths.append({"pos": body.global_position, "alt": body.altitude,
				"id": body.get_instance_id()}))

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

	# ── 7) 退化直射的榴弹弹种（第七码头 SPG 实证）：剖面已指定 = 直射平飞，
	#    不能因 grenade 弹种走重力积分出膛即坠（旧行为 0.22s / 145px 自爆）──
	_deaths.clear()
	sim.combat.spawn_bullet(Vector2(-500.0, 400.0), Vector2.RIGHT, 650.0,
		grenade, TypesScript.Faction.PLAYER, null, 0.0, 20.0, 0.0, 900.0)
	var g7 = sim.assemblies.back()
	var g7_id: int = g7.get_instance_id()  # 出生时采：死后 freed 上调用会失败
	_ok(is_instance_valid(g7) and not g7.is_lob,
		"剖面指定的榴弹弹种按直射处理（is_lob 翻转，轨迹跟瞄准走）")
	await _step(sim, 60, dt)
	var flat_x: float = g7.global_position.x if is_instance_valid(g7) else -9999.0
	_ok(is_instance_valid(g7) and flat_x > -100.0,
		"退化直射榴弹平飞 1s 仍活着（x=%.0f，自爆版活不过 -355）" % flat_x)
	# 注：用例 6 的高抛榴弹（x≈730）会在这个窗口里掉进 _deaths——死亡弹体
	# 已 freed，freed 对象的 == 不可靠，身份用 instance_id（死亡时记录）匹配。
	var dead7 = null
	for f in 40:
		await _step(sim, 1, dt)
		if not is_instance_valid(g7):
			break
	for d in _deaths:
		if d.get("id") == g7_id:
			dead7 = d
	var hit7: float = dead7["pos"].x if dead7 != null else -9999.0
	var hit7_alt: float = dead7["alt"] if dead7 != null else -9999.0
	_ok(dead7 != null and absf(hit7 - 400.0) < 30.0,
		"退化直射榴弹在剖面终点（瞄准点地表）引爆（x=%.0f alt=%.2f，目标 400）" % [hit7, hit7_alt])

	# ── 8~10) 拦截预测"物理只算一遍"（2026-12-23 用户定音）：peek 对拍真实 ──
	#    物理给出下一帧坐标（peek_next_frame），火控两帧差分求速度。
	#    要害回归：peek 必须与真实积分逐帧一致——物理改了预测不能分叉。
	var TA = AbilitiesScript.TurretAI
	# 8) 曲射榴弹：peek 的平面/高度 vs 真实飞一帧
	sim.combat.spawn_bullet(Vector2(-400.0, 0.0), Vector2.RIGHT, 650.0,
		grenade, TypesScript.Faction.HOSTILE, null, 480.0)
	var g8 = sim.assemblies.back()
	var pk8: Vector3 = g8.peek_next_frame()
	await _step(sim, 1, dt)
	var act8: Vector2 = g8.global_transform * g8.center_of_mass
	_ok(is_instance_valid(g8) \
			and act8.distance_to(Vector2(pk8.x, pk8.y)) < 3.0 \
			and absf(g8.altitude - pk8.z) < 2.0,
		"曲射弹 peek 与真实下一帧一致（平面 %.2fpx / 高度 %.2f）"
			% [act8.distance_to(Vector2(pk8.x, pk8.y)), absf(g8.altitude - pk8.z)])
	# 9) 直射弹（带阻力+剖面）：peek 的平面/高度 vs 真实飞一帧
	sim.combat.spawn_bullet(Vector2(-400.0, -300.0), Vector2.RIGHT, 1000.0,
		shell, TypesScript.Faction.PLAYER, null, 0.0, 20.0, 20.0, 800.0)
	var s9 = sim.assemblies.back()
	var pk9: Vector3 = s9.peek_next_frame()
	await _step(sim, 1, dt)
	var act9: Vector2 = s9.global_transform * s9.center_of_mass
	_ok(is_instance_valid(s9) \
			and act9.distance_to(Vector2(pk9.x, pk9.y)) < 3.0 \
			and absf(s9.altitude - pk9.z) < 1.0,
		"直射弹 peek 与真实下一帧一致（平面 %.2fpx / 高度 %.2f）"
			% [act9.distance_to(Vector2(pk9.x, pk9.y)), absf(s9.altitude - pk9.z)])
	# 10) fly_time（拦截弹自己的飞行模型）：匀速 800/1500=0.533；阻力 1.2 反解
	#     −ln(1−1.2·800/1500)/1.2 ≈0.847（比匀速慢 59%——提前量落后就是没适配）；
	#     渐近线外（1.2·2000 > 1500）返回哨兵
	var t10a: float = TA.fly_time(800.0, 1500.0, 0.0)
	var t10b: float = TA.fly_time(800.0, 1500.0, 1.2)
	var t10c: float = TA.fly_time(2000.0, 1500.0, 1.2)
	_ok(absf(t10a - 0.5333) < 0.01 and absf(t10b - 0.847) < 0.02 and t10c > 10.0,
		"fly_time 阻力反解（匀速 %.3f / 阻力 %.3f / 打不到 %.1f）" % [t10a, t10b, t10c])
	await _step(sim, 3, dt)  # 清场：8/9 的弹飞远，别掉进 case 11 的死亡记录

	# ── 11) CIWS vs 普通直射弹流（"间歇性开火"主回归，2026-12-23 用户实证）──
	#    弹流 16 发、8 发/秒、从 -700px 直指车心平飞。
	#    威胁判据（用户定音）：弹速度矢量俯视投影延长线与车身外接圆相交。
	#    直指车心的弹延长线必然穿过外接圆 → 必须捕获并持续开火拦截。
	_deaths.clear()
	var prefab: Dictionary = VehiclesScript.get_prefab(
		&"player_demo", TypesScript.Faction.PLAYER)
	_ok(not prefab.is_empty() and not (prefab.get("specs", []) as Array).is_empty(),
		"player_demo 出厂烘焙规格可用")
	var veh = null
	if not prefab.is_empty():
		veh = sim.bake.spawn_component(prefab["specs"])
		sim.assemblies.append(veh)
	if veh != null:
		var shell12: ModuleDef = ModuleDefsScript.get_module(&"core:shell_semiauto")
		var stream_ids := {}
		var ciws_ids := {}
		for s in 16:
			var aim_dir := (Vector2.ZERO - Vector2(-700.0, 100.0)).normalized()
			sim.combat.spawn_bullet(Vector2(-700.0, 100.0), aim_dir, 820.0,
				shell12, TypesScript.Faction.HOSTILE)
			var b = sim.assemblies.back()
			stream_ids[b.get_instance_id()] = true
			for f2 in 8:
				await get_tree().physics_frame
				for a in sim.assemblies:
					if is_instance_valid(a):
						a.step_physics(dt)
						if a.get("is_ballistic") == true and a.modules.size() > 0 \
								and String(a.modules[0].def.id) in ["core:ciws_bullet_air", "core:ciws_bullet"] \
								and not ciws_ids.has(a.get_instance_id()):
							ciws_ids[a.get_instance_id()] = true
		# 流打完后再放 1.5s：最后一发也要有机会被拦
		for f3 in 90:
			await get_tree().physics_frame
			for a in sim.assemblies:
				if is_instance_valid(a):
					a.step_physics(dt)
					if a.get("is_ballistic") == true and a.modules.size() > 0 \
							and String(a.modules[0].def.id) in ["core:ciws_bullet_air", "core:ciws_bullet"] \
							and not ciws_ids.has(a.get_instance_id()):
						ciws_ids[a.get_instance_id()] = true
		var intercepted := 0
		for d3 in _deaths:
			if stream_ids.has(d3.get("id")):
				intercepted += 1
		_ok(ciws_ids.size() >= 5,
			"CIWS 对普通弹流真的开火了（观测到对空弹 %d 发；傻站版为 0）" % ciws_ids.size())
		_ok(intercepted >= 8,
			"弹流 16 发拦下 %d 发（≥8）" % intercepted)
		_ok(is_instance_valid(veh), "近防塔车全程存活")

	print("[intercept] 通过 %d · 失败 %d" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(_fail)
