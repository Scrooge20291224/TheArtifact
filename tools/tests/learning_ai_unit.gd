extends Node2D

## 【测试工装 · 不属于引擎】学习型 AI 记账（构想见 `docs/IDEAS.md` §4.8）。
##
## 验六件事：
##   1) 受击：按"掉血占出厂血量的比例"给经验，归零那一下也不漏；
##   2) 修复：同一个出口、方向为正；
##   3) 战果：伤害归属给**开枪的那一块**（含子弹命中与爆炸两条路）；
##   4) 溢出伤害不算经验（打残骸不刷分）；
##   5) 等级/下一级门槛全部从总经验现算；
##   6) 科技树解锁只花经验（不够不扣、重复不重扣）。
##
## 用法：godot --headless --path . res://tools/tests/learning_ai_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const CombatServiceScript = preload("res://engine/sim/rules/combat_service.gd")
const _fleet = preload("res://engine/strategy/player_fleet.gd")

var _pass := 0
var _fail := 0
var _bake = null
var _life = null
var _bus = null
var _serial := 0


func _ready() -> void:
	print("[test] 学习型 AI · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_bus = EventBusScript.new()
	_life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = _bus
	_bake.lifecycle = _life
	_life.bake_ref = weakref(_bake)

	_t_taken()
	_t_repair()
	_t_dealt()
	_t_overkill()
	_t_levels()
	_t_unlock()
	_t_bullet()
	_t_blast()
	_t_persist()
	_t_bonus_stats()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- ① 受击

func _t_taken() -> void:
	var asm = _body(100.0)
	var e := _entry(asm)
	_ok(absf(e["ability"].xp_of(e["module"])) < 1e-6, "新模块经验为 0")
	_life.damage(asm, e["module"], 25.0, Types.DMG_KINETIC, null)
	_ok(absf(e["ability"].xp_of(e["module"]) - 3.0) < 1e-6,
		"受击：掉 25/100 血 → 3.0 经验（%.2f）" % e["ability"].xp_of(e["module"]))
	asm.free()


# ---------------------------------------------------------------- ② 修复

func _t_repair() -> void:
	var asm = _body(100.0)
	var e := _entry(asm)
	_life.damage(asm, e["module"], 20.0)
	_life.repair_partial(asm, e["module"], 100.0)
	# 掉 20（2.4）+ 补回 20（1.2）= 3.6（修复补不满，只按实际补回的量给分）
	_ok(absf(e["ability"].xp_of(e["module"]) - 3.6) < 1e-6,
		"修复：补回 20/100 → 再加 1.2（共 %.2f）" % e["ability"].xp_of(e["module"]))
	asm.free()


# ---------------------------------------------------------------- ③ 战果

func _t_dealt() -> void:
	var shooter = _body(300.0)
	var victim = _body(50.0)
	var se := _entry(shooter)
	var ve := _entry(victim)
	_life.damage(victim, ve["module"], 12.5, Types.DMG_KINETIC, se["module"])
	_ok(absf(se["ability"].xp_of(se["module"]) - 3.0) < 1e-6,
		"战果：打掉对方 12.5/50 → 3.0 经验（%.2f）" % se["ability"].xp_of(se["module"]))
	_ok(absf(ve["ability"].xp_of(ve["module"]) - 3.0) < 1e-6,
		"同一次结算里挨打的一方也记账（%.2f）" % ve["ability"].xp_of(ve["module"]))
	# 没有归属（富尔顿那种"不是谁打出来的"）→ 攻击方不加经验
	var neutral = _body(100.0)
	var ne := _entry(neutral)
	_life.damage(victim, ve["module"], 5.0)
	_ok(absf(ne["ability"].xp_of(ne["module"])) < 1e-6,
		"没有归属的伤害不给任何攻击方加经验")
	shooter.free()
	victim.free()
	neutral.free()


# ---------------------------------------------------------------- ④ 溢出

func _t_overkill() -> void:
	var asm = _body(100.0)
	var e := _entry(asm)
	_life.damage(asm, e["module"], 1000.0, Types.DMG_AREA, null)
	_ok(int(e["module"].state) == int(Types.State.WRECK), "1000 伤害把它打成残骸")
	_ok(absf(e["ability"].xp_of(e["module"]) - 12.0) < 1e-6,
		"打瘫那一下也记账，且只按实伤算（100/100 → 12.0，不是 120）")
	asm.free()


# ---------------------------------------------------------------- ⑤ 等级

func _t_levels() -> void:
	var asm = _body(100.0)
	var e := _entry(asm)
	var ai = e["ability"]
	var mod = e["module"]
	_ok(ai.level_of(mod) == 0, "0 经验 = 0 级")
	ai.gain(mod, 12.0)
	_ok(ai.level_of(mod) == 1, "12 经验 → 1 级")
	_ok(absf(ai.xp_to_next(mod) - 18.0) < 1e-6, "离 2 级还差 18（30 - 12）")
	ai.gain(mod, 300.0)
	_ok(ai.level_of(mod) == ai.level_xp.size() - 1, "给够经验就到最高级")
	_ok(absf(ai.xp_to_next(mod)) < 1e-6, "满级时下一级门槛为 0（不再卡住）")
	asm.free()


# ---------------------------------------------------------------- ⑥ 科技树

func _t_unlock() -> void:
	var asm = _body(100.0)
	var e := _entry(asm)
	var ai = e["ability"]
	var mod = e["module"]
	ai.gain(mod, 20.0)
	_ok(not ai.unlock(mod, &"too_expensive", 21.0), "经验不够 → 解锁失败")
	_ok(absf(ai.xp_of(mod) - 20.0) < 1e-6, "失败不扣经验")
	_ok(ai.unlock(mod, &"rail_gun", 15.0), "经验够 → 解锁成功")
	_ok(absf(ai.xp_of(mod) - 5.0) < 1e-6, "解锁按成本扣经验（20 - 15 = 5）")
	_ok(ai.unlocked_of(mod).has(&"rail_gun"), "解锁清单里查得到")
	_ok(not ai.unlock(mod, &"rail_gun", 5.0), "已解锁的不重复扣")
	asm.free()


# ---------------------------------------------------------------- ⑦ 子弹归属

func _t_bullet() -> void:
	var shooter = _body(100.0)
	var gun = shooter.modules[0]
	var ignore: Dictionary = shooter.fire_ignore(gun)
	_ok(ignore.get("module") == gun, "开火豁免包带出开枪的那一块")

	var combat = CombatServiceScript.new()
	combat.host = self
	combat.bus = _bus
	combat.lifecycle = _life
	combat.bake = _bake
	var spawned: Array = []
	_bus.assembly_spawned.connect(func(a): spawned.append(a), CONNECT_ONE_SHOT)
	combat.spawn_bullet(Vector2.ZERO, Vector2.RIGHT, 500.0, _bullet_def(), Types.Faction.PLAYER, ignore)
	_ok(spawned.size() == 1, "打出唯一的弹体")
	if spawned.size() == 1:
		var b = spawned[0]
		_ok(b.damage_source == gun, "弹体记住了开枪的那一块（damage_source）")
		_ok(b.striker_of(b.modules[0]) == gun, "命中结算读到的归属是枪，不是弹头")
		b.free()
	_ok(shooter.striker_of(gun) == gun, "普通装配体没有归属字段时算自己")
	shooter.free()


# ---------------------------------------------------------------- ⑧ 爆炸归属

func _t_blast() -> void:
	var shooter = _body(100.0)
	var gun = shooter.modules[0]
	var d := _bullet_def()
	d.explode_radius = 60.0
	d.explode_dps = 10.0
	var bomb = _bake.spawn_component([{"def": d, "faction": Types.Faction.PLAYER, "launch": true}])
	bomb.damage_source = gun
	bomb._detonate()
	var found = null
	for c in get_children():
		if c is DamageNature and not c.is_queued_for_deletion():
			found = c
	_ok(found != null, "引爆留下了一片伤害区")
	if found != null:
		_ok(found.source_module == gun, "爆炸的伤害归属同样落在枪上")
		found.free()
	shooter.free()


# ---------------------------------------------------------------- 工装

## 一台只有"学习型 AI 核心"一个模块的车。血量给定额，方便按比例核对经验。
func _body(hp: float):
	var d: ModuleDef = _def(hp, true)
	d.is_core = true
	var asm = _bake.spawn_component([{"def": d, "faction": Types.Faction.PLAYER}])
	asm.freeze = true
	asm.controller_module = asm.modules[0]
	# 烘焙时 `apply_physical_model()` 会按"材质密度 × 面积"重写 hp，
	# 所以出厂血量在这里**再钉一次**：本测只关心"经验按出厂血量的比例折算"。
	var m = asm.modules[0]
	m.def.hp = hp
	m.hp_max = hp
	m.hp = hp
	m.wreck_hp = hp * 2.0
	return asm


func _entry(asm) -> Dictionary:
	var found: Array = AbilitiesScript.LearningAI.find_in(asm)
	return found[0] if found.size() > 0 else {}


# ---------------------------------------------------------------- ⑦ 跨关落盘
#
# 账本不认识"学习型 AI"：它只问一遍 `persistent_state`，把返回的字典写进模块行。
# 所以这里测的是**同一份数据的两个方向**——snapshot → JSON → apply_rows 之后，
# 经验 / 解锁 / 形态 / 加成 / 原生体清单必须原样回来。
# 注意 uid 是运行期计数器、**故意不存**：原生体清单按"定义 id + 位姿"换回这一局的 uid。
func _t_persist() -> void:
	var core := _def(100.0, true)
	var plate := _def(100.0, false)
	var specs := [
		{"def": core, "faction": Types.Faction.PLAYER},
		{"def": plate, "xform": Transform2D(0.0, Vector2(0.0, 50.0)), "faction": Types.Faction.PLAYER},
	]
	var asm = _bake.spawn_component(specs)
	asm.freeze = true
	asm.controller_module = asm.modules[0]
	var e: Dictionary = _entry(asm)
	var ai = e["ability"]
	var brain = e["module"]
	ai.gain(brain, 40.0)
	ai.unlock(brain, &"rail_gun", 15.0)  # 花 15，剩 25
	var mates: Array = []
	for m in asm.modules:
		mates.append(m.uid)
	ai.set_native(brain, mates, &"drone_v2")
	brain.set_state(ai.bonus_key, {&"thrust": 1.09})

	var rows: Array = _fleet.snapshot_modules(asm)
	var row: Dictionary = _row_with_ai(rows)
	_ok(not row.is_empty(), "快照里有带能力状态的模块行")
	var st: Dictionary = row.get("ai", {})
	_ok(absf(float(st.get("xp", 0.0)) - 25.0) < 1e-6, "经验随快照落盘（%.2f）" % float(st.get("xp", 0.0)))
	_ok((st.get("xp_unlocked", []) as Array).has("rail_gun"), "解锁清单落盘")
	_ok(String(st.get("form", "")) == "drone_v2", "形态 id 落盘")
	var flat: Dictionary = st.get("variant_bonus", {})
	_ok(absf(float(flat.get("thrust", 0.0)) - 1.09) < 1e-6, "随机加成落盘（%s）" % str(flat))
	_ok((st.get("native_uids", []) as Array).size() == 2, "进化过的原生体清单落盘（2 块）")

	# 真走一趟 JSON：盘上是 String 键、数字是 float，这一步才暴露类型形状问题
	var loaded = JSON.parse_string(JSON.stringify(rows))
	_ok(loaded is Array, "快照能过 JSON 往返")
	var asm2 = _bake.spawn_component(specs)
	asm2.freeze = true
	_fleet.apply_rows(asm2, loaded if loaded is Array else rows)
	var e2: Dictionary = _entry(asm2)
	var ai2 = e2["ability"]
	var brain2 = e2["module"]
	_ok(absf(ai2.xp_of(brain2) - 25.0) < 1e-6, "还原后经验还是 25.0（%.2f）" % ai2.xp_of(brain2))
	_ok(ai2.unlocked_of(brain2).has("rail_gun"), "还原后解锁清单还在")
	_ok(String(brain2.get_state(ai2.form_key, "")) == "drone_v2", "还原后形态 id 还在")
	_ok(absf(float(ai2.bonus_of(brain2).get(&"thrust", 0.0)) - 1.09) < 1e-6,
		"还原后加成还在，且统一成 StringName 键")
	var want := {}
	for m in asm2.modules:
		want[int(m.uid)] = true
	var got: Array = ai2.native_uids_of(brain2)
	_ok(got.size() == 2 and want.has(int(got[0])) and want.has(int(got[1])),
		"原生体清单按位置身份换回这一局的 uid（%s）" % str(got))
	_ok(not ai2.unlock(brain2, &"rail_gun", 5.0),
		"还原后重复解锁仍被拒（String / StringName 两种形状都认）")
	asm.free()
	asm2.free()


# ---------------------------------------------------------------- ⑧ 加成落在派生统计上

func _t_bonus_stats() -> void:
	var rows: Array = [{
		"def": "test:bonus", "pos": [0.0, 0.0], "mass": 100.0, "thrust": 1000.0,
		"grip": 0.0, "fallback": 100.0, "grip_scale": 1.0, "alive": true,
		"ai": {"variant_bonus": {"thrust": 1.09}},
	}]
	var st: Dictionary = _fleet.stats({"modules": rows})
	_ok(is_equal_approx(float(st["thrust"]), 1090.0), "加成乘在派生推力上（1000 → 1090）")
	_ok((st["bonus"] as Dictionary).has("thrust"), "加成原样带在 stats 里给界面用")
	var c: Dictionary = _fleet.cruise_of({"modules": rows})
	_ok(absf(float(c["accel"]) - 9.9) < 1e-6,
		"巡航加速度用加成后的推力（9.9 px/s²，实际 %.3f）" % float(c["accel"]))


func _row_with_ai(rows: Array) -> Dictionary:
	for r in rows:
		if r is Dictionary and (r as Dictionary).get("ai") is Dictionary:
			return r
	return {}


func _def(hp: float, with_ai: bool) -> ModuleDef:
	_serial += 1
	var d := ModuleDef.new()
	d.id = StringName("test:learning_%d" % _serial)
	d.polygon = ModuleDef.make_rect(40.0, 40.0)
	d.material = ModuleDef.MAT_MACHINE
	d.hp = hp
	if with_ai:
		d.abilities.append(AbilitiesScript.LearningAI.new())
	return d


func _bullet_def() -> ModuleDef:
	_serial += 1
	var d := ModuleDef.new()
	d.id = StringName("test:shot_%d" % _serial)
	d.polygon = ModuleDef.make_rect(6.0, 6.0)
	d.mass = 0.02
	d.hp = 0.5
	d.ballistic = true
	d.projectile_lifetime = 1.0
	d.min_speed = 40.0
	return d


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
