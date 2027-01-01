extends Node2D

## 【测试工装 · 不属于引擎】§29.28 执行器驱动探针（2027-01-01）。
##
## 用纯代码装配（不依赖出厂件）在真实关卡地形上验证执行器的发力语义：
##   1) 步行执行器（脉冲）推得动车，锯齿加速整体推进；
##   2) 步行+悬浮混装（同一模块两条 Thruster）：匀加速与脉冲在物理层自然
##      叠加——谷值叠加不归零，同时间跑得更远；
##   3) 底盘 flag 派生：混装配具取通行最差档（walker），与谁推力大无关。
##
## 用法：godot --headless --path . res://tools/tests/actuator_drive_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const LEVEL_FILE := "res://tools/tests/levels/fall_damage.json"
const LEVEL_ID := &"fall_damage"
const DT := 1.0 / 60.0
const RUN_FRAMES := 96  # 1.6 s ≈ 3 个步行周期

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[act] PASS  ", msg)
	else:
		_fail += 1
		print("[act] FAIL  ", msg)


## 步行核：一条 Thruster 能力 = 一个步行执行器（act_type=walker，脉冲内建）。
func _walker_core() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:act_walker"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 3200.0
	d.hp = 80.0
	d.is_core = true
	var act := AbilitiesScript.Thruster.new()
	act.act_type = &"walker"
	act.specs.append(ModuleDef.ThrusterSpec.new(Vector2(0, -8), Vector2.RIGHT, 2400.0,
		Types.Side.LEFT, false, ModuleDef.CH_FORWARD, 0.0, Types.Scope.ASSEMBLY))
	act.specs.append(ModuleDef.ThrusterSpec.new(Vector2(0, 8), Vector2.RIGHT, 2400.0,
		Types.Side.LEFT, false, ModuleDef.CH_FORWARD, 0.0, Types.Scope.ASSEMBLY))
	d.abilities.append(act)
	return d


## 混装核：同一模块两条 Thruster = 步行执行器 + 悬浮执行器（VTOL 风扇）。
## 悬浮走同一条 fwd 通道匀加速——与脉冲在物理层自然求和，没有组合特例。
func _mixed_core() -> ModuleDef:
	var d := _walker_core()
	d.id = &"test:act_mixed"
	var fan := AbilitiesScript.Thruster.new()
	fan.act_type = &"hover"
	fan.specs.append(ModuleDef.ThrusterSpec.new(Vector2(0, -12), Vector2.RIGHT, 800.0,
		Types.Side.LEFT, false, ModuleDef.CH_FORWARD, 0.0, Types.Scope.ASSEMBLY))
	fan.specs.append(ModuleDef.ThrusterSpec.new(Vector2(0, 12), Vector2.RIGHT, 800.0,
		Types.Side.LEFT, false, ModuleDef.CH_FORWARD, 0.0, Types.Scope.ASSEMBLY))
	d.abilities.append(fan)
	return d


func _spawn(sim, pos: Vector2, def: ModuleDef):
	var car = sim.bake.spawn_component([{"def": def}])
	car.global_position = pos
	sim.assemblies.append(car)
	var core = car.controller_module if car.controller_module != null else car.modules[0]
	var slot: int = sim.players.claim_slot()
	sim.players.bind_core(core, slot)
	car.set_meta(&"test_slot", slot)
	var f := InputFrame.new()
	f.throttle = 1.0
	sim.players.set_frame(slot, f)
	return car


func _drive(sim, car, frames: int) -> float:
	## 满油门推进 frames 帧，返回逐帧 Δv 的最小值（锯齿谷值深度）。
	## 采样窗口避开起步瞬态与关卡远处的斜坡/台缘碰撞——只看 6..40 帧
	## 的纯推进段。
	var dt := DT
	var min_dv := INF
	var last_v := 0.0
	for _f in frames:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if is_instance_valid(a):
				a.step_physics(dt)
		var v: float = car.linear_velocity.x if is_instance_valid(car) else 0.0
		if _f > 6 and _f < 40:
			min_dv = minf(min_dv, v - last_v)
		last_v = v
	return min_dv


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)

	# ---- 1) 纯步行：脉冲推得动车 ----
	var walker = _spawn(sim, Vector2(120.0, -60.0), _walker_core())
	var w_dv: float = await _drive(sim, walker, RUN_FRAMES)
	var wx: float = walker.global_position.x if is_instance_valid(walker) else 0.0
	_ok(wx > 60.0, "纯步行执行器满油门推进（x=%.0f）" % wx)
	_ok(is_instance_valid(walker) and String(walker.chassis) == "walker",
		"步行装配底盘 flag 派生 = walker")

	# ---- 2) 步行+悬浮混装：谷值叠加不归零，跑得更远 ----
	# 谷底净 Δv 允许被库仑摩擦压成小负数（那是摩擦在工作，不是推力归零）；
	# 判据是**相对口径**：悬浮风扇的恒定推力必须把谷底垫高一个可测的量
	# （+1600N ÷ 质量 2 ÷ 60 帧 ≈ +13 px/s²）。
	var mixed = _spawn(sim, Vector2(120.0, -140.0), _mixed_core())
	var m_dv: float = await _drive(sim, mixed, RUN_FRAMES)
	var mx: float = mixed.global_position.x if is_instance_valid(mixed) else 0.0
	_ok(mx > wx + 40.0, "混装（步行+悬浮风扇）同时间跑得更远（%.0f > %.0f + 40）" % [mx, wx])
	_ok(m_dv - w_dv > 10.0,
		"混装逐帧 Δv 谷值被匀加速垫高（%.1f vs 纯步行 %.1f，差值 > 10）" % [m_dv, w_dv])
	_ok(is_instance_valid(mixed) and String(mixed.chassis) == "walker",
		"混装配具底盘 flag 取通行最差档 walker（不因风扇变 hover）")

	print("[act] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
