extends "res://tools/tests/test_kit.gd"

## 【测试工装 · 不属于引擎】EW L3-1 拔河攻方乘子（§28.8 + 第 7 条裁决补充）。
##
## 验 link_quality_to（攻方无线通道质量，不要求 peer 配对）：
##   物理通道恒 1 · 近距满质量 · 半量程 ≈0.5 · 干扰压穿断链 ·
##   无发射端为 0 · 距离单调 · 自家干扰机反噬（不分敌我）·
##   自伤重于敌方远距干扰 · 靠近拉信号回复质量。
## arena_view 的乘子接线由 signal_duel_unit / ew_e6_springboard 回归兜底。
##
## 用法：godot --headless --path . res://tools/tests/ew_l3_duel_unit.tscn

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

const RANGE := 620.0


func _ready() -> void:
	_tag = "test"
	_t_physical()
	_t_near_full()
	_t_half_range()
	_t_jam_broken()
	_t_no_tx()
	_t_monotonic()
	_t_self_jam()
	_t_self_worse_than_foe()
	_t_close_in_recover()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _def(bank := 0) -> ModuleDef:
	var d: ModuleDef = ModuleDefScript.new()
	d.polygon = PackedVector2Array([Vector2(-26, -17), Vector2(26, -17),
		Vector2(26, 17), Vector2(-26, 17)])
	if bank > 0:
		var w := AbilitiesScript.Wireless.new()
		w.bank_size = bank
		w.wireless_range = RANGE
		d.abilities.append(w)
	return d


func _jam_def() -> ModuleDef:
	var d := _def()
	var j := AbilitiesScript.JamToggle.new()
	j.jam_power = 0.35
	d.abilities.append(j)
	return d


func _vehicle(pos: Vector2, defs: Array) -> AssemblyBody:
	var a: AssemblyBody = AssemblyScript.new()
	a.position = pos
	for i in defs.size():
		var m: ArtifactModule = ArtifactModuleScript.new(defs[i], i + 1)
		m.assembly = a
		m.local_xform = Transform2D(0.0, Vector2(float(i) * 60.0, 0.0))
		a.modules.append(m)
	return a


## D1 物理通道：目标就是攻方本体（焊着的被夺模块）→ 恒 1。
func _t_physical() -> void:
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	_check(a.link_quality_to(a) == 1.0, "D1 物理通道恒 1（不吃无线衰减）")

## D2 近距满质量：30px 通视 → quality≈1。
func _t_near_full() -> void:
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	var b := _vehicle(Vector2(30, 0), [_def()])
	var q: float = a.link_quality_to(b)
	_check(q > 0.95, "D2 近距满质量（got %.2f）" % q)

## D3 半量程：d = 无线量程一半 → falloff=0.5 → quality≈0.5。
func _t_half_range() -> void:
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	var b := _vehicle(Vector2(RANGE * 0.5, 0), [_def()])
	var q: float = a.link_quality_to(b)
	_check(absf(q - 0.5) < 0.03, "D3 半量程 quality≈0.5（got %.3f）" % q)

## D4 断链判据：干扰脉冲压穿 → quality < 0.05（§28.8 57-D4：干扰机 = 断路器）。
func _t_jam_broken() -> void:
	var sim: ArenaSim = ArenaSimScript.new()
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	a.sim = sim
	sim.assemblies.append(a)
	var b := _vehicle(Vector2(30, 0), [_def()])
	sim.ew_pulse(Vector2(10, 0), 10.0, SignalFieldScript.JAM_D0, 1.0)
	var q: float = a.link_quality_to(b)
	_check(q < SignalFieldScript.BROKEN_QUALITY,
		"D4 干扰压穿断链（got %.3f < %.2f）" % [q, SignalFieldScript.BROKEN_QUALITY])

## D5 没有活的发射端（无无线/黑客模块）→ 0：没有发射端就没有链路。
func _t_no_tx() -> void:
	var a := _vehicle(Vector2.ZERO, [_def()])
	var b := _vehicle(Vector2(30, 0), [_def()])
	_check(a.link_quality_to(b) == 0.0, "D5 无发射端 quality=0")

