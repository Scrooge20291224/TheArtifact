extends Node2D

## 【测试工装 · 不属于引擎】模块开关的结构闸（DESIGN §25.18，用户 2026-12-19 定）。
##
## 规则：开关不是纯手动状态——**逻辑链路的根必须是活核**（并查集口径的根指针，不看导电）。
## 根是核 = 有人在控制和操作，整台车才算"成车"，模块全部自动开启；
## 根不是核（散件、刚拆下来的件、没配对的无核无人机）= 一律关闭，输入读 0。
## 游离件对接成车后根变成核 → 自动变开，不需要谁去清状态。
## 玩家显式关掉的（`halted_modules`）仍保持关闭。
##
## 用法：godot --headless --path . res://tools/tests/module_switch_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const Abilities = preload("res://engine/sim/body/abilities.gd")

var _pass := 0
var _fail := 0
var _bake = null


func _ready() -> void:
	print("[test] 模块开关 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var bus = EventBusScript.new()
	var life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)

	_t_loose()
	_t_car()
	_t_manual_halt()
	await _t_wireless()
	_t_wreck_core()
	_t_free_body_inert()
	_t_always_on_halt()
	_t_jam_fuel()
	_t_jam_starve()
	_t_halt_conducts()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## ① 游离件：根不是核 → 关，输入真的读 0。
func _t_loose() -> void:
	var solo = _spawn([{"def": _thruster()}])
	var m = solo.modules[0]
	_ok(not solo.module_enabled(m), "散件（根不是核）默认关闭")
	solo._raw_frame = _frame(1.0)
	_ok(is_zero_approx(float(solo.module_axes(m)["throttle"])),
		"关着的模块输入读 0（原始油门 1.0 也不动）")
	solo.free()


## ② 成车：核就是根 → 全部自动开启。
func _t_car() -> void:
	var car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": _thruster(), "xform": Transform2D(0.0, Vector2(32.0, 0.0))},
	])
	var m = car.modules[1]
	_ok(car.module_enabled(car.modules[0]), "核自己（根 = 自己）是开的")
	_ok(car.module_enabled(m), "接在核上的模块跟着根算：开的")
	car._raw_frame = _frame(1.0)
	_ok(absf(float(car.module_axes(m)["throttle"]) - 1.0) < 0.001,
		"成车后输入通了（油门 1.0）")
	car.free()


## ③ 玩家显式关掉仍然有效（结构开着也听 0），清掉就恢复。
func _t_manual_halt() -> void:
	var car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": _thruster(), "xform": Transform2D(0.0, Vector2(32.0, 0.0))},
	])
	var m = car.modules[1]
	car.set_module_halted(int(m.uid), true)
	_ok(not car.module_enabled(m), "玩家关掉的模块：结构开着也算关")
	car._raw_frame = _frame(1.0)
	_ok(is_zero_approx(float(car.module_axes(m)["throttle"])), "手动关掉后输入读 0")
	car.set_module_halted(int(m.uid), false)
	_ok(car.module_enabled(m), "清掉手动开关后恢复（结构闸本来就是开的）")
	car.free()


## ④ 无核无人机：没配对 = 根是无线模块（不是核）→ 关；配上带核的遥控端 = 根跨体到核 → 自动全开。
func _t_wireless() -> void:
	var drone = _spawn([
		{"def": DemoDefs.wireless(1), "xform": Transform2D.IDENTITY},
		{"def": _thruster(), "xform": Transform2D(0.0, Vector2(27.0, 0.0))},
	])
	var leader = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": DemoDefs.wireless(1), "xform": Transform2D(0.0, Vector2(0.0, 27.0))},
	])
	drone.global_position = Vector2(120.0, 0.0)
	await get_tree().physics_frame
	var dm = drone.modules[1]
	_ok(not drone.module_enabled(dm), "没配对的无核无人机：根是无线模块 → 关闭")
	_ok(leader.pair_wireless(drone.wireless_module()), "配对成功（无线 → 无线）")
	_ok(drone.module_enabled(dm), "配对后根跨到遥控端核心：自动全部开启")
	drone.unpair_wireless()
	_ok(not drone.module_enabled(dm), "断链后根又回到无线模块：重新关闭")
	drone.free()
	leader.free()


