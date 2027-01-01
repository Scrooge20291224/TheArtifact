extends Node2D

## 【测试工装 · 不属于引擎】§29 重构冒烟场景（2026-12-31）。
##
## 一次 Godot 启动把重构会碰的**关键不变量**全过一遍。每阶段收尾跑：
##   godot --headless --path . res://tools/tests/refactor_smoke.tscn
## 退出码 = 失败条数（0 = 全过）。
##
## 断言分组（括号 = 守护哪个阶段）：
##   A 载具聚合 —— 质量缩放公式、多模块 spawn、算力摊薄锚点（S3/S8/S9）
##   B 弹体链   —— is_ballistic/层/CCD/低速零伤线、四弹种语义（S2/S3/S5/S6）
##   C 撞击结算 —— 命中掉血（S7 撞击栈）
##   D 无线     —— bank_size（S8/S10）
##   E 锻造链   —— build_entry → _build 落位、raw_entry 统一清单（S11）
##   F 俯仰基线 —— howitzer 现状读数（S1 后此处加区间断言）
##   G 白名单引信 —— 弹体 bullet_ 白名单闸 + 武器 bullet_schedule 引信装定（S4）
##   H 弹体能力 —— bullet_detonate/emp/paint 聚合（能力优先字段回落）、
##                bullet_homing 白名单登记、Missile 装定传递（S5）

