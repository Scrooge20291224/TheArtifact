extends Node2D

## 【测试工装 · 不属于引擎】形状阻力探针（诊断用，不是回归测试）：
## 同一车体 + 同样 6 块首上装甲，长条 vs 宽排 vs 裸车体，满油门跑到稳态，
## 量极速 / 阻力读数 / 滑行减速度——回答"阻力效果明不明显、为什么"。
##
## 用法：godot --headless --path . res://tools/tests/drag_probe.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const LEVEL_FILE := "res://tools/tests/levels/a1_flat.json"
const LEVEL_ID := &"a1_flat"

const DRIVE_FRAMES := 240   # 4s 满油门（够到稳态，别撞到场地东墙）
const COAST_FRAMES := 60    # 1s 滑行


func _drive_all(sim, vehicles: Dictionary, throttle: float) -> void:
	# 测试车没有真玩家：直接写 input_frame 不生效（未绑核心的默认输入
	# 是零帧——无人兵器语义）。油门必须从绑定的槽位帧灌进去。
	for k in vehicles:
		var v = vehicles[k]
		if not is_instance_valid(v):
			continue
		var f := InputFrame.new()
		f.throttle = throttle
		var players = v.players
		if players != null:
			players.set_frame(int(v.get_meta(&"probe_slot", -1)), f)


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var dt := 1.0 / 60.0
	var hull = ModuleDefsScript.get_module(&"core:demo_hull")
	var glacis = ModuleDefsScript.get_module(&"core:glacis")

	# 三台车：裸车体 / 长条（6 块沿速度串起来）/ 宽排（6 块横向摊开）
	var builds := {"裸车体": [], "长条": [], "宽排": []}
	for i in 6:
		builds["长条"].append({"def": glacis, "xform": Transform2D(0.0, Vector2(44.0 + float(i) * 10.0, 0.0))})
		builds["宽排"].append({"def": glacis, "xform": Transform2D(0.0, Vector2(44.0, -65.0 + float(i) * 26.0))})
	var lanes := {"裸车体": -450.0, "长条": 0.0, "宽排": 450.0}
	var vehicles := {}
	for k in builds:
		var specs: Array = [{"def": hull, "faction": 1}]
		specs.append_array(builds[k])
		var v = sim.combat.bake.spawn_component(specs)
		v.global_position = Vector2(-1000.0, lanes[k])
		var core = v.controller_module if v.controller_module != null else v.modules[0]
		var slot: int = sim.players.claim_slot()
		sim.players.bind_core(core, slot)
		v.set_meta(&"probe_slot", slot)
		vehicles[k] = v

	for k in vehicles:
		var v = vehicles[k]
		print("[drag_probe] %s: mass=%.2f thrusters=%d pos=%s" % [
			k, v.mass, v._thrusters.size(), str(v.global_position)])

	_drive_all(sim, vehicles, 1.0)
	# 满油门跑到稳态
	var top := {}
	var top_damp := {}
	for i in DRIVE_FRAMES:
		await get_tree().physics_frame
		for k in vehicles:
			var v = vehicles[k]
			if is_instance_valid(v):
				v.step_physics(dt)
				var s: float = v.linear_velocity.length()
				if not top.has(k) or s > top[k]:
					top[k] = s
					top_damp[k] = v.linear_damp
	# 松油门滑行
	var coast0 := {}
	for k in vehicles:
		var v = vehicles[k]
		if is_instance_valid(v):
			coast0[k] = v.linear_velocity.length()
	_drive_all(sim, vehicles, 0.0)
	for i in COAST_FRAMES:
		await get_tree().physics_frame
		for k in vehicles:
			var v = vehicles[k]
			if is_instance_valid(v):
				v.step_physics(dt)

	print("[drag_probe] %-8s %8s %10s %12s %14s" % ["车型", "极速", "阻力读数", "阻力减速", "滑行减速"])
	for k in ["裸车体", "长条", "宽排"]:
		var v = vehicles[k]
		if not is_instance_valid(v):
			print("[drag_probe] %-8s 已析构" % k)
			continue
		var s: float = top[k]
		var damp: float = top_damp[k]
		var drag_decel: float = damp * s
		var coast_decel: float = (coast0[k] - v.linear_velocity.length()) / (float(COAST_FRAMES) * dt)
		print("[drag_probe] %-8s %8.0f %10.3f %12.0f %14.0f" % [k, s, damp, drag_decel, coast_decel])
	print("[drag_probe] 阻力读数 = 0.0011 × 投影宽/√面积 × 速度；载具不吃低速基底")
	ContentResolverScript.set_level_file("")
	await get_tree().process_frame
	get_tree().quit(0)