## ⑤ 核被打残：结构还在，但根不再是活核 → 整台关闭。
func _t_wreck_core() -> void:
	var car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": _thruster(), "xform": Transform2D(0.0, Vector2(32.0, 0.0))},
	])
	var core = car.modules[0]
	var m = car.modules[1]
	core.state = Types.State.WRECK
	_ok(not car.module_enabled(m), "核成残骸：根不是活核 → 关闭")
	_ok(not car.module_enabled(core), "残骸核自己也不算开")
	car.free()


## ⑥ 游离体的**能力链**也不跑：近防塔 / 雷达 / 伺服这些不读输入、靠自己 tick 的部件，
## 必须和输入闸一起停（用户口径：任意游离体、包括装了车尾近防塔的，未配对不工作）。
func _t_free_body_inert() -> void:
	var loose = _spawn([{"def": ModuleDefsScript.get_module(&"core:w1_cannon")}])
	var m = loose.modules[0]
	loose.step_physics(0.05)
	_ok(m.get_state(&"fire_cd", null) == null,
		"游离体的炮能力不 tick（近防塔同理：自己扫、自己打的那条路也停）")
	loose.free()
	var car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": ModuleDefsScript.get_module(&"core:w1_cannon"), "xform": Transform2D(0.0, Vector2(37.0, 0.0))},
	])
	var gm = car.modules[1]
	car.step_physics(0.05)
	_ok(gm.get_state(&"fire_cd", null) != null, "接上核（成车）后能力照常 tick")
	car.free()


## ⑦ 无输入口的常开件（干扰机）也能关（2026-12-27 用户口径）：
## 开关从「输入口读 0」升格为「整块停摆」——is_active 总闸。
func _t_always_on_halt() -> void:
	var car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": _jammer(), "xform": Transform2D(0.0, Vector2(32.0, 0.0))},
	])
	var j = car.modules[1]
	_ok(j.is_active(), "常开干扰机默认在工作（无输入口也开着）")
	car.set_module_halted(int(j.uid), true)
	_ok(not car.module_enabled(j), "面板口径：关掉后 module_enabled=false")
	_ok(not j.is_active(), "关掉后整块停摆（is_active=false）")
	_ok(is_zero_approx(car.jam_load()), "停摆的干扰机不再产生燃料负载")
	car.set_module_halted(int(j.uid), false)
	_ok(j.is_active() and absf(car.jam_load() - 0.35) < 0.001,
		"重新打开恢复工作与负载")
	car.free()


## ⑧ 干扰机烧油（§28.4 jam_load 落地）：推进不出力也按 jam 负载扣油；
## 关掉干扰机 = 不再烧。
func _t_jam_fuel() -> void:
	var car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": _tank(), "xform": Transform2D(0.0, Vector2(32.0, 0.0))},
		{"def": _jammer(), "xform": Transform2D(0.0, Vector2(64.0, 0.0))},
	])
	var tank = car.modules[1]
	var j = car.modules[2]
	var f0: float = tank.fuel
	car._burn_fuel(1.0)
	var want: float = 0.25 * 0.35 + 0.45 * 0.35 * 0.35
	_ok(absf((f0 - tank.fuel) - want) < 0.005,
		"常开干扰机按 jam 负载烧油（%.3f 秒油/秒）" % (f0 - tank.fuel))
	car.set_module_halted(int(j.uid), true)
	var f1: float = tank.fuel
	car._burn_fuel(1.0)
	_ok(is_zero_approx(f1 - tank.fuel), "关掉干扰机后不再烧油")
	car.free()