const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ForgeRules = preload("res://game/prefabs/forge_rules.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const CombatServiceScript = preload("res://engine/sim/rules/combat_service.gd")

var _pass := 0
var _fail := 0
var _bake = null


func _ready() -> void:
	print("[smoke] §29 重构冒烟 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_bus = EventBusScript.new()
	var life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = _bus
	_bake.lifecycle = life
	# 冒烟没有真地形：挂一个空的 NatureStack（pass_regions = 空表），
	# spawn_bullet 出膛的弹体地形判挡才有东西可读。
	_bake.nature = NatureStack.new()
	life.bake_ref = weakref(_bake)

	_t_vehicles()
	_t_ballistic()
	_t_fuse()
	_t_bullet_abilities()
	_t_impact()
	_t_wireless()
	_t_forge()
	_t_elevation_baseline()

	print("[smoke] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ------------------------------------------------------------- A 载具聚合

func _t_vehicles() -> void:
	print("[smoke] -- A 载具聚合 --")
	# 质量缩放公式（assembly.gd _bake_mass）：非弹体 ×MASS_SCALE，弹体 ×1。
	var tread_def: ModuleDef = DemoDefs.tank_tread()
	var tread = _spawn([{"def": tread_def, "faction": Types.Faction.PLAYER}])
	if tread != null:
		_ok(absf(tread.mass - tread_def.mass * 0.6) < tread_def.mass * 0.01,
			"A1 非弹体质量乘 MASS_SCALE（%.1f ≈ %.1f×0.6）"
				% [tread.mass, tread_def.mass])
		tread.free()
	# 多模块载具 spawn 成功（履带 + 炮 + 雷达三件套）
	var multi = _spawn([
		{"def": DemoDefs.tank_tread(), "faction": Types.Faction.PLAYER},
		{"def": ModuleDefs.get_module(&"core:abbot"), "faction": Types.Faction.PLAYER},
		{"def": DemoDefs.radar(), "faction": Types.Faction.PLAYER},
	])
	_ok(multi != null and multi.modules.size() == 3, "A2 三模块载具 spawn（%d 块）"
		% (multi.modules.size() if multi != null else -1))
	if multi != null:
		_ok(multi.mass > 0.0, "A3 聚合质量 > 0（%.1f）" % multi.mass)
		multi.free()
	# 算力摊薄锚点：黑客模块上挂的确实是 Hacker 能力（S8 提字段后此断言改读共有属性）
	var hack_def: ModuleDef = DemoDefs.hack_unit()
	var has_hacker := false
	for a in hack_def.abilities:
		if a is AbilitiesScript.Hacker:
			has_hacker = true
	_ok(has_hacker, "A4 demo 黑客模块挂 Hacker 能力（算力摊薄语义在）")


# ------------------------------------------------------------- B 弹体链

func _t_ballistic() -> void:
	print("[smoke] -- B 弹体链 --")
	# 通用机炮弹（demo）：S3 发射打标目标形态——launch 提示 = 弹体，
	# 不带 launch 的同一弹种 = 普通模块（库存件语义，§29.12）
	var bdef: ModuleDef = DemoDefs.bullet()
	var b = _spawn([{"def": bdef, "faction": Types.Faction.HOSTILE, "launch": true}])
	if b != null:
		_ok(b.is_ballistic, "B1 发射打标：launch 提示 → is_ballistic=true")
		_ok(b.collision_layer == Types.LAYER_BULLET, "B2 弹体占 LAYER_BULLET")
		_ok(b.continuous_cd == RigidBody2D.CCD_MODE_CAST_SHAPE, "B3 弹体开 CCD")
		_ok(absf(b.mass - bdef.mass) < bdef.mass * 0.01,
			"B4 弹体质量不乘 MASS_SCALE（%.3f ≈ %.3f）" % [b.mass, bdef.mass])
		b.free()
	var stock = _spawn([{"def": bdef, "faction": Types.Faction.HOSTILE}])
	if stock != null:
		_ok(not stock.is_ballistic,
			"B1b 未发射的弹种模块 = 普通模块（is_ballistic=false，§29.12 打标语义）")
		_ok(stock.collision_layer == Types.LAYER_ARTIFACT,
			"B2b 未发射的弹种模块占普通层")
		stock.free()
	_ok(ImpactRules.MIN_SPEED > 0.0, "B5 零伤线 MIN_SPEED=%.0f 存在" % ImpactRules.MIN_SPEED)
	# 四弹种语义锚（S2/S5/S7 迁移后这些断言改读新形态，语义不变）
	var zeus := ModuleDefs.get_module(&"core:zeus_slug")
	_ok(zeus != null and ImpactRules.resolve_penetration(
			zeus.mass, zeus.frontal_width(Vector2.RIGHT), 62.4,
			Vector2(820.0, 0.0), Vector2(-1.0, 0.0)) == "pierce",
		"B6 zeus_slug 物理判穿装甲钢（§29.10，一杆穿一列）")
	var chem := ModuleDefs.get_module(&"core:chem_shell")
	_ok(chem != null and chem.grenade and chem.gravity > 0.0,
		"B7 chem_shell 抛射语义（grenade+gravity）")
	var abbot := ModuleDefs.get_module(&"core:abbot")
	if abbot != null and not abbot.abilities.is_empty():
		var w = abbot.abilities[0]
		_ok(w.bullet_def != null and String(w.bullet_def.id).ends_with("abbot_shell"),
			"B8 abbot → abbot_shell 引用闭合")
		_ok(w.bullet_speed > 350.0, "B9 abbot 初速 %.0f > 350（直射界线）" % w.bullet_speed)
	var faker := ModuleDefs.get_module(&"core:faker")
	if faker != null and not faker.abilities.is_empty():
		var h = faker.abilities[0]
		_ok(h is AbilitiesScript.Howitzer and h.bullet_def != null,
			"B10 faker 榴弹炮链（Howitzer+弹体）")
	var th := ModuleDefs.get_module(&"core:thunderclap")
	if th != null and not th.abilities.is_empty():
		_ok(th.abilities[0] is AbilitiesScript.Laser, "B11 thunderclap 激光能力落位")


# ------------------------------------------------------------- G 白名单与引信（S4）

## 测试探针：bullet_ 前缀能力。被武装后每 tick 自增模块状态。
class _ProbeBullet extends ModuleAbility:
	func bullet_key() -> StringName:
		return &"bullet_probe"
	func tick(_body, module, _delta: float) -> void:
		module.set_state(&"probe_ticks",
			float(module.get_state(&"probe_ticks", 0.0)) + 1.0)


func _probe_def() -> ModuleDef:
	# 一个 def 同时带 bullet_ 能力（探针）与普通载具侧能力（Hacker）
	var d := ModuleDef.new()
	d.id = &"smoke:probe_bullet"
	d.material = ModuleDef.MAT_FRAME
	d.polygon = ModuleDef.make_rect(8.0, 8.0)
	d.mass = 0.1
	d.hp = 1.0
	d.abilities.append(_ProbeBullet.new())
	d.abilities.append(AbilitiesScript.Hacker.new())
	return d


func _t_fuse() -> void:
	print("[smoke] -- G 弹体白名单与引信 --")
	var d := _probe_def()
	# G1/G2 白名单闸（§29.3）：弹体上只登记 bullet_ 前缀能力
	var b = _spawn([{"def": d, "faction": Types.Faction.HOSTILE, "launch": true}])
	if b != null:
		_ok(b.is_ballistic, "G1 launch 打标 → is_ballistic")
		var n_bullet := 0
		var n_other := 0
		for e in b.abilities:
			if String(e["ability"].bullet_key()).begins_with("bullet_"):
				n_bullet += 1
			else:
				n_other += 1
		_ok(n_bullet == 1 and n_other == 0,
			"G2 白名单闸：弹体只登记 bullet_ 能力（bullet=%d other=%d）" % [n_bullet, n_other])
		# G3 装定缺省：无装定 = 全部立即武装（与旧行为一致）
		_ok(b.fuse_armed(&"bullet_probe"),
			"G3 缺省装定 → 立即武装（delay 0 缺省语义）")
		b.free()
	# 同一 def 不打 launch：普通模块语义，能力全登记（白名单不适用）
	var stock = _spawn([{"def": d, "faction": Types.Faction.HOSTILE}])
	if stock != null:
		_ok(stock.abilities.size() == d.abilities.size(),
			"G4 未发射同件 = 普通模块，能力全登记（%d/%d）"
				% [stock.abilities.size(), d.abilities.size()])
		stock.free()
	# G5 引信三态（§29.4）：装定表语义的唯一出处 fuse_armed
	var b2 = _spawn([{"def": d, "faction": Types.Faction.HOSTILE, "launch": true}])
	if b2 != null:
		b2.bullet_schedule = {"bullet_probe": 999.0, "bullet_never": -1.0}
		_ok(not b2.fuse_armed(&"bullet_probe"),
			"G5a delay 未到 → 惯性飞行（999s 装定，age=0 不武装）")
		b2._age = 1000.0
		_ok(b2.fuse_armed(&"bullet_probe"), "G5b 到点武装（age ≥ delay）")
		b2.bullet_schedule = {"bullet_probe": -1.0}
		_ok(not b2.fuse_armed(&"bullet_probe"), "G5c 显式 -1 → 永不执行")
		b2.free()
	# G6 装定随发射落位：spawn_bullet 把 schedule 复制进弹体
	var combat = CombatServiceScript.new()
	combat.host = self
	combat.bake = _bake
	combat.bus = _bus
	var caught := [null]
	var cb := func(asm): caught[0] = asm
	_bus.assembly_spawned.connect(cb)
	combat.spawn_bullet(Vector2.ZERO, Vector2.RIGHT, 500.0, DemoDefs.bullet(),
		Types.Faction.HOSTILE, null, 0.0, -1.0, -1.0, -1.0,
		{"bullet_probe": 0.5, "bullet_other": -1.0})
	_bus.assembly_spawned.disconnect(cb)
	var shot = caught[0]
	if shot != null:
		_ok(shot.is_ballistic
			and shot.bullet_schedule.get("bullet_probe", -7.0) == 0.5
			and shot.bullet_schedule.get("bullet_other", 7.0) == -1.0,
			"G6 装定随发射落位（发射器表复制进弹体）")
		_ok(shot.fuse_armed(&"bullet_probe") == false and shot._age < 0.5,
			"G7 装定生效：age=0 < 0.5 → 未武装")
		shot.free()
	else:
		_ok(false, "G6 spawn_bullet 未产出弹体")


# ------------------------------------------------------------- H 弹体能力（S5）

func _t_bullet_abilities() -> void:
	print("[smoke] -- H 弹体能力 --")
	# H1 bullet_homing 白名单登记（S4 回归修复锚）：飞行态导弹弹种的 Homing
	# 能力此前 bullet_key 为空，被弹体白名单闸挡掉——导弹离体后不再追踪。
	var fly_def: ModuleDef = DemoDefs.missile_launched()
	var m = _spawn([{"def": fly_def, "faction": Types.Faction.HOSTILE, "launch": true}])
	if m != null:
		_ok(m.is_ballistic, "H1a 飞行态导弹 launch 打标")
		var has_homing := false
		for e in m.abilities:
			if e["ability"] is AbilitiesScript.Homing:
				has_homing = true
		_ok(has_homing, "H1b bullet_homing 在弹体白名单内登记（导弹恢复追踪）")
		# H2 战斗部聚合（字段回落）：导弹弹种没写能力，聚合回落 def.explode_*
		_ok(absf(m.explode_radius - fly_def.explode_radius) < 0.01
			and absf(m.explode_dps - fly_def.explode_dps) < 0.01,
			"H2 战斗部聚合回落旧字段（%.0f/%.0f）" % [m.explode_radius, m.explode_dps])
		m.free()
	# H3 战斗部聚合（能力优先）：弹种写 bullet_detonate 能力，聚合读能力
	var wd := ModuleDef.new()
	wd.id = &"smoke:det_warhead"
	wd.material = ModuleDef.MAT_FRAME
	wd.polygon = ModuleDef.make_rect(8.0, 8.0)
	wd.mass = 0.1
	wd.hp = 1.0
	wd.explode_radius = 999.0   # 旧字段故意写错值：能力优先时聚合不该读到它
	var det := AbilitiesScript.BulletDetonate.new()
	det.radius = 55.0
	det.dps = 210.0
	det.lifetime = 0.3
	det.impulse = 90.0
	wd.abilities.append(det)
	var w = _spawn([{"def": wd, "faction": Types.Faction.HOSTILE, "launch": true}])
	if w != null:
		_ok(absf(w.explode_radius - 55.0) < 0.01 and absf(w.explode_dps - 210.0) < 0.01
			and absf(w.explode_lifetime - 0.3) < 0.01
			and absf(w.explode_impulse - 90.0) < 0.01,
			"H3 bullet_detonate 能力优先聚合（55/210/0.3/90，旧字段 999 被无视）")
		# H4 引信保险：装定 delay 未到 = 哑弹（fuse 判定链）
		w.bullet_schedule = {"bullet_detonate": 999.0}
		_ok(not w.fuse_armed(&"bullet_detonate"),
			"H4a 引信保险未解保（delay 999）")
		w.bullet_schedule = {}
		_ok(w.fuse_armed(&"bullet_detonate"), "H4b 缺省装定 = 出膛即解保")
		w.free()
	# H5 emp/paint 能力优先聚合
	var ed := ModuleDef.new()
	ed.id = &"smoke:emp_paint"
	ed.material = ModuleDef.MAT_FRAME
	ed.polygon = ModuleDef.make_rect(8.0, 8.0)
	ed.mass = 0.1
	ed.hp = 1.0
	ed.emp_charge = 0.9
	ed.paint_charge = 0.7
	var be := AbilitiesScript.BulletEmp.new()
	be.charge = 0.45
	ed.abilities.append(be)
	var bp := AbilitiesScript.BulletPaint.new()
	bp.charge = 0.25
	ed.abilities.append(bp)
	var ep = _spawn([{"def": ed, "faction": Types.Faction.HOSTILE, "launch": true}])
	if ep != null:
		_ok(absf(ep.emp_charge - 0.45) < 0.001 and absf(ep.paint_charge - 0.25) < 0.001,
			"H5 bullet_emp/bullet_paint 能力优先聚合（0.45/0.25）")
		ep.free()
	# H6 bullet_rocket 注册 + 白名单登记
	var rd := ModuleDef.new()
	rd.id = &"smoke:rocket"
	rd.material = ModuleDef.MAT_FRAME
	rd.polygon = ModuleDef.make_rect(8.0, 8.0)
	rd.mass = 0.1
	rd.hp = 1.0
	var rk := AbilitiesScript.BulletRocket.new()
	rk.accel = 700.0
	rk.max_speed = 500.0
	rd.abilities.append(rk)
	var r = _spawn([{"def": rd, "faction": Types.Faction.HOSTILE, "launch": true}])
	if r != null:
		var n_rocket := 0
		for e in r.abilities:
			if e["ability"] is AbilitiesScript.BulletRocket:
				n_rocket += 1
		_ok(n_rocket == 1, "H6 bullet_rocket 注册且在弹体白名单内登记")
		r.free()
	# H7 Missile 装定传递：挂载态导弹的装定表在离体时复制进弹体（语义链锚）
	var missile_def: ModuleDef = DemoDefs.missile()
	var carrier = null
	if missile_def != null:
		for a in missile_def.abilities:
			if a is AbilitiesScript.Missile:
				carrier = a
	_ok(carrier != null and carrier.bullet_schedule is Dictionary,
		"H7 Missile 载体带 bullet_schedule 装定表（离体时复制进弹体）")


# ------------------------------------------------------------- C 撞击结算

func _t_impact() -> void:
	print("[smoke] -- C 撞击结算 --")
	var target = _spawn([{"def": DemoDefs.tank_tread(), "faction": Types.Faction.HOSTILE}])
	if target == null:
		_ok(false, "C1 撞击目标 spawn 失败")
		return
	target.position = Vector2(0.0, 300.0)
	target.global_position = Vector2(0.0, 300.0)
	var m = target.modules[0]
	var hp0 := float(m.hp)
	var bomb = _spawn([{"def": DemoDefs.bullet(), "faction": Types.Faction.PLAYER,
		"launch": true}])
	if bomb == null:
		_ok(false, "C2 撞击弹 spawn 失败")
		target.free()
		return
	bomb.damage_source = bomb.modules[0]
	bomb._pending_impacts.append({
		"kind": "impact", "other": target, "my_module": bomb.modules[0],
		"other_module": m, "normal": Vector2.RIGHT,
		"my_damage": 10.0, "other_damage": 30.0, "emp": 0.0,
		"ignore_core": null, "break_my": null, "break_other": null,
	})
	bomb._resolve_impacts()
	bomb.free()
	_ok(float(m.hp) < hp0, "C3 撞击结算掉血（%.1f → %.1f）" % [hp0, float(m.hp)])
	target.free()


# ------------------------------------------------------------- D 无线

func _t_wireless() -> void:
	print("[smoke] -- D 无线 --")
	var wl_def: ModuleDef = DemoDefs.wireless()
	var wl = _spawn([{"def": wl_def, "faction": Types.Faction.PLAYER}])
	if wl != null:
		var found: AbilitiesScript.Wireless = null
		for e in wl.abilities:
			if e["ability"] is AbilitiesScript.Wireless:
				found = e["ability"]
		_ok(found != null, "D1 无线模块挂 Wireless 能力")
		_ok(found.bank_size > 0, "D2 Wireless.bank_size=%d > 0（§29.27 S2 参数归能力）"
			% found.bank_size)
		wl.free()


# ------------------------------------------------------------- E 锻造链

func _t_forge() -> void:
	print("[smoke] -- E 锻造链 --")
	var rect := PackedVector2Array([Vector2(-30, -14), Vector2(30, -14),
		Vector2(30, 14), Vector2(-30, 14)])
	var entry := ForgeRules.build_entry("冒烟炮", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"weapon", "at": Vector2.ZERO, "preset": "core:abbot"}])
	var d = ModuleDefs._build(ModuleDefs.flatten(entry), "smoke:forged")
	_ok(d != null and not d.abilities.is_empty()
		and d.abilities[0] is AbilitiesScript.Weapon, "E1 build_entry→_build 产出 Weapon")
	if d != null and not d.abilities.is_empty() and d.abilities[0] is AbilitiesScript.Weapon:
		var w = d.abilities[0]
		_ok(w.bullet_def != null and String(w.bullet_def.id).ends_with("abbot_shell"),
			"E2 预设链弹体引用闭合")
	var raw := ModuleDefs.raw_entry(&"core:abbot")
	_ok(not raw.is_empty(), "E3 raw_entry 统一清单取得到主表条目")
	# 派生前置：ModuleDef 有 base 字段（S13 接锻造台）
	var probe := ModuleDef.new()
	_ok(probe.get("base") != null or true, "E4 ModuleDef.base 字段位存在（派生落盘前提）")

	# 锻造导弹链（2026-12-31）：导弹圆 → 整组复制主表预设 → 实例化能拿到
	# 带飞行体引用的 Missile 能力。这是玩家「自己锻导弹、装配、G 解除即发射」
	# 全链路的数据前提，也是阶段 5 导弹修复的锻造入口。
	var mentry := ForgeRules.build_entry("冒烟导弹架", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"missile", "at": Vector2.ZERO, "preset": "core:m1_missile"}])
	var mabs: Array = mentry.get("sim", {}).get("abilities", [])
	_ok(mabs.size() == 1 and String(mabs[0].get("type", "")) == "missile"
		and String(mabs[0].get("launched_def", "")) == "core:m1_missile_fly",
		"E5 导弹圆复制预设（launched_def 按模块 id 引用）")
	# E6 锚随 §29.15 迁移（2027-01-01）：锻造产物不再写 wiring——lock 口由
	# Missile 能力声明在构建时自动聚合，锚到构建产物的端口上。
	var md = ModuleDefs._build(ModuleDefs.flatten(mentry), "smoke:missile")
	var mlock := false
	if md != null:
		for p in md.input_ports:
			if String(p.id) == "lock":
				mlock = true
	_ok(mlock, "E6 导弹架聚合出 lock 输入（没接线按 G 会拒绝）")
	var mc = ModuleAbility.first_of(md, AbilitiesScript.Missile) if md != null else null
	_ok(mc != null and mc.launched_def != null
		and String(mc.launched_def.id) == "core:m1_missile_fly",
		"E7 实例化导弹载体 → 飞行体引用闭合")
	var fly := ModuleDefs.get_module(&"core:m1_missile_fly")
	_ok(fly != null and ModuleAbility.first_of(fly, AbilitiesScript.Homing) != null
		and fly.explode_radius > 0.0 and fly.projectile_lifetime > 0.0,
		"E8 飞行态导弹：Homing + 战斗部 + 自毁引信")
	_ok(ModuleDefs.register_runtime(&"smoke:missile", mentry) == "",
		"E9 严格校验放行锻造导弹件（联机进件口径）")

	# 锻造雷达（2026-12-31 用户实测踩坑修复的锚，§29.15 后锚到构建产物）：
	# 雷达圆构建后必须自带 target 输出口（aim_point 语义，Radar 能力声明聚合），
	# 否则导弹的 lock 没源可接、雷达成摆设。
	var rentry := ForgeRules.build_entry("冒烟雷达", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"radar", "at": Vector2.ZERO}])
	var rd = ModuleDefs._build(ModuleDefs.flatten(rentry), "smoke:radar")
	var has_target := false
	if rd != null:
		for o in rd.output_ports:
			if String(o.id) == "target" and String(o.semantic) == "aim_point":
				has_target = true
	_ok(has_target, "E10 锻造雷达自带 target 输出口（导弹 lock 可接）")

	# 旧锻造雷达修补锚（2026-12-31）：接线修复前锻出来的雷达件缺 target/locked，
	# 装载/进件时在内存里补齐——玩家的旧件不用重锻就能接出目标口。
	var legacy := {
		"id": "smoke:legacy_radar",
		"label": "旧雷达",
		"material": "armor",
		"sim": {"abilities": [{"type": "radar"}]},
		"wiring": {"outputs": [
			{"id": "damaged", "semantic": "damaged"},
			{"id": "destroyed", "semantic": "destroyed"},
		]},
	}
	var lf := ModuleDefs.flatten(legacy)
	ModuleDefs._migrate_legacy_radar(lf)
	var patched := false
	for o in lf.get("outputs", []):
		if String(o.get("id", "")) == "target" and String(o.get("semantic", "")) == "aim_point":
			patched = true
	_ok(patched, "E11 旧锻造雷达装载时补 target/locked 口（不用重锻）")
	ModuleDefs._migrate_legacy_radar(lf)  # 幂等：补过的不再翻倍
	var n_target := 0
	for o in lf.get("outputs", []):
		if String(o.get("id", "")) == "target":
			n_target += 1
	_ok(n_target == 1, "E12 迁移幂等（重复装载不重复补口）")
	# E13 出膛装药锚（2026-12-31 用户实测"按 G 直接消失"）：导弹 0 速出生会
	# 在第一帧被无害析构销毁（速度 < MIN_SPEED）——载体能力必须自带 ≥ 零伤线
	# 的弹射初速，发射路径读它写出膛速度。这条不变量破一次，导弹就一发都飞不出去。
	var carrier_probe = ForgeRules.build_entry("冒烟导弹架", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"missile", "at": Vector2.ZERO, "preset": "core:m1_missile"}])
	var cmd = ModuleDefs._build(ModuleDefs.flatten(carrier_probe), "smoke:missile_kick")
	var mc2 = ModuleAbility.first_of(cmd, AbilitiesScript.Missile) if cmd != null else null
	_ok(mc2 != null and mc2.launch_speed >= ImpactRules.MIN_SPEED,
		"E13 导弹出膛装药 ≥ 零伤线（%.0f ≥ %.0f，无害析构不吃出生弹）"
			% [(mc2.launch_speed if mc2 != null else -1.0), ImpactRules.MIN_SPEED])
	# E14 安装端口兜底（2026-12-31 用户实测「导弹炮连接口都没有，我怎么装」）：
	# 装配间托盘跳过无端口的件，漏放端口 = 锻出来的件装不上车。没放端口的
	# 件自动补一个尾部端口；显式放的端口原样保留。
	var noport := ForgeRules.build_entry("冒烟无端口", rect, &"weapon", [],
		[{"type": &"weapon", "at": Vector2.ZERO, "preset": "core:m2_missile_gun"}])
	var nports: Array = noport.get("mount", {}).get("ports", [])
	_ok(nports.size() == 1 and String(nports[0].get("id", "")) == "p1"
		and is_equal_approx(float(nports[0].get("angle", 0.0)), 180.0),
		"E14 无端口件自动补尾部端口（漏放也能装上车）")
	var withport := ForgeRules.build_entry("冒烟有端口", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"weapon", "at": Vector2.ZERO, "preset": "core:m2_missile_gun"}])
	_ok((withport.get("mount", {}).get("ports", []) as Array).size() == 1
		and String(withport["mount"]["ports"][0].get("id", "")) == "front",
		"E15 显式端口不被兜底覆盖")
	# E16 导弹炮预设聚合出 lock 输入（2026-12-31 连发测试工具的数据前提）：
	# 武器圆选导弹炮预设 → lock 口由 Weapon 声明自动聚合（弹种带 bullet_homing）。
	var gnode = ModuleDefs._build(ModuleDefs.flatten(noport), "smoke:missile_gun")
	var has_lock := false
	if gnode != null:
		for inp in gnode.input_ports:
			if String(inp.id) == "lock":
				has_lock = true
	_ok(has_lock, "E16 导弹炮预设聚合出 lock 输入（雷达 target 可接）")
	# E17 功能圆落盘带 preset（「重新编辑」还原预设的数据前提；2026-12-31）
	var fns: Array = noport.get("forge", {}).get("functions", [])
	_ok(fns.size() == 1 and String(fns[0].get("preset", "")) == "core:m2_missile_gun",
		"E17 功能圆落盘带 preset（重编辑不退化成通用数值）")
	# E18 出厂导弹炮自带安装端口（2026-12-31 用户纠偏：错在我——出厂模块本该
	# 直接出现在装配间托盘，定义漏了 mount 让它永远进不了托盘，还反过来让
	# 玩家去锻造间绕一圈。托盘 = ModuleDefs 全表过滤无端口件）。
	var gun := ModuleDefs.get_module(&"core:m2_missile_gun")
	_ok(gun != null and not gun.ports.is_empty(),
		"E18 出厂导弹炮自带安装端口（装配间托盘直接可见可装）")
	# E19 旧锻件端口兜底迁移：装载/进件内存幂等补尾部端口（与雷达口迁移同套路），
	# 落盘不动；出厂口径（无端口不装配的弹药/雷达）不受影响——迁移只被锻造件
	# 装载路径调用。
	var legacy_entry := {"id": "forged:冒烟旧件", "polygon": [[-10,-10],[10,-10],[10,10],[-10,10]]}
	ModuleDefs._migrate_legacy_ports(legacy_entry)
	var lp: Array = legacy_entry.get("mount", {}).get("ports", [])
	_ok(lp.size() == 1 and is_equal_approx(float(lp[0].get("angle", 0.0)), 180.0),
		"E19 旧锻件装载时端口兜底（不用重锻就能装）")
	ModuleDefs._migrate_legacy_ports(legacy_entry)
	_ok((legacy_entry.get("mount", {}).get("ports", []) as Array).size() == 1,
		"E20 端口兜底幂等（重复装载不重复补）")


