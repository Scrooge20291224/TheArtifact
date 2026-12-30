extends Node2D

## 【探针 · 不属于引擎】主循环帧耗时分解：加载真实关卡（NPC 布场 + AI 全开），
## 按真实物理帧节奏推满 N 帧，把每帧的 GDScript 热路径拆开计时——
## controllers tick（NPC AI）/ step_physics（玩家车 vs NPC 车 vs 弹体分账）/
## 悬停命中查询 / EW 脉冲 / 帧间总耗时（差值 ≈ Godot 物理 + 引擎开销）。
## 用法：godot --headless --path . res://tools/tests/perf_frame_probe.tscn
##       （可选 user args: level=dock_demo frames=600 cars=4）

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const TypesScript = preload("res://engine/core/types.gd")
const VehiclesScript = preload("res://game/prefabs/vehicles.gd")

const LEVEL_DEFAULT := "dock_demo"
const FRAMES_DEFAULT := 600
const CARS_DEFAULT := 4
const ENEMY_IDS: Array = [&"scout", &"mbt", &"ifv", &"aa", &"spg", &"bulwark"]

var _acc := {}
var _n := 0


func _seg(key: String, us: int) -> void:
	_acc[key] = float(_acc.get(key, 0.0)) + float(us)


func _ready() -> void:
	var level := LEVEL_DEFAULT
	var frames := FRAMES_DEFAULT
	var n_cars := CARS_DEFAULT
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("level="):
			level = arg.substr(6)
		elif arg.begins_with("frames="):
			frames = int(arg.substr(7))
		elif arg.begins_with("cars="):
			n_cars = int(arg.substr(5))

	ContentResolverScript.set_level_file("res://tools/tests/levels/%s.json" % level)
	var sim = ArenaSimScript.new()
	add_child(sim)
	var t0 := Time.get_ticks_usec()
	sim.load_level(StringName(level))
	print("[fp] === %s === load_level %d ms（布场+烘焙）"
		% [level, (Time.get_ticks_usec() - t0) / 1000])

	# 玩家车（真实 prefab，模块最全的那辆）
	var prefab: Dictionary = VehiclesScript.get_prefab(&"player_demo", Types.Faction.PLAYER)
	if not prefab.is_empty():
		var veh = sim.bake.spawn_component(prefab["specs"])
		sim.assemblies.append(veh)
	# 敌车：玩家车开进场上，NPC AI 会自己发现并索敌
	for i in n_cars:
		var eid: StringName = ENEMY_IDS[i % ENEMY_IDS.size()]
		var ep: Dictionary = VehiclesScript.get_prefab(eid, Types.Faction.HOSTILE)
		if ep.is_empty():
			continue
		var ev = sim.bake.spawn_component(ep["specs"])
		ev.global_position += Vector2(300.0 + 200.0 * float(i), 120.0)
		sim.assemblies.append(ev)
	await get_tree().physics_frame
	print("[fp] 场上装配体 %d（含关卡自带 NPC/弹）· controllers %d"
		% [sim.assemblies.size(), sim.controllers.size()])

	# 预热 60 帧（AI 预热、物理体入睡等瞬态不计入统计）
	for i in 60:
		await get_tree().physics_frame
		_frame(sim, 1.0 / 60.0, false)

	# 计时段
	var walls := PackedFloat64Array()
	walls.resize(frames)
	var last_wall := Time.get_ticks_usec()
	for i in frames:
		await get_tree().physics_frame
		_frame(sim, 1.0 / 60.0, true)
		var now := Time.get_ticks_usec()
		walls[i] = float(now - last_wall)
		last_wall = now

	# 汇总：均值 + p95
	var sorted := walls.duplicate()
	sorted.sort()
	var p95: float = sorted[int(frames * 0.95)]
	var mean := 0.0
	for w in walls:
		mean += w
	mean /= float(frames)
	print("[fp] 帧间总耗时 均值 %.2f ms · p95 %.2f ms（含 Godot 物理/引擎，60fps 预算 16.7ms）"
		% [mean / 1000.0, p95 / 1000.0])
	var keys := _acc.keys()
	keys.sort()
	for k in keys:
		print("[fp]   %-22s %8.3f ms/帧" % [k, _acc[k] / float(frames) / 1000.0])
	# step_physics 内部分段（埋点：ARTIFACT_NET_DEBUG=1 启用，全场合计 µs）
	const AsmScript = preload("res://engine/sim/body/assembly.gd")
	if not AsmScript._prof.is_empty():
		print("[fp] step_physics 内部分段（全场合计 → ms/帧）：")
		var pkeys := AsmScript._prof.keys()
		pkeys.sort()
		for k in pkeys:
			print("[fp]   %-22s %8.3f ms/帧" % [k, float(AsmScript._prof[k]) / float(frames) / 1000.0])
	ContentResolverScript.set_level_file("")
	get_tree().quit(0)


## 一帧的热路径，与 arena_view._physics_process 同序。
func _frame(sim, delta: float, timing: bool) -> void:
	if not timing:
		# 预热帧也照推，只是不计账
		for c in sim.controllers:
			c.tick(delta)
		sim.assemblies = sim.assemblies.filter(func(a): return is_instance_valid(a))
		for a in sim.assemblies:
			a.step_physics(delta)
		sim.tick_ew_pulses(delta)
		return
	var t := Time.get_ticks_usec()
	for c in sim.controllers:
		c.tick(delta)
	_seg("a_controllers_tick", Time.get_ticks_usec() - t)
	t = Time.get_ticks_usec()
	sim.assemblies = sim.assemblies.filter(func(a): return is_instance_valid(a))
	var ball_us := 0
	var car_us := 0
	var n_ball := 0
	var n_car := 0
	for a in sim.assemblies:
		var t2 := Time.get_ticks_usec()
		a.step_physics(delta)
		var du := Time.get_ticks_usec() - t2
		if a.get("is_ballistic") == true:
			ball_us += du
			n_ball += 1
		else:
			car_us += du
			n_car += 1
	_seg("b_step_car(%d)" % n_car, car_us)
	_seg("c_step_ball(%d)" % n_ball, ball_us)
	t = Time.get_ticks_usec()
	sim.tick_ew_pulses(delta)
	_seg("d_ew_pulses", Time.get_ticks_usec() - t)
	# HUD 每帧的地形读数（_update_status 两次 height_at + 视图层若干）
	t = Time.get_ticks_usec()
	for a in sim.assemblies:
		if is_instance_valid(a) and a.get("is_ballistic") != true:
			break
	_seg("e_misc", Time.get_ticks_usec() - t)
	_n += 1
