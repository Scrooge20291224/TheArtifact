extends Node2D

## 雷达性能探针（2026-12-31 用户实测"装雷达非常卡"）。
##
## 量四组数，回答三个问题：
##   A vs B —— 装雷达+锁定+接线消费到底比不装贵多少（每帧 ms）；
##   C —— 视野环 rings() 半径 1500 vs 3000 的成本曲线（雷达=2×视野的代价）；
##   D —— "视野初值 + 雷达复用修正"的廉价路径量一遍作对照。
## 用法：godot --headless --path . res://tools/tests/radar_perf_unit.tscn

const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

var _pass := 0
var _fail := 0
var _bake = null
# AssemblyBody.sim 指向本节点（bake host）；echo_at/_jam_at 会读这三个字段
var assemblies: Array = []
var map_area := 4000000.0
var ew_pulses: Array = []
var vision_ring = null


func _ready() -> void:
	print("[radar-perf] 雷达性能探针 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var bus = EventBusScript.new()
	var life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	_bake.nature = _build_nature()
	life.bake_ref = weakref(_bake)

	await _scenario_ab()
	await _scenario_c()
	await _scenario_e()
	_finish()


func _build_nature():
	# 三层地形：给 rings / los_ok 一条真实的剖面解算路径
	var stack := NatureStack.new()
	var specs := [
		{"id": "plateau", "p": 1, "h": 26.0, "rect": Rect2(400, -400, 600, 900)},
		{"id": "hill", "p": 2, "h": 48.0, "rect": Rect2(700, -300, 300, 700)},
		{"id": "ridge", "p": 0, "h": 14.0, "rect": Rect2(-600, -800, 400, 1600)},
	]
	for s in specs:
		var layer := NatureStack.Layer.new()
		layer.id = StringName(String(s["id"]))
		layer.priority = int(s["p"])
		layer.height = float(s["h"])
		var r: Rect2 = s["rect"]
		layer.area = PackedVector2Array([
			r.position, Vector2(r.end.x, r.position.y),
			r.end, Vector2(r.position.x, r.end.y)])
		stack.add_layer(layer)
	return stack


## A/B 对照：装雷达（锁定 + 每帧 2 次接线消费）vs 不装，各 600 帧。
func _scenario_ab() -> void:
	var radar_def = ModuleDefs.get_module(&"core:r1_radar")
	var carrier_def = ModuleDefs.get_module(&"core:m1_missile")

	var with_radar = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.PLAYER},
		{"def": radar_def, "faction": Types.Faction.PLAYER},
		{"def": carrier_def, "faction": Types.Faction.PLAYER},
		{"def": carrier_def, "faction": Types.Faction.PLAYER},
	])
	var without_radar = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.PLAYER},
		{"def": carrier_def, "faction": Types.Faction.PLAYER},
		{"def": carrier_def, "faction": Types.Faction.PLAYER},
	])
	var enemies: Array = []
	for i in 3:
		var e = _bake.spawn_component([
			{"def": DemoDefs.boarder_core(), "faction": Types.Faction.HOSTILE},
		])
		e.global_position = Vector2(1300 + 300.0 * i, -200 + 150.0 * i)
		enemies.append(e)
	with_radar.global_position = Vector2.ZERO
	without_radar.global_position = Vector2(0, 2000)  # 物理上隔开，互不碰撞

	# 锁定：右键锁 1300 外的敌核
	var radar = null
	var radar_mod = null
	for m in with_radar.modules:
		for a in m.def.abilities:
			if a is AbilitiesScript.Radar:
				radar = a
				radar_mod = m
	if radar == null:
		_ok(false, "A0 玩家车上有雷达能力")
		return
	radar._set_lock(radar_mod, enemies[0].modules[0])
	_ok(radar.is_locked(radar_mod), "A1 雷达锁定 1300 外敌核")

	var t_a := await _tick_with(with_radar, radar, radar_mod, enemies)
	var t_b := await _tick_with(without_radar, null, null, enemies)
	print("[radar-perf] A 装雷达: 物理 %.3f + 消费 %.3f ms/帧" % [t_a["phys"], t_a["out"]])
	print("[radar-perf] B 不装雷达: 物理 %.3f ms/帧" % t_b["phys"])
	print("[radar-perf] 差值: 物理 +%.3f · 消费 %.3f ms/帧" %
		[t_a["phys"] - t_b["phys"], t_a["out"]])
	_ok(t_a["phys"] - t_b["phys"] < 1.5,
		"A2 装雷达的物理增量 < 1.5ms（实测 +%.3f ms）" % (t_a["phys"] - t_b["phys"]))
	# 拆解：回波路径的两个组件单独量
	var t_echo := 0.0
	var t_jam := 0.0
	for i in 300:
		var t0 := Time.get_ticks_usec()
		with_radar.echo_at(enemies[0], with_radar.global_transform * with_radar.center_of_mass, 1.0)
		t_echo += float(Time.get_ticks_usec() - t0)
		var t1 := Time.get_ticks_usec()
		with_radar._jam_at(with_radar.global_transform * with_radar.center_of_mass, 1.0, 1.0)
		t_jam += float(Time.get_ticks_usec() - t1)
	print("[radar-perf] A3 echo_at(含 LOS 射线): %.3f ms/次" % (t_echo / 300.0 / 1000.0))
	print("[radar-perf] A4 _jam_at(干扰侦听):     %.3f ms/次" % (t_jam / 300.0 / 1000.0))