## ⑨ 断油停扰（§28.4）：干扰机宿主油箱见底 = 噪声一起消失（按宿主油箱算）。
func _t_jam_starve() -> void:
	var sim = ArenaSimScript.new()
	var rx = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
	])
	var jam_car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": _tank(), "xform": Transform2D(0.0, Vector2(32.0, 0.0))},
		{"def": _jammer(), "xform": Transform2D(0.0, Vector2(64.0, 0.0))},
	])
	rx.sim = sim
	sim.assemblies.append(rx)
	jam_car.sim = sim
	sim.assemblies.append(jam_car)
	var n0: float = rx._jam_at(Vector2.ZERO, 0.0, 0.0)
	_ok(n0 > 0.0, "干扰机宿主有油：有噪声（%.3f）" % n0)
	jam_car.modules[1].fuel = 0.0
	var n1: float = rx._jam_at(Vector2.ZERO, 0.0, 0.0)
	_ok(is_zero_approx(n1), "宿主断油：干扰静默")
	rx.free()
	jam_car.free()


## ⑩ 停摆仍导电（§16.2 × §25.18 交叉回归，2026-12-27 conducts 修复）：
## 串行链 核→干扰机→无线，关掉中段干扰机——它停摆（不出力）但逻辑树
## 不能被玩家的开关拦断：下游无线模块的写入者必须仍是核。
## 没有这条，串行 Fulton 关干扰机后黑客失根，被夺来的模块全部变「无写入者」。
func _t_halt_conducts() -> void:
	var car = _spawn([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY},
		{"def": _jammer(), "xform": Transform2D(0.0, Vector2(32.0, 0.0))},
		{"def": DemoDefs.wireless(1), "xform": Transform2D(0.0, Vector2(64.0, 0.0))},
	])
	var core = car.modules[0]
	var j = car.modules[1]
	var wl = car.modules[2]
	_bake.link(core, j)
	_bake.link(j, wl)
	_ok(car.owner_root(wl) == core, "串行链成立：无线的写入者 = 核")
	car.set_module_halted(int(j.uid), true)
	_ok(not j.is_active(), "中段干扰机关掉：停摆（is_active=false）")
	_ok(car.conducts(core, j) and car.conducts(j, wl),
		"停摆仍导电：两段逻辑边都通（§25.18 定稿）")
	_ok(car.owner_root(wl) == core, "关掉中段件后无线的写入者仍是核（不失根）")
	_ok(car.owner_root(j) == core, "中段件自己的写入者也还在")
	car.set_module_halted(int(j.uid), false)
	_ok(j.is_active() and car.owner_root(wl) == core, "重新打开恢复工作，归属不受影响")
	car.free()


# ---------------------------------------------------------------- 工装

## 一块非核心、带油门口的推进件（单块摆放时推力线过质心，布局合法）。
func _thruster() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:sw_thruster"
	d.polygon = ModuleDef.make_rect(30.0, 30.0)
	d.mass = 0.5
	d.hp = 20.0
	d.add_input_port(&"drive", &"throttle")
	d.add_channel_thruster(Vector2.ZERO, Vector2.RIGHT, 500.0, ModuleDef.CH_FORWARD)
	return d


## 无输入口的常开件：干扰机样板（§28.4，jam_power 常开、烧油）。
func _jammer() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:sw_jammer"
	d.polygon = ModuleDef.make_rect(30.0, 30.0)
	d.mass = 0.5
	d.hp = 20.0
	var jam := Abilities.JamToggle.new()
	jam.jam_power = 0.35
	d.abilities.append(jam)
	return d


## 油箱（DESIGN §17）：fuel_liters 记容量（升）。
func _tank() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:sw_tank"
	d.polygon = ModuleDef.make_rect(30.0, 30.0)
	d.mass = 0.5
	d.hp = 20.0
	var fuel := Abilities.Fuel.new()
	fuel.fuel_liters = 90.0
	d.abilities.append(fuel)
	return d


func _spawn(specs: Array):
	return _bake.spawn_component(specs)


func _frame(throttle: float) -> InputFrame:
	var f := InputFrame.new()
	f.throttle = throttle
	return f


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
