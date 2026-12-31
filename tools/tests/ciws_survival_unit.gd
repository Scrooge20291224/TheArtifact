extends Node2D

## 【测试工装 · 不属于引擎】CIWS 生存冒烟 + 命中区间规则（2026-12-23 用户定音）。
##
## ① 命中区间：弹高 ∈ [目标处地面, 地面+底盘身高] 才接触/撞击伤害；
##    区间外（车顶上方掠过 / 高台下低弹从车底投影穿过）一律飞掠。
##    悬浮车下界抬到 车顶−20（车下有悬浮间隙），但**只豁免撞击**——
##    爆炸伤害是 2D 距离剂量，照样掉血。
## ② 生存冒烟：敌方持续火力（4 波直射弹流 + 2 发高抛榴弹）vs 玩家车 CIWS——
##    间歇性拦截会漏弹磨死玩家，本用例验证拦截消化绝大部分弹流、车体存活。
##
## 用法：godot --headless --path . res://tools/tests/ciws_survival_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")
const VehiclesScript = preload("res://game/prefabs/vehicles.gd")
const DamageNatureScript = preload("res://engine/sim/world/damage_nature.gd")
## 纯弹体测试用无 NPC、无地形的平地图（同 intercept 口径）
const LEVEL_FILE := "res://tools/tests/levels/a1_flat.json"
const LEVEL_ID := &"a1_flat"

## 平地默认底盘身高（TerrainRules.EYE_H）——命中区间 = [0, 20]
const EYE_H := 20.0
## 区间内/外的测试弹高：区内取 14（离下界/上界都留余量），区外取 60（车顶 3 倍）
const ALT_IN_BAND := 14.0
const ALT_OVER_TOP := 60.0

var _pass := 0
var _fail := 0
var _deaths: Array = []


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[ciws_survival] PASS  ", msg)
	else:
		_fail += 1
		print("[ciws_survival] FAIL  ", msg)


func _total_hp(veh) -> float:
	var s := 0.0
	for m in veh.modules:
		s += float(m.hp)
	return s