## 每帧：step_physics 全员 + 雷达接线消费（target/locked 各一次 = 每个消费端一遍）。
## 物理与消费分开计时，增量才能归因。
func _tick_with(body, radar, radar_mod, enemies) -> Dictionary:
	var acc_phys := 0.0
	var acc_out := 0.0
	var n := 600
	for i in n:
		var t0 := Time.get_ticks_usec()
		body.step_physics(1.0 / 60.0)
		for e in enemies:
			if is_instance_valid(e):
				e.step_physics(1.0 / 60.0)
		acc_phys += float(Time.get_ticks_usec() - t0)
		if radar != null:
			var t1 := Time.get_ticks_usec()
			radar.output_point(body, radar_mod, &"target")
			radar.output_value(body, radar_mod, &"locked")
			acc_out += float(Time.get_ticks_usec() - t1)
		await get_tree().physics_frame
	return {"phys": acc_phys / float(n) / 1000.0, "out": acc_out / float(n) / 1000.0}


## C：视野环半径 1500（现状视野）vs 3000（雷达=2×视野）的成本。
func _scenario_c() -> void:
	var perc = PerceptionScript.new()
	perc.nature = _bake.nature
	var eye := Vector2.ZERO
	var t15 := _rings_avg(perc, eye, 1500.0)
	var t30 := _rings_avg(perc, eye, 3000.0)
	print("[radar-perf] C rings r=1500: %.2f ms/次" % t15)
	print("[radar-perf] C rings r=3000: %.2f ms/次（%.1f 倍）" % [t30, t30 / maxf(t15, 0.001)])
	# D：视野初值 + 单射线修正（雷达复用视野结果，不做独立整环）
	var t_fix := 0.0
	var target := Vector2(2800.0, 150.0)
	var runs := 200
	for i in runs:
		var t0 := Time.get_ticks_usec()
		var d := (target - eye).normalized()
		# 初值：从视野环里查这条方向的可见区间（复用，不重扫）
		var spans: PackedFloat32Array = VisibilityScript.ground_spans(
			perc.nature, eye, d, 3000.0, 34.0)
		var dist := eye.distance_to(target)
		var visible := false
		for j in range(0, spans.size() - 1, 2):
			if dist >= spans[j] and dist <= spans[j + 1]:
				visible = true
				break
		t_fix += float(Time.get_ticks_usec() - t0)
	print("[radar-perf] D 视野初值+单方向修正: %.3f ms/次（复用路径对照）" % (t_fix / float(runs) / 1000.0))


