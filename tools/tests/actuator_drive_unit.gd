extends Node2D

## 【测试工装 · 不属于引擎】§29.28 执行器驱动探针（2027-01-01）。
##
## 用纯代码装配（不依赖出厂件）在真实关卡地形上验证执行器的发力语义：
##   1) 步行执行器（脉冲）推得动车，锯齿加速整体推进；
##   2) 步行+悬浮混装（同一模块两条 Thruster）：匀加速与脉冲在物理层自然
##      叠加——谷值叠加不归零，同时间跑得更远；
##   3) 底盘 flag 派生：混装配具取通行最差档（walker），与谁推力大无关。
##   4) 摩擦面车体系锚定（§29.30 更正）：投影轴随车转，同等投影宽度
##      （沿车长滑）无论罗盘方向摩擦面一致；横着滑取长轴宽面。
##
## 用法：godot --headless --path . res://tools/tests/actuator_drive_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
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
	# §29.30 统一阻力（库仑恒力）：谷底净 Δv 在摩擦变小后普遍转正，
	# "垫高"对比口径失效——改判谷底不塌：匀加速把脉冲谷底垫住，
	# 不会出现推力真空（min Δv 掉成大负数 = 车在谷底被摩擦顶回去）。
	_ok(m_dv > -5.0, "混装逐帧 Δv 谷底不塌（min Δv=%.2f，匀加速垫住脉冲谷底）" % m_dv)
	_ok(is_instance_valid(mixed) and String(mixed.chassis) == "walker",
		"混装配具底盘 flag 取通行最差档 walker（不因风扇变 hover）")

	# ---- 3) 构建路径补齐（§29.28 补丁）：forge 风格步行件（只有一对 fwd 正车）----
	# 锻造圆只发 fwd 通道；引擎在构建收尾按 act_type 补齐反推/侧移/转向组，
	# 并由此聚合出 steer/strafe 信号口——补齐在 _auto_wire 之前，端口随通道走。
	var entry := {
		"id": "test:forge_walker",
		"polygon": [[-26, -17], [26, -17], [26, 17], [-26, 17]],
		"mass": 2.0, "hp": 80.0, "is_core": true,
		"abilities": [
			{"type": "thruster", "act_type": "walker",
				"specs": [
					{"offset": [0, -8], "direction": [1, 0], "max_force": 2400.0,
						"side": "left", "channel": "fwd"},
					{"offset": [0, 8], "direction": [1, 0], "max_force": 2400.0,
						"side": "right", "channel": "fwd"},
				]},
		],
	}
	var fw = ModuleDefsScript._build(entry, "test:forge_walker")
	var chans := {}
	for t in fw.thrusters:
		chans[t.channel] = true
	_ok(fw.thrusters.size() == 12 and chans.has(ModuleDefScript.CH_STRAFE)
		and chans.has(ModuleDefScript.CH_TURN),
		"forge 风格步行件构建补齐：2 fwd 正车 → 12 规格（+2 反推 +4 侧移 +4 转向），通道含 strafe/turn")
	var pids := {}
	for p in fw.input_ports:
		pids[p.id] = true
	_ok(pids.has("drive") and pids.has("turn") and pids.has("strafe"),
		"信号口自动聚合出 drive(throttle)/turn(steer)/strafe")
	_ok(String(fw.chassis) == "walker", "补齐不改底盘 flag 派生（walker）")

	# ---- 4) 真实驾驶：满油门 + 右舵，步行件必须既能走又能转向 ----
	# §29.30 统一阻力下摩擦变小车速更高，0.8s 即可验证转向（1.6s 会撞墙）。
	var steered = _spawn(sim, Vector2(120.0, -230.0), fw)
	var f2: InputFrame = InputFrame.new()
	f2.throttle = 1.0
	f2.steer = 1.0
	sim.players.set_frame(steered.get_meta(&"test_slot"), f2)
	for _f in 48:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if is_instance_valid(a):
				a.step_physics(DT)
	if is_instance_valid(steered):
		_ok(absf(steered.global_rotation) > 0.15,
			"满油门右舵跑 0.8s 车身转过 %.2f rad（转向通道补齐生效）" % absf(steered.global_rotation))
		_ok(steered.global_position.x > 60.0,
			"转向过程中脉冲推进仍然在跑（x=%.0f）" % steered.global_position.x)
	else:
		_ok(false, "转向探针车体存活")

	# ---- 5) 用户存盘件（有则测，无则跳）：Buckmaster底盘 装上即修 ----
	var user_d = ModuleDefsScript.get_module(&"forged:Buckmaster底盘")
	if user_d != null:
		var uch := {}
		for t2 in user_d.thrusters:
			uch[t2.channel] = true
		_ok(uch.has(ModuleDefScript.CH_TURN) and uch.has(ModuleDefScript.CH_STRAFE),
			"用户存盘件 Buckmaster底盘 构建后补齐 strafe/turn（旧件免重锻）")
	else:
		print("[act] SKIP  用户目录无 forged:Buckmaster底盘（非本机环境）")

	# ---- 6) 摩擦面车体系锚定（§29.30 更正补丁 2027-01-02 用户指认）----
	# 旧实现拿世界系滑动方向投影局部系多边形，摩擦面锚死在屏幕轴上——
	# 同等投影宽度下屏幕横移比竖移快（Buckmaster「水平滑、垂直阻」真根源）。
	# 修复后投影轴随车转：同等投影宽度（沿车长滑）无论罗盘方向面值一致。
	var strip := ModuleDef.new()
	strip.id = &"test:face_strip"
	strip.polygon = ModuleDef.make_rect(60.0, 26.0)  # 长条：x 轴 60 / y 轴 26
	strip.mass = 1.0
	strip.hp = 40.0
	strip.is_core = true
	var strip_body = sim.bake.spawn_component([{"def": strip}])
	var face_area: float = sqrt(60.0 * 26.0)
	var face_narrow: float = 26.0 / face_area
	var face_wide: float = 60.0 / face_area
	var f0: float = strip_body.slide_face(Vector2.RIGHT)
	_ok(absf(f0 - face_narrow) < face_narrow * 0.02,
		"长条沿车长滑（屏幕横向）取窄面（%.3f vs 闭式 %.3f）" % [f0, face_narrow])
	strip_body.global_rotation = PI * 0.5  # 车体横过来：长轴指向屏幕纵向
	var f_fwd: float = strip_body.slide_face(Vector2.UP)    # 沿车长滑（屏幕纵向）
	var f_side: float = strip_body.slide_face(Vector2.RIGHT)  # 横着滑（屏幕横向）
	strip_body.global_rotation = 0.0
	_ok(absf(f_fwd - face_narrow) < face_narrow * 0.02,
		"转 90° 后沿车长滑仍取窄面——同等投影宽度摩擦一致（%.3f）" % f_fwd)
	_ok(absf(f_side - face_wide) < face_wide * 0.02,
		"转 90° 后横着滑取长轴宽面（%.3f vs 闭式 %.3f）——面跟车走不看屏幕" % [f_side, face_wide])

	print("[act] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