## D6 距离单调：同一台攻方，目标越远质量越低。
func _t_monotonic() -> void:
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	var near := _vehicle(Vector2(100, 0), [_def()])
	var far := _vehicle(Vector2(500, 0), [_def()])
	var q1: float = a.link_quality_to(near)
	var q2: float = a.link_quality_to(far)
	_check(q2 < q1, "D6 距离单调（%.3f @100 → %.3f @500）" % [q1, q2])

## D7 干扰不分敌我（2026-12-27 定稿）：攻方自己的干扰机也压自己的入侵链路。
## 攻 400px 外入侵，车载干扰机贴脸（模块间距 60px）→ 质量 > 0.3 被压到断链。
## 干扰场全局，基准与自噬分两个 sim 隔离计算。
func _t_self_jam() -> void:
	var b := _vehicle(Vector2(400, 0), [_def()])
	# 基准：干净攻方。
	var sim0: ArenaSim = ArenaSimScript.new()
	var clean := _vehicle(Vector2.ZERO, [_def(1)])
	clean.sim = sim0
	sim0.assemblies.append(clean)
	sim0.assemblies.append(b)
	var q_clean: float = clean.link_quality_to(b)
	# 自噬：攻方自己带干扰机。
	var sim1: ArenaSim = ArenaSimScript.new()
	var a := _vehicle(Vector2.ZERO, [_def(1), _jam_def()])
	a.sim = sim1
	sim1.assemblies.append(a)
	sim1.assemblies.append(b)
	var q_self: float = a.link_quality_to(b)
	_check(q_clean > 0.3, "D7a 无干扰基准 %.3f" % q_clean)
	_check(q_self < SignalFieldScript.BROKEN_QUALITY,
		"D7b 自家干扰机贴脸反噬压穿断链（got %.3f）" % q_self)

## D8 同功率下自伤重于敌方远距干扰：敌方干扰机在 400px 目标车上
## （衰减 falloff=0.5），自家干扰机永远贴脸（≈0.98）→ 自家压得更狠。
func _t_self_worse_than_foe() -> void:
	# 敌方干扰机：在 400px 目标车上。
	var sim0: ArenaSim = ArenaSimScript.new()
	var foe := _vehicle(Vector2(400, 0), [_def(), _jam_def()])
	foe.sim = sim0
	sim0.assemblies.append(foe)
	var a1 := _vehicle(Vector2.ZERO, [_def(1)])
	a1.sim = sim0
	sim0.assemblies.append(a1)
	var q_foe: float = a1.link_quality_to(foe)
	# 自家干扰机：同一攻位，目标干净。
	var sim1: ArenaSim = ArenaSimScript.new()
	var t2 := _vehicle(Vector2(400, 0), [_def()])
	t2.sim = sim1
	sim1.assemblies.append(t2)
	var a2 := _vehicle(Vector2.ZERO, [_def(1), _jam_def()])
	a2.sim = sim1
	sim1.assemblies.append(a2)
	var q_self: float = a2.link_quality_to(t2)
	_check(q_self < q_foe,
		"D8 自伤 %.3f 重于敌方远距干扰 %.3f" % [q_self, q_foe])

## D9 攻方对干扰的唯一反制是靠近（拉信号）或加大功率：同挂敌方干扰机，
## 攻方从 400px 靠到 100px，质量显著回升。
func _t_close_in_recover() -> void:
	var sim: ArenaSim = ArenaSimScript.new()
	var foe := _vehicle(Vector2(0, 0), [_def(), _jam_def()])
	foe.sim = sim
	sim.assemblies.append(foe)
	var a := _vehicle(Vector2(400, 0), [_def(1)])
	a.sim = sim
	sim.assemblies.append(a)
	var q_far: float = a.link_quality_to(foe)
	a.position = Vector2(100, 0)
	var q_near: float = a.link_quality_to(foe)
	_check(q_near > q_far + 0.15,
		"D9 靠近回复：%.3f @400 → %.3f @100" % [q_far, q_near])
