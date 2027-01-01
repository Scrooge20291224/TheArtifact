extends "res://tools/tests/test_kit.gd"

## 【测试工装 · 不属于引擎】EW L2 装配体层（TESTPLAN 阶段 57-D）。
##
## 验三块（补充设计冻结版 + 实现层级分析 L2）：
##   R 组 链路读数写入：无链路零读数、近距满质量、半量程 ≈125ms、
##        断链（干扰压穿）-1、0.25s 节流；
##   C 组 隐身涂料：构造即检、破防失效、全有全无整车判定（材料/涂料二选一）；
##   S 组 RCS 缓存：装配体未变不重烘、bake 置脏、平板正对 RCS≈1、隐身减半。
##
## 不开物理：直接构造 AssemblyBody + ArtifactModule，手调位置，调内部函数。
## 用法：godot --headless --path . res://tools/tests/ew_l2_assembly_unit.tscn

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const SignalFieldScript = preload("res://engine/sim/rules/signal_field.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

const RANGE := 620.0            # 无线量程（d0 = 310）
const DT := 1.0 / 60.0


func _ready() -> void:
	_tag = "test"
	_t_link_off()
	_t_link_near()
	_t_link_half_range()
	_t_link_jam_broken()
	_t_link_throttle()
	_t_coating()
	_t_stealth_all_or_nothing()
	_t_rcs_cache()
	_t_rcs_value()
	_t_rcs_floor()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- 工装

## 一块模块定义（无线 / 核心 / 干扰机按需开）。
func _def(bank := 0, core := false, jam := 0.0) -> ModuleDef:
	var d: ModuleDef = ModuleDefScript.new()
	d.polygon = PackedVector2Array([Vector2(-26, -17), Vector2(26, -17),
		Vector2(26, 17), Vector2(-26, 17)])
	d.is_core = core
	if bank > 0:
		var w := AbilitiesScript.Wireless.new()
		w.bank_size = bank
		w.wireless_range = RANGE
		d.abilities.append(w)
	if jam > 0.0:
		var j := AbilitiesScript.JamToggle.new()
		j.jam_power = jam
		d.abilities.append(j)
	return d


## 一台装配体：模块推进去 + 站在 pos。不 bake（链路/RCS 只读模块表与变换）。
func _vehicle(pos: Vector2, defs: Array) -> AssemblyBody:
	var a: AssemblyBody = AssemblyScript.new()
	a.position = pos
	var i := 0
	for d in defs:
		var m: ArtifactModule = ArtifactModuleScript.new(d, i + 1)
		m.assembly = a
		m.local_xform = Transform2D(0.0, Vector2(float(i) * 60.0, 0.0))
		a.modules.append(m)
		i += 1
	return a


## 配对两台车的无线模块（对齐 pair_wireless 的最小语义：双向 peer）。
func _pair(a: AssemblyBody, b: AssemblyBody) -> void:
	var wa = a.modules[0]
	var wb = b.modules[0]
	wa.set_state(&"peer", wb)
	wb.set_state(&"peer", wa)
	a._link_t = AssemblyScript.LINK_REFRESH
	b._link_t = AssemblyScript.LINK_REFRESH


## 推进链路刷新：delta 累计到节流点才真的算。
func _tick(a: AssemblyBody, delta: float) -> void:
	a._refresh_wireless_links(delta)


# ---------------------------------------------------------------- R 组 · 链路读数

## R1 不走无线：quality=0、latency=0（本地端没有这条链路）。
func _t_link_off() -> void:
	var a := _vehicle(Vector2.ZERO, [_def()])
	_tick(a, 1.0)
	_check(a.link_quality == 0.0 and a.uplink_latency == 0.0,
		"R1 无链路：quality=0 latency=0（got %.2f/%.1f）" % [a.link_quality, a.uplink_latency])

## R2 近距满质量：同点配对、通视 → quality≈1、latency≈0。
func _t_link_near() -> void:
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	var b := _vehicle(Vector2(30, 0), [_def(1, true)])
	_pair(a, b)
	_tick(a, 1.0)
	_check(a.link_quality > 0.95, "R2 近距满质量（got %.2f）" % a.link_quality)
	_check(a.uplink_latency < 5.0, "R2 同点延迟≈0（got %.1f ms）" % a.uplink_latency)

## R3 半量程：d = limit/2 → falloff=0.5 → quality≈0.5 → latency≈125ms（§28.3 手感）。
func _t_link_half_range() -> void:
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	var b := _vehicle(Vector2(RANGE * 0.5, 0), [_def(1, true)])
	_pair(a, b)
	_tick(a, 1.0)
	_check(absf(a.link_quality - 0.5) < 0.02,
		"R3 半量程 quality≈0.5（got %.3f）" % a.link_quality)
	_check(absf(a.uplink_latency - 125.0) < 4.0,
		"R3 半量程延迟≈125ms（got %.1f）" % a.uplink_latency)

## R4 断链：干扰脉冲把 quality 压穿 0.05 → latency=-1（§28.3 断链口径）。
func _t_link_jam_broken() -> void:
	var sim: ArenaSim = ArenaSimScript.new()
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	a.sim = sim
	sim.assemblies.append(a)
	var b := _vehicle(Vector2(30, 0), [_def(1, true)])
	_pair(a, b)
	# 车边上一颗超强 EMP 脉冲：干扰总量远超信号强度。
	sim.ew_pulse(Vector2(10, 0), 10.0, SignalFieldScript.JAM_D0, 1.0)
	_tick(a, 1.0)
	_check(a.link_quality < 0.05, "R4 干扰压穿 quality<0.05（got %.3f）" % a.link_quality)
	_check(a.uplink_latency == -1.0, "R4 断链 latency=-1（got %.1f）" % a.uplink_latency)
	# 脉冲衰减到消失后链路恢复。
	sim.tick_ew_pulses(2.0)
	_tick(a, 1.0)
	_check(a.uplink_latency >= 0.0, "R4 脉冲消失后链路恢复（got %.1f）" % a.uplink_latency)

## R5 节流：0.25s 内重算不发生——挪远车再推一小步，读数还是旧值。
func _t_link_throttle() -> void:
	var a := _vehicle(Vector2.ZERO, [_def(1)])
	var b := _vehicle(Vector2(30, 0), [_def(1, true)])
	_pair(a, b)
	_tick(a, 1.0)
	var q1 := a.link_quality
	# 挪到量程边缘，只推 0.1s（< 0.25s 节流窗）→ 读数不变。
	b.position = Vector2(RANGE * 0.98, 0)
	_tick(a, 0.1)
	_check(a.link_quality == q1,
		"R5 节流窗内读数不变（%.3f == %.3f）" % [a.link_quality, q1])
	# 推满 0.25s → 立即重算，半功率点外衰减可见。
	_tick(a, AssemblyScript.LINK_REFRESH)
	_check(a.link_quality < q1 - 0.3,
		"R5 节流到期重算（%.3f < %.3f）" % [a.link_quality, q1])


# ---------------------------------------------------------------- C 组 · 隐身涂料

## C1 构造即检：满血涂得上、残血（≤90%）涂不上。
func _t_coating() -> void:
	var a := _vehicle(Vector2.ZERO, [_def()])
	var m = a.modules[0]
	_check(m.apply_coating(), "C1 满血模块涂得上")
	_check(m.is_coated(), "C1 满血涂料有效")
	m.hp = m.hp_max * 0.5
	_check(not m.apply_coating(), "C1 残血（50%）构造即检涂不上")
	var m2 = a.modules[0]
	m2.hp = m2.hp_max * 0.9
	_check(not m2.apply_coating(), "C1 恰 90% 不算有效（>90% 才算）")

## C2 破防失效 + 全有全无：一块破防整车现原形；材料/涂料混装不成立。
func _t_stealth_all_or_nothing() -> void:
	# 涂料路径：全涂 → 隐身；一块破防 → 整车回 1。
	var a := _vehicle(Vector2.ZERO, [_def(), _def()])
	for m in a.modules:
		m.apply_coating()
	_check(a.stealthed(), "C2 全车有效涂料 → 隐身")
	a.modules[1].hp = a.modules[1].hp_max * 0.85
	_check(not a.stealthed(), "C2 一块破防（85%）→ 整车现原形（全有全无）")
	# 材料路径：全车 composite → 隐身（受伤不失效）。
	var d := _def()
	d.material = &"composite"
	var b := _vehicle(Vector2.ZERO, [d, _def()])
	(b.modules[0].def as ModuleDef).material = &"composite"
	_check(not b.stealthed(), "C2 部分模块 composite → 不隐身（全有全无）")
	(b.modules[1].def as ModuleDef).material = &"composite"
	_check(b.stealthed(), "C2 全车 composite → 隐身")
	# 材料满血受伤不失效（第 9 条：复合材料受伤不掉隐身）。
	b.modules[0].hp = b.modules[0].hp_max * 0.3
	_check(b.stealthed(), "C2 composite 受伤不失效（材料路径无血量条件）")


# ---------------------------------------------------------------- S 组 · RCS 缓存

## S1 缓存：未变不重烘（查询两次 1 次烘焙）；置脏后重烘。
func _t_rcs_cache() -> void:
	var a := _vehicle(Vector2.ZERO, [_def()])
	var c1 := a.rcs_curve()
	_check(c1.size() == 72, "S1 曲线 72 方位（got %d）" % c1.size())
	var b1 := a.rcs_bakes
	a.rcs_curve()
	_check(a.rcs_bakes == b1, "S1 装配体未变不重烘（bakes=%d）" % a.rcs_bakes)
	a._rcs_dirty = true   # bake() 置的就是这个位
	a.rcs_curve()
	_check(a.rcs_bakes == b1 + 1, "S1 置脏后重烘")

## S2 数值：单模块车体积系数 1.0；平板正对 shape≈1 → RCS≈1；隐身减半。
func _t_rcs_value() -> void:
	var a := _vehicle(Vector2.ZERO, [_def()])
	a.rcs_curve()
	_check(absf(SignalFieldScript.volume_coef(a._rcs_area) - 1.0) < 0.01,
		"S2 标准模块面积 → 体积系数 1.0（got %.3f）" % SignalFieldScript.volume_coef(a._rcs_area))
	# 面积 4 倍 → +2 档（0.5×log2(4)=1.0）。
	_check(absf(SignalFieldScript.volume_coef(a._rcs_area * 4.0) - 2.0) < 0.01,
		"S2 面积翻两番 → 体积系数 2.0（对数压缩）")
	var rcs_front: float = a.rcs_at(0.0)
	_check(rcs_front > 0.4 and rcs_front < 1.6,
		"S2 平板正对 RCS≈1（got %.2f）" % rcs_front)
	# 隐身（全车 composite）→ 减半（0.5 硬系数）。
	(a.modules[0].def as ModuleDef).material = &"composite"
	_check(absf(a.rcs_at(0.0) - rcs_front * 0.5) < 0.01,
		"S2 隐身 → RCS 减半（got %.2f vs %.2f×0.5）" % [a.rcs_at(0.0), rcs_front])


## S3 形状下限（2026-12-27 口述）：形状值不能为 0——零曲线也保底 SHAPE_MIN。
## 注入全 0 曲线（绕过扫描器），rcs_at 应 = 材料 × 体积 × SHAPE_MIN。
func _t_rcs_floor() -> void:
	var a := _vehicle(Vector2.ZERO, [_def()])
	a.rcs_curve()
	a._rcs_curve = PackedFloat32Array()
	a._rcs_curve.resize(72)   # 全 0：没有任何回波的「完美隐身外形」
	var rcs0: float = a.rcs_at(0.0)
	var want: float = SignalFieldScript.SHAPE_MIN * \
		SignalFieldScript.volume_coef(a._rcs_area)
	_check(absf(rcs0 - want) < 0.005,
		"S3 零曲线 → 形状保底 %.2f（RCS %.3f = 0.25×体积%.2f）"
			% [SignalFieldScript.SHAPE_MIN, rcs0, want / SignalFieldScript.SHAPE_MIN])
	_check(rcs0 > 0.0, "S3 RCS 永远大于 0（got %.4f）" % rcs0)