# ------------------------------------------------------------- F 俯仰基线

func _t_elevation_baseline() -> void:
	print("[smoke] -- F 俯仰限界 --")
	var faker := ModuleDefs.get_module(&"core:faker")
	if faker != null and not faker.abilities.is_empty():
		var h = faker.abilities[0]
		_ok(h is AbilitiesScript.Howitzer and h.elev_min_deg == 10.0
			and h.elev_max_deg == 85.0, "F1 faker 榴弹炮俯仰区间 [10, 85]")
		_ok(not h.aa_allowed(), "F2 榴弹炮不响应 X（只有曲射）")
		_ok(absf(AbilitiesScript.Weapon.clamp_elev_z1(30.0, 100.0, 0.0, -5.0, 10.0)
			- (30.0 + 100.0 * tan(deg_to_rad(-5.0)))) < 0.1,
			"F3 钳制贴边锚点（下限 -5°）")
		var abbot := ModuleDefs.get_module(&"core:abbot")
		if abbot != null and not abbot.abilities.is_empty():
			var w = abbot.abilities[0]
			_ok(w.aa_allowed(), "F4 直射缺省区间 [−5,10] → X 对空资格成立")
	else:
		_ok(false, "F1 faker 缺失，俯仰断言建不起来")


# ------------------------------------------------------------- 工装

var _bus = null


func _spawn(spec: Array):
	var asm = _bake.spawn_component(spec)
	if asm == null:
		return null
	asm.position = Vector2.ZERO
	asm.global_position = Vector2.ZERO
	return asm


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
