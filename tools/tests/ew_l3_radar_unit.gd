extends "res://tools/tests/test_kit.gd"

## 【测试工装 · 不属于引擎】EW L3 雷达接线（实现层级分析 L3-2）。
##
## 验三块（补充设计第 4/5/6/7 条 + 冻结版裁决①②）：
##   E 组 回波读数（AssemblyBody.echo_at）：距离单调、隐身 r 翻倍、
##        侦听路径（发射机藏不住）、失锁阈值、home-on-jam 数值涌现；
##   N 组 火控输出（Radar ability）：坐标噪声在误差圆内、同帧确定性、
##        失锁即解锁（第三种解锁条件）、噪声过大点不上锁。
##
## 不开物理：直接构造 AssemblyBody + ArtifactModule + ArenaSim，手调位置。
## 用法：godot --headless --path . res://tools/tests/ew_l3_radar_unit.tscn

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")


func _ready() -> void:
	_tag = "test"
	_t_echo_distance()
	_t_echo_stealth()
	_t_echo_listen()
	_t_lost_and_home_on_jam()
	await _t_noise_output()
	await _t_lost_unlock()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- 工装


## 一块 52×34 标准模块定义。active_signal 可选；composite = 隐身材质。
func _def(sig := 0.0, composite := false) -> ModuleDef:
	var d: ModuleDef = ModuleDefScript.new()
	d.polygon = PackedVector2Array([Vector2(-26, -17), Vector2(26, -17),
		Vector2(26, 17), Vector2(-26, 17)])
	d.material = &"composite" if composite else &"steel"
	var rd := AbilitiesScript.Radar.new()
	rd.active_signal = sig
	d.abilities.append(rd)
	return d


## 一台装配体：n 块标准模块排一排，站在 pos。
func _vehicle(pos: Vector2, defs: Array) -> AssemblyBody:
	var a: AssemblyBody = AssemblyScript.new()
	a.position = pos
	for i in defs.size():
		var m: ArtifactModule = ArtifactModuleScript.new(defs[i], i + 1)
		m.assembly = a
		m.local_xform = Transform2D(0.0, Vector2(float(i) * 60.0, 0.0))
		a.modules.append(m)
	return a


## 雷达端：一块带 jam_resist 的模块 + Radar ability 实例（直接驱动，不走装配）。
func _radar_rig(pos: Vector2) -> Dictionary:
	var a := _vehicle(pos, [_def()])
	var d := _def()
	var m: ArtifactModule = ArtifactModuleScript.new(d, 99)
	m.assembly = a
	a.modules.append(m)
	return {"body": a, "module": m, "ability": AbilitiesScript.Radar.new()}


# ---------------------------------------------------------------- E 组 · 回波读数

## E1/E2 标准车：310px 锚点 r=r_min；距离单调（越远 r 越大）。
func _t_echo_distance() -> void:
	var rig := _radar_rig(Vector2.ZERO)
	var body: AssemblyBody = rig["body"]
	var t := _vehicle(Vector2(310, 0), [_def(), _def()])
	var e1: Dictionary = body.echo_at(t, Vector2.ZERO, 0.0)
	_check(absf(float(e1["r"]) - SignalFieldScript.R_MIN) < 0.5
		and not bool(e1["lost"]),
		"E1 310px 标准车 r=r_min 未失锁（got %.1f）" % float(e1["r"]))
	t.position = Vector2(900, 0)
	var e2: Dictionary = body.echo_at(t, Vector2.ZERO, 0.0)
	_check(float(e2["r"]) > float(e1["r"]) and not bool(e2["lost"]),
		"E2 距离单调：r(900)=%.0f > r(310)=%.0f" % [float(e2["r"]), float(e1["r"])])

## E3 隐身车：composite 整车 → rcs 减半 → 误差圆翻倍（同方位对照）。
func _t_echo_stealth() -> void:
	var body: AssemblyBody = _radar_rig(Vector2.ZERO)["body"]
	var steel := _vehicle(Vector2(900, 0), [_def(), _def()])
	var comp := _vehicle(Vector2(900, 0), [_def(0.0, true), _def(0.0, true)])
	var r_s: float = body.echo_at(steel, Vector2.ZERO, 0.0)["r"]
	var r_c: float = body.echo_at(comp, Vector2.ZERO, 0.0)["r"]
	_check(absf(r_c - r_s * 2.0) < r_s * 0.25 and r_c < 800.0,
		"E3 隐身车误差圆翻倍（钢 %.0f → 复合 %.0f）" % [r_s, r_c])

## E4 侦听路径：目标带开机雷达（active_signal>0）→ E_eff 更大 → r 更小
## （发射机藏不住，第 6 条；等面积模块对照，排除体积系数干扰）。
func _t_echo_listen() -> void:
	var body: AssemblyBody = _radar_rig(Vector2.ZERO)["body"]
	var silent := _vehicle(Vector2(2000, 0), [_def(), _def()])
	var loud := _vehicle(Vector2(2000, 0),
		[_def(), _def(SignalFieldScript.RADAR_TX)])
	var r0: float = body.echo_at(silent, Vector2.ZERO, 0.0)["r"]
	var r1: float = body.echo_at(loud, Vector2.ZERO, 0.0)["r"]
	_check(r1 < r0 * 0.8,
		"E4 发射目标更容易被看清（静默 %.0f → 发射 %.0f）" % [r0, r1])