## E：视野初值复用（2026-12-31 用户定案「雷达=视野×2，复用初值做修正」）。
## 手动喂环（模拟 view 收割点），断言查表判定与真算同答案、超程失锁、
## 过期回落真算，以及查表路径的成本优势。
func _scenario_e() -> void:
	var radar_def = ModuleDefs.get_module(&"core:r1_radar")
	var player = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.PLAYER},
		{"def": radar_def, "faction": Types.Faction.PLAYER},
	])
	player.global_position = Vector2.ZERO
	var perc = PerceptionScript.new()
	perc.nature = _bake.nature
	var eye: Vector2 = player.global_transform * player.center_of_mass
	var ring = PerceptionScript.RingCache.new()
	var res: Dictionary = perc.rings(eye, 1500.0, Vector2.RIGHT, 0.2, 1.5, 34.0)
	ring.feed(eye, 1500.0, res["dirs"], res["spans"])
	vision_ring = ring  # AssemblyBody.sim.get("vision_ring") 读到它

	var origin: Vector2 = player.global_transform * player.center_of_mass

	# E1 开阔地目标：查表 = 畅通，与真算同判
	var open_enemy = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.HOSTILE}])
	open_enemy.global_position = Vector2(250, -100)
	await get_tree().physics_frame
	var eh: float = TerrainRulesScript.chassis_eye(player.chassis)
	var th: float = TerrainRulesScript.chassis_eye(open_enemy.chassis)
	var tp1: Vector2 = open_enemy.global_transform * open_enemy.center_of_mass
	var true_blocked_open: bool = not VisibilityScript.los_ok(_bake.nature,
		origin, tp1, eh, th)
	_ok(ring.occlusion(origin, tp1) == 1 and not true_blocked_open,
		"E1 开阔地目标：查表畅通 = 真算畅通")

	# E2 山后目标（hill 层高 48，x∈[700,1000]；目标在山后平地 1150）：查表 = 被挡
	var hidden_enemy = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.HOSTILE}])
	hidden_enemy.global_position = Vector2(1150, 0)
	var tp2: Vector2 = hidden_enemy.global_transform * hidden_enemy.center_of_mass
	var true_blocked_hidden: bool = not VisibilityScript.los_ok(_bake.nature,
		origin, tp2, eh, th)
	_ok(ring.occlusion(origin, tp2) == 0 and true_blocked_hidden,
		"E2 山脊后目标：查表被挡 = 真算被挡")

	# E3 超程（3100 > 视野 1500 × 2）：回波直接失锁
	var far_enemy = _bake.spawn_component([
		{"def": DemoDefs.boarder_core(), "faction": Types.Faction.HOSTILE}])
	far_enemy.global_position = Vector2(3100, 0)
	await get_tree().physics_frame
	var e_far: Dictionary = player.echo_at(far_enemy, origin, 1.0)
	_ok(bool(e_far.get("lost", false)), "E3 超程 3100 > 视野×2：回波视同看不见")

	# E4 过期缓存：回落真算（verdict = -1 → 走 los_ok）
	ring.frame -= 100
	_ok(ring.occlusion(origin, open_enemy.global_position) == -1,
		"E4 缓存过期：初值不置信，回落单射线真算")
	ring.frame = Engine.get_physics_frames()  # 恢复

	# E5 成本：查表本身（RingCache.occlusion 纯二分+区间扫描）远便宜于 LOS 真算。
	# echo_at 总耗时里 RCS/侦听/误差圆是固定部分，噪声会淹没 LOS 差值，
	# 所以只断言查表本身的上限。
	var t_lookup := 0.0
	for i in 500:
		var t0 := Time.get_ticks_usec()
		ring.occlusion(origin, open_enemy.global_position)
		t_lookup += float(Time.get_ticks_usec() - t0)
	var ms_lookup := t_lookup / 500.0 / 1000.0
	print("[radar-perf] E5 查表 occlusion %.4f ms/次（LOS 真算 ≈ 0.07-0.10 ms/次）" % ms_lookup)
	_ok(ms_lookup < 0.02, "E5 查表 occlusion < 0.02 ms（实测 %.4f）" % ms_lookup)


func _rings_avg(perc, eye: Vector2, radius: float) -> float:
	var acc := 0.0
	var runs := 20
	for i in runs:
		var t0 := Time.get_ticks_usec()
		perc.rings(eye, radius, Vector2.RIGHT, 0.2, 1.5, 34.0)
		acc += float(Time.get_ticks_usec() - t0)
	return acc / float(runs) / 1000.0


func _finish() -> void:
	print("[radar-perf] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[radar-perf] PASS  %s" % what)
	else:
		_fail += 1
		print("[radar-perf] FAIL  %s" % what)