## 步进。all=false 只推弹体（纯弹道用例）；all=true 整场推（载具能力要 tick，
## CIWS 才会转塔开火）。
func _step(sim, frames: int, dt: float, all := false) -> void:
	for _f in frames:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if is_instance_valid(a) and (all or a.get("is_ballistic") == true):
				a.step_physics(dt)


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var shell = ModuleDefsScript.get_module(&"core:shell_semiauto")
	var grenade = ModuleDefsScript.get_module(&"core:grenade")
	var hull = ModuleDefsScript.get_module(&"core:demo_hull")
	# 硬编码物理步长（headless 下 delta 异常大，见 projectile_life 同款陷阱）
	var dt := 1.0 / 60.0
	sim.bus.assembly_destroyed.connect(func(body) -> void:
		if body != null:
			_deaths.append({"pos": body.global_position, "alt": body.altitude,
				"id": body.get_instance_id()}))

	# ── ①a 区间外飞掠：裸车体（只装 demo_hull，无 CIWS 干扰）在原点，
	#    直射弹剖面 z 恒 60（车顶 20 的 3 倍）横穿车身 → HP 纹丝不动 ──
	var veh1 = sim.bake.spawn_component(
		[{"def": hull, "faction": Types.Faction.PLAYER}])
	sim.assemblies.append(veh1)
	await _step(sim, 1, dt)
	var hp0 := _total_hp(veh1)
	_ok(hp0 > 0.0, "裸车体烘焙可用（总 HP %.0f）" % hp0)
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 820.0,
		shell, TypesScript.Faction.HOSTILE, null, 0.0,
		ALT_OVER_TOP, ALT_OVER_TOP, 1000.0)
	await _step(sim, 120, dt)
	_ok(is_instance_valid(veh1) and absf(_total_hp(veh1) - hp0) < 0.5,
		"车顶上方掠过的弹不产生接触（HP %.0f → %.0f）" % [hp0, _total_hp(veh1)])

	# ── ①b 区间内命中：剖面 z 恒 14（∈ [0,20]）横穿车身 → HP 下降 ──
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 820.0,
		shell, TypesScript.Faction.HOSTILE, null, 0.0,
		ALT_IN_BAND, ALT_IN_BAND, 1000.0)
	sim.combat.spawn_bullet(Vector2(-500.0, 30.0), Vector2.RIGHT, 820.0,
		shell, TypesScript.Faction.HOSTILE, null, 0.0,
		ALT_IN_BAND, ALT_IN_BAND, 1000.0)
	await _step(sim, 120, dt)
	var hp1 := _total_hp(veh1) if is_instance_valid(veh1) else 0.0
	_ok(is_instance_valid(veh1) and hp1 < hp0 - 0.5,
		"区间内（地面~底盘）来的弹打中了（HP %.0f → %.0f）" % [hp0, hp1])
	# 清场：veh1 让位给 ② 的玩家车（spawn_component 固定出生在原点）
	if is_instance_valid(veh1):
		veh1.queue_free()
	sim.assemblies.erase(veh1)
	await _step(sim, 2, dt)

	# ── ①c 悬浮车的悬浮间隙（2026-12-23 用户定）：车身只厚 20，下界抬到
	#    车顶−20（=14），从车底悬浮间隙里飞来的弹穿过，不构成命中 ──
	var hv = sim.bake.spawn_component(
		[{"def": hull, "faction": Types.Faction.PLAYER}])
	hv.chassis = &"hover"
	sim.assemblies.append(hv)
	await _step(sim, 1, dt)
	var hh0 := _total_hp(hv)
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 820.0,
		shell, TypesScript.Faction.HOSTILE, null, 0.0, 5.0, 5.0, 1000.0)
	await _step(sim, 120, dt)
	_ok(is_instance_valid(hv) and absf(_total_hp(hv) - hh0) < 0.5,
		"悬浮间隙（z=5 < 车顶−20=14）来的弹穿过车底（HP %.0f → %.0f）"
			% [hh0, _total_hp(hv) if is_instance_valid(hv) else 0.0])
	sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 820.0,
		shell, TypesScript.Faction.HOSTILE, null, 0.0, 24.0, 24.0, 1000.0)
	await _step(sim, 120, dt)
	_ok(is_instance_valid(hv) and _total_hp(hv) < hh0 - 0.5,
		"悬浮车体区间内（z=24 ∈ [14,34]）的弹打中了（HP %.0f → %.0f）"
			% [hh0, _total_hp(hv) if is_instance_valid(hv) else 0.0])
	if is_instance_valid(hv):
		hv.queue_free()
		sim.assemblies.erase(hv)
	await _step(sim, 2, dt)

	# ── ①d 悬浮间隙只豁免**撞击**，不豁免爆炸（2026-12-23 用户定）：
	#    爆炸伤害走 `DamageNature` 的 2D 距离剂量，与高度轴无关 →
	#    悬浮车被炸一样掉血（不能拿"车下有间隙"当防爆盾）。
	var hv2 = sim.bake.spawn_component(
		[{"def": hull, "faction": Types.Faction.PLAYER}])
	hv2.chassis = &"hover"
	sim.assemblies.append(hv2)
	await _step(sim, 1, dt)
	var hx0 := _total_hp(hv2)
	# 伤害区按 interval（0.1s）结算，且必须等它寿命结束再走——
	# 残留的爆炸会把后面 ② 的玩家车（同样出生在原点）一起炸掉。
	DamageNatureScript.explosion(sim, Vector2.ZERO, 120.0, 150.0, 0.12,
		sim.lifecycle, 0.0, 0.0)
	await _step(sim, 16, dt)
	_ok(is_instance_valid(hv2) and _total_hp(hv2) < hx0 - 0.5,
		"悬浮车照样吃爆炸伤害（HP %.0f → %.0f）"
			% [hx0, _total_hp(hv2) if is_instance_valid(hv2) else 0.0])
	if is_instance_valid(hv2):
		hv2.queue_free()
		sim.assemblies.erase(hv2)
	await _step(sim, 2, dt)

	# ── ② 生存冒烟：敌方持续火力 vs 玩家车 CIWS ──
	#    4 波 × 6 发直射弹（剖面 z 恒 14 = 命中区间正中，漏网必命中）+
	#    2 发高抛榴弹（落点≈车心）。间歇性拦截漏弹磨死玩家 = 本用例复现的失败态。
	_deaths.clear()
	var prefab: Dictionary = VehiclesScript.get_prefab(
		&"player_demo", TypesScript.Faction.PLAYER)
	var veh2 = null
	if not prefab.is_empty():
		veh2 = sim.bake.spawn_component(prefab["specs"])
		sim.assemblies.append(veh2)
		await _step(sim, 1, dt, true)
	if veh2 != null:
		var hp2_0 := _total_hp(veh2)
		var stream_ids := {}
		var ciws_ids := {}
		var air_ids := {}
		var ground_ids := {}
		var grenade_ids := {}
		# ── ②c 剖面切换（S2 一门炮一种弹 + §29.12 发射打标）：按**预期拦截位置**
		#    的高度决策不再换弹种——高空威胁同样打主弹，只有 aa_mode 剖面切到
		#    对空（瞄向天空高度）。先空转 100 帧耗掉 TurretAI 出厂 1.5s 开火
		#    预热（_cd 初值），再放高空平飞弹（z=60，远在底盘 20 之上）；
		#    它打不中车（区间外飞掠），但 CIWS 仍按威胁判据接战。
		await _step(sim, 100, dt, true)
		sim.combat.spawn_bullet(Vector2(-500.0, 0.0), Vector2.RIGHT, 820.0,
			shell, TypesScript.Faction.HOSTILE, null, 0.0,
			ALT_OVER_TOP, ALT_OVER_TOP, 1000.0)
		for f4 in 40:
			await _step(sim, 1, dt, true)
			_watch(sim, ciws_ids, air_ids, ground_ids)
		_ok(ground_ids.size() >= 1,
			"高空弹按剖面接战（一门炮一种弹：主弹 %d 发，aa_mode 只切剖面）"
				% ground_ids.size())
		# ── ② 持续火力：4 波 × 6 发直射弹（z=14 ∈ 命中区间）+ 2 高抛榴弹 ──
		for w in 4:
			for s in 6:
				var aim_dir := (Vector2.ZERO - Vector2(-700.0, 0.0)).normalized()
				sim.combat.spawn_bullet(Vector2(-700.0, 0.0), aim_dir, 820.0,
					shell, TypesScript.Faction.HOSTILE, null, 0.0,
					ALT_IN_BAND, ALT_IN_BAND, 700.0)
				var b = sim.assemblies.back()
				stream_ids[b.get_instance_id()] = true
				await _step(sim, 8, dt, true)
				_watch(sim, ciws_ids, air_ids, ground_ids)
			if w % 2 == 1:
				sim.combat.spawn_bullet(Vector2(-800.0, 0.0), Vector2.RIGHT, 650.0,
					grenade, TypesScript.Faction.HOSTILE, null, 480.0)
				var g = sim.assemblies.back()
				grenade_ids[g.get_instance_id()] = true
				stream_ids[g.get_instance_id()] = true
			await _step(sim, 60, dt, true)
			_watch(sim, ciws_ids, air_ids, ground_ids)
		# 尾程：最后一波/榴弹也要有机会被拦或命中
		for f3 in 240:
			await _step(sim, 1, dt, true)
			_watch(sim, ciws_ids, air_ids, ground_ids)
		var intercepted := 0
		for d3 in _deaths:
			if stream_ids.has(d3.get("id")):
				intercepted += 1
		var hp2 := _total_hp(veh2) if is_instance_valid(veh2) else 0.0
		var total: int = stream_ids.size()
		print("[ciws_survival] 战报：来袭 %d（含 %d 榴弹）· 拦下 %d · CIWS 出膛 %d（对空 %d / 对地 %d）· 车体 HP %.0f → %.0f"
			% [total, grenade_ids.size(), intercepted, ciws_ids.size(),
			air_ids.size(), ground_ids.size(), hp2_0, hp2])
		_ok(ciws_ids.size() >= 10,
			"CIWS 全程持续开火（出膛 %d 发）" % ciws_ids.size())
		_ok(ground_ids.size() >= 8,
			"区间内来袭切对地弹拦截（俯视瞄准，对地弹 %d 发）" % ground_ids.size())
		_ok(intercepted >= total - 4,
			"拦截消化绝大部分弹流（%d/%d，漏网 ≤4）" % [intercepted, total])
		_ok(is_instance_valid(veh2) and hp2 >= hp2_0 * 0.5,
			"玩家车存活且战损可控（HP %.0f → %.0f，%.0f%%）"
				% [hp2_0, hp2, 100.0 * hp2 / maxf(hp2_0, 0.001)])

	print("[ciws_survival] 通过 %d · 失败 %d" % [_pass, _fail])
	ContentResolverScript.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(_fail)


## CIWS 双弹种（2026-12-23 用户定音：按预期拦截位置切换）
const CIWS_ROUND_GROUND := "core:ciws_bullet"
const CIWS_ROUND_AIR := "core:ciws_bullet_air"


## 扫一遍场上弹体，记录 CIWS 对空/对地弹出膛（观测"持续开火"，非瞬时）。
func _watch(sim, all_ids: Dictionary, air_ids: Dictionary, ground_ids: Dictionary) -> void:
	for a in sim.assemblies:
		if is_instance_valid(a) and a.get("is_ballistic") == true \
				and a.modules.size() > 0:
			var rid := String(a.modules[0].def.id)
			if rid == CIWS_ROUND_AIR:
				all_ids[a.get_instance_id()] = true
				air_ids[a.get_instance_id()] = true
			elif rid == CIWS_ROUND_GROUND:
				all_ids[a.get_instance_id()] = true
				ground_ids[a.get_instance_id()] = true