## E5 失锁阈值 + home-on-jam（第 5/7 条）：
##   远处静默目标被近距干扰压到失锁（r 触顶）；
##   同距离的干扰机自己反而 r≈r_min——它是全场最强发射源，数值涌现无特例。
func _t_lost_and_home_on_jam() -> void:
	var sim: ArenaSim = ArenaSimScript.new()
	var body: AssemblyBody = _radar_rig(Vector2.ZERO)["body"]
	body.sim = sim
	sim.assemblies.append(body)
	var target := _vehicle(Vector2(3600, 0), [_def(), _def()])
	var jam_car := _vehicle(Vector2(150, 0), [_def(0.0), _def(192200.0)])
	var jd := ModuleDefScript.new()
	jd.polygon = PackedVector2Array([Vector2(-16, -13), Vector2(16, -13),
		Vector2(16, 13), Vector2(-16, 13)])
	var jd_ab := AbilitiesScript.JamToggle.new()
	jd_ab.jam_power = 0.35
	jd.abilities.append(jd_ab)
	var jm: ArtifactModule = ArtifactModuleScript.new(jd, 1)
	jm.assembly = jam_car
	jam_car.modules.append(jm)
	sim.assemblies.append(jam_car)
	var e_t: Dictionary = body.echo_at(target, Vector2.ZERO, 0.0)
	_check(bool(e_t["lost"]),
		"E5a 干扰压制：远处静默目标失锁（r=%.0f 触顶）" % float(e_t["r"]))
	var e_j: Dictionary = body.echo_at(jam_car, Vector2.ZERO, 0.0)
	_check(not bool(e_j["lost"]) and float(e_j["r"]) < float(e_t["r"]),
		"E5b home-on-jam：干扰源可见且更准（r=%.0f < %.0f）"
			% [float(e_j["r"]), float(e_t["r"])])
	_check(float(e_j["r"]) <= SignalFieldScript.R_MIN + 0.5,
		"E5c 锁干扰源 r=r_min（强信号涌现，got %.1f）" % float(e_j["r"]))


# ---------------------------------------------------------------- N 组 · 火控输出

## N1/N2/N3 输出点噪声：偏移在误差圆内；同帧恒同值；跨帧不同。
func _t_noise_output() -> void:
	var rig := _radar_rig(Vector2.ZERO)
	var body: AssemblyBody = rig["body"]
	var m: ArtifactModule = rig["module"]
	var radar: AbilitiesScript.Radar = rig["ability"]
	var t := _vehicle(Vector2(900, 0), [_def(), _def()])
	radar._set_lock(m, t.modules[0])
	var p_true: Vector2 = t.module_world_position(t.modules[0])
	var e: Dictionary = body.echo_at(t, Vector2.ZERO, 0.0)
	var r: float = float(e["r"])
	var p1: Vector2 = radar.output_point(body, m, &"target")
	var p2: Vector2 = radar.output_point(body, m, &"target")
	_check((p1 - p_true).length() <= r + 1e-4,
		"N1 输出偏移在误差圆内（r=%.0f off=%.1f）" % [r, (p1 - p_true).length()])
	_check(p1 == p2, "N2 同帧两次调用同值（确定性）")
	await get_tree().physics_frame
	await get_tree().physics_frame
	var p3: Vector2 = radar.output_point(body, m, &"target")
	_check(p3 != p1, "N3 跨帧噪声变化（%s vs %s）" % [p1, p3])

## N4/N5 第三种解锁条件：噪声过大 → 当帧解锁、点不上锁。
func _t_lost_unlock() -> void:
	var sim: ArenaSim = ArenaSimScript.new()
	var rig := _radar_rig(Vector2.ZERO)
	var body: AssemblyBody = rig["body"]
	var m: ArtifactModule = rig["module"]
	var radar: AbilitiesScript.Radar = rig["ability"]
	body.sim = sim
	sim.assemblies.append(body)
	var far := _vehicle(Vector2(3600, 0), [_def(), _def()])
	var jam_car := _vehicle(Vector2(150, 0), [_def(0.0), _def(192200.0)])
	var jd := ModuleDefScript.new()
	jd.polygon = PackedVector2Array([Vector2(-16, -13), Vector2(16, -13),
		Vector2(16, 13), Vector2(-16, 13)])
	var jd_ab := AbilitiesScript.JamToggle.new()
	jd_ab.jam_power = 0.35
	jd.abilities.append(jd_ab)
	var jm: ArtifactModule = ArtifactModuleScript.new(jd, 1)
	jm.assembly = jam_car
	jam_car.modules.append(jm)
	sim.assemblies.append(jam_car)
	radar._set_lock(m, far.modules[0])
	var v: float = radar.output_value(body, m, radar.fire_port)
	_check(v == 0.0 and radar.locked_of(m) == null,
		"N4 失锁当帧解锁：fire=0 锁已清（got %.1f）" % v)
	radar.on_click(body, m, far.modules[0])
	_check(radar.locked_of(m) == null, "N5 噪声过大点不上锁")
	# 对照：近距离目标点得上、锁得住。
	radar.on_click(body, m, jam_car.modules[0])
	_check(radar.locked_of(m) == jam_car.modules[0],
		"N5 对照：强信号源点得上锁")
