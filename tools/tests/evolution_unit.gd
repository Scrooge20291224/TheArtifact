extends Node2D

## 【测试工装 · 不属于引擎】进化（构想见 `docs/IDEAS.md` §4.9~§4.14）。
##
## 分两段：
##   A. 纯算法（`EvolutionRules`）：端口聚合 / 兼容性 / 挂件绑定 / 素材与分支 / 随机加成；
##   B. 真装配体（`BakeService.evolve`）：**就地换壳**，件照原样挂回去、素材被吸收、
##      学习型 AI 的经验与原生体清单跟着走、控制核心重新登记。
##
## 用法：godot --headless --path . res://tools/tests/evolution_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const Rules = preload("res://engine/sim/rules/evolution_rules.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")

var _pass := 0
var _fail := 0
var _bake = null
var _life = null
var _bus = null
var _serial := 0


func _ready() -> void:
	print("[test] 进化 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_bus = EventBusScript.new()
	_life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = _bus
	_bake.lifecycle = _life
	_life.bake_ref = weakref(_bake)

	_t_ports()
	_t_compat()
	_t_attach()
	_t_materials()
	_t_bonus()
	_t_evolve()
	_t_refuse()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


# ---------------------------------------------------------------- A1 端口聚合

func _t_ports() -> void:
	var core := _rect_def(&"test:core", 80.0, 80.0, [&"f", &"b", &"l", &"r"])
	var one: Array = [{"def": core, "xform": Transform2D.IDENTITY, "uid": 1}]
	var p: Dictionary = Rules.ports_of(one)
	_ok(bool(p["ok"]) and (p["ports"] as Dictionary).size() == 4, "单模块：4 个口全是外部口")
	_ok((p["ports"]["f"] as Dictionary)["pos"].is_equal_approx(Vector2(40.0, 0.0)),
		"口 f 的位置由多边形现算（40, 0）")
	_ok((p["ports"]["f"] as Dictionary)["normal"].is_equal_approx(Vector2.RIGHT),
		"口 f 的法线朝外（+X）")

	# 两块拼在一起：中间那对口算内部口，自动不参与兼容性
	var nose := _rect_def(&"test:nose", 40.0, 40.0, [&"f"])
	var mated: Array = [
		{"def": core, "xform": Transform2D.IDENTITY, "uid": 1},
		{"def": nose, "xform": Transform2D(0.0, Vector2(60.0, 0.0)), "uid": 2},
	]
	var p2: Dictionary = Rules.ports_of(mated)
	_ok(not (p2["ports"] as Dictionary).has("f") or
		(p2["ports"]["f"] as Dictionary)["uid"] == 2,
		"拼在车头的口被盖住了：朝外的 f 只剩鼻锥那一个")
	_ok((p2["ports"] as Dictionary).size() == 4, "外部口总数仍是 4（b/l/r + 鼻锥 f）")

	# 重名：两块模块各自朝外的口叫同一个名字 → 无法唯一地放回挂件
	var twin := _rect_def(&"test:twin", 40.0, 40.0, [&"x"])
	var dup: Array = [
		{"def": twin, "xform": Transform2D(0.0, Vector2(0.0, 0.0)), "uid": 1},
		{"def": twin, "xform": Transform2D(0.0, Vector2(200.0, 0.0)), "uid": 2},
	]
	var p3: Dictionary = Rules.ports_of(dup)
	_ok(not bool(p3["ok"]) and (p3["dups"] as Array).has("x"),
		"朝外的重名口被判为形态错误（%s）" % str(p3["dups"]))


# ---------------------------------------------------------------- A2 兼容性

func _t_compat() -> void:
	var old := Rules.ports_of([{"def": _rect_def(&"test:a", 80.0, 80.0, [&"f", &"b", &"l", &"r"]),
		"xform": Transform2D.IDENTITY, "uid": 1}])
	var full := Rules.ports_of([{"def": _rect_def(&"test:a2", 120.0, 120.0, [&"f", &"b", &"l", &"r"]),
		"xform": Transform2D.IDENTITY, "uid": 2}])
	_ok((Rules.missing_ports(old["ports"], full["ports"]) as Array).is_empty(),
		"换大壳、口径不变 → 兼容（只进不退）")
	var short := Rules.ports_of([{"def": _rect_def(&"test:a3", 120.0, 120.0, [&"b", &"l", &"r"]),
		"xform": Transform2D.IDENTITY, "uid": 3}])
	_ok((Rules.missing_ports(old["ports"], short["ports"]) as Array) == ["f"],
		"少了 f 口 → 明确报缺（%s）" % str(Rules.missing_ports(old["ports"], short["ports"])))


# ---------------------------------------------------------------- A3 挂件绑定

func _t_attach() -> void:
	var core := _rect_def(&"test:core2", 80.0, 80.0, [&"f", &"b", &"l", &"r"])
	var native: Array = [{"def": core, "xform": Transform2D.IDENTITY, "uid": 1}]
	var ports: Dictionary = Rules.ports_of(native)

	var plate := _rect_def(&"test:plate", 20.0, 20.0, [])
	plate.material = ModuleDef.MAT_ARMOR
	var rows: Array = [
		{"def": plate, "xform": Transform2D(0.0, Vector2(0.0, 50.0)), "uid": 2},
		{"def": plate, "xform": Transform2D(0.0, Vector2(500.0, 500.0)), "uid": 3},
	]
	var att: Array = Rules.attachments_of(rows, ports["ports"], [0, 1])
	_ok(String(att[0]["port"]) == "l", "贴着下边的装甲绑在 l 口上（%s）" % String(att[0]["port"]))
	_ok(String(att[1]["port"]) == "", "离得远的件不算绑在任何口上（原样不动）")

	# 新口往下挪了 20px、法线不变 → 整件跟着平移 20px
	var old_port := {"pos": Vector2(0.0, 40.0), "normal": Vector2.DOWN}
	var new_port := {"pos": Vector2(0.0, 60.0), "normal": Vector2.DOWN}
	var xf := Rules.reattach_xform(old_port, new_port, Transform2D(0.0, Vector2(0.0, 50.0)))
	_ok(xf.origin.is_equal_approx(Vector2(0.0, 70.0)),
		"换壳后挂件按新口平移（0,70 → %s）" % str(xf.origin))

	# 新口法线从"朝下"转成"朝右"（-90°）→ 挂件跟着转同一角度（相对姿态不变）
	var turned := {"pos": Vector2(60.0, 0.0), "normal": Vector2.RIGHT}
	var xf2 := Rules.reattach_xform(old_port, turned, Transform2D(0.0, Vector2(0.0, 50.0)))
	_ok(absf(angle_diff(xf2.get_rotation(), -PI * 0.5)) < 1e-5,
		"法线转 -90°，挂件也转 -90°（%.3f）" % xf2.get_rotation())


# ---------------------------------------------------------------- A4 素材与分支

func _t_materials() -> void:
	var gun := _rect_def(&"test:gun", 20.0, 20.0, [])
	gun.material = ModuleDef.MAT_WEAPON
	var gun2 := _rect_def(&"test:gun2", 20.0, 20.0, [])
	gun2.material = ModuleDef.MAT_WEAPON
	var plate := _rect_def(&"test:plate2", 20.0, 20.0, [])
	plate.material = ModuleDef.MAT_ARMOR
	var rows: Array = [
		{"def": gun, "xform": Transform2D.IDENTITY, "uid": 10},
		{"def": plate, "xform": Transform2D.IDENTITY, "uid": 11},
		{"def": gun2, "xform": Transform2D.IDENTITY, "uid": 12},
	]
	var counts: Dictionary = Rules.material_counts(rows, [0, 1, 2])
	_ok(int(counts[&"weapon"]) == 2 and int(counts[&"armor"]) == 1, "材质统计（武器 2 / 装甲 1）")

	var branches: Array = [
		{"id": &"firepower", "requires": {&"weapon": 2}},
		{"id": &"armor", "requires": {&"armor": 1}},
		{"id": &"mixed", "requires": {&"weapon": 3}},
		{"id": &"base", "requires": {}},
	]
	var ready: Array = Rules.branches_ready(branches, rows, [0, 1, 2])
	_ok(ready.has(0) and ready.has(1) and ready.has(3) and not ready.has(2),
		"分支判定：够件的都算满足（%s）" % str(ready))

	var eaten: Array = Rules.consume_of(branches[0], rows, [0, 1, 2])
	_ok(eaten == [0, 2], "素材按 uid 升序被吸收（%s）" % str(eaten))
	var not_enough: Array = Rules.consume_of(branches[2], rows, [0, 1, 2])
	_ok((not_enough as Array).is_empty(), "件不够就整条分支不吃（绝不部分吸收）")


# ---------------------------------------------------------------- A5 随机加成

func _t_bonus() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var b: Dictionary = Rules.variant_bonus([&"firepower"], rng)
	_ok(b.has(&"firepower"), "专精属性必选（随机长出来的还是它自己）")
	var n := b.size()
	_ok(n >= 2 and n <= 4, "加成项数在 [2,4]（%d 项）" % n)
	var total := 0.0
	for k in b.keys():
		total += float(b[k]) - 1.0
	_ok(absf(total - Rules.BONUS_BUDGET) < 1e-9, "总额恰好 12%%（%.4f）" % total)
	_ok(float(b[&"firepower"]) > 1.0 + Rules.BONUS_BUDGET / float(n),
		"专精项拿 1.5 倍份额（%.4f）" % float(b[&"firepower"]))

	rng.seed = 12345
	var again: Dictionary = Rules.variant_bonus([&"firepower"], rng)
	_ok(str(again) == str(b), "同种子 → 同一份加成（联机/回放靠它）")
	var rng2 := RandomNumberGenerator.new()
	rng2.seed = 999
	var b2: Dictionary = Rules.variant_bonus([&"armor"], rng2)
	_ok(b2.has(&"armor"), "换专精则专精必选跟着换（armor）")


# ---------------------------------------------------------------- B1 就地进化

func _t_evolve() -> void:
	# 现有形态：一个 AI 核心 + 侧面装甲 + 一门挂着的炮（后者会被当素材吃掉）
	var core := _rect_def(&"test:drone_v1", 80.0, 80.0, [&"f", &"b", &"l", &"r"])
	core.is_core = true
	core.abilities.append(AbilitiesScript.LearningAI.new())
	var plate := _rect_def(&"test:plate_v1", 20.0, 20.0, [])
	plate.material = ModuleDef.MAT_ARMOR
	var gun := _rect_def(&"test:gun_v1", 20.0, 20.0, [])
	gun.material = ModuleDef.MAT_WEAPON
	var asm = _bake.spawn_component([
		{"def": core, "faction": Types.Faction.PLAYER},
		{"def": plate, "xform": Transform2D(0.0, Vector2(0.0, 50.0)), "faction": Types.Faction.PLAYER},
		{"def": gun, "xform": Transform2D(0.0, Vector2(50.0, 0.0)), "faction": Types.Faction.PLAYER},
	])
	asm.freeze = true
	asm.controller_module = asm.modules[0]
	var ai_entry: Dictionary = AbilitiesScript.LearningAI.of(asm.modules)
	var ai = ai_entry["ability"]
	var ai_mod = ai_entry["module"]
	ai.gain(ai_mod, 42.0)
	_ok(ai.native_uids_of(ai_mod) == [ai_mod.uid], "默认原生体 = 只有自己")

	# 新形态：更大的核心（口径不变）+ 车头鼻锥（把 f 口接管过去）
	var core2 := _rect_def(&"test:drone_v2", 120.0, 120.0, [&"f", &"b", &"l", &"r"])
	core2.is_core = true
	core2.abilities.append(AbilitiesScript.LearningAI.new())
	var nose := _rect_def(&"test:nose_v2", 40.0, 40.0, [&"f"])
	var gun_uid := 0
	for m in asm.modules:
		if m.def.id == &"test:gun_v1":
			gun_uid = m.uid
	var plan := {
		"native_uids": [ai_mod.uid],
		"form": [
			{"def": core2, "xform": Transform2D.IDENTITY},
			{"def": nose, "xform": Transform2D(0.0, Vector2(80.0, 0.0))},
		],
		"consume": [gun_uid],
		"form_id": &"drone_v2",
		"variant_bonus": {&"firepower": 1.09},
	}
	var res: Dictionary = _bake.evolve(asm, plan)
	_ok(bool(res["ok"]), "进化成功（%s）" % String(res["reason"]))
	_ok(asm.modules.size() == 3, "换壳后 3 块（新核心 + 鼻锥 + 留下的装甲），实际 %d" % asm.modules.size())
	var plate_left = null
	for m in asm.modules:
		if m.def.id == &"test:plate_v1":
			plate_left = m
	_ok(plate_left != null, "非素材挂件仍然在车上")
	if plate_left != null:
		_ok(plate_left.local_xform.origin.is_equal_approx(Vector2(0.0, 70.0)),
			"装甲按新口重新吸附（0,70 → %s）" % str(plate_left.local_xform.origin))
		_ok(plate_left.assembly == asm and not plate_left.links.is_empty(),
			"重吸附后重新接上（links 非空）")
	var ai2: Dictionary = AbilitiesScript.LearningAI.of(asm.modules)
	_ok(not ai2.is_empty(), "新形态里找得到学习主体")
	if not ai2.is_empty():
		var m2 = ai2["module"]
		_ok(is_equal_approx(ai2["ability"].xp_of(m2), 42.0), "经验随主体搬家（42.0）")
		_ok((ai2["ability"].native_uids_of(m2) as Array).size() == 2,
			"原生体清单更新成新形态的两块")
		_ok(String(m2.get_state(ai2["ability"].form_key, &"")) == "drone_v2",
			"形态 id 记进状态（%s）" % String(m2.get_state(ai2["ability"].form_key, &"")))
		var bonus: Dictionary = m2.get_state(ai2["ability"].bonus_key, {})
		_ok(absf(float(bonus.get(&"firepower", 0.0)) - 1.09) < 1e-6,
			"随机进化的加成记在同一个状态里（%s）" % str(bonus))
	_ok(asm.controller_module != null and asm.controller_module.def.id == &"test:drone_v2",
		"控制核心重新登记到新形态的核心上")
	_ok(asm.controller_module != null and asm.controller_module.is_live(), "控制核心是活的")
	asm.free()


# ---------------------------------------------------------------- B2 拒绝进化

func _t_refuse() -> void:
	var core := _rect_def(&"test:keep_v1", 80.0, 80.0, [&"f", &"b", &"l", &"r"])
	core.is_core = true
	core.abilities.append(AbilitiesScript.LearningAI.new())
	var asm = _bake.spawn_component([{"def": core, "faction": Types.Faction.PLAYER}])
	asm.freeze = true
	asm.controller_module = asm.modules[0]
	var uid: int = asm.modules[0].uid
	# 新形态少了 b 口 → 拒绝，且**什么都不许改**
	var bad := _rect_def(&"test:keep_v2", 120.0, 120.0, [&"f", &"l", &"r"])
	bad.is_core = true
	var res: Dictionary = _bake.evolve(asm, {
		"native_uids": [uid],
		"form": [{"def": bad, "xform": Transform2D.IDENTITY}],
	})
	_ok(not bool(res["ok"]), "缺端口 → 拒绝进化")
	_ok(String(res["reason"]).contains("缺端口"), "报错说清缺哪些口（%s）" % String(res["reason"]))
	_ok(asm.modules.size() == 1 and asm.modules[0].uid == uid,
		"被拒绝时整车原样不动（模块数与 uid 都没变）")
	asm.free()


# ---------------------------------------------------------------- 工装

func _rect_def(id: StringName, w: float, h: float, port_ids: Array) -> ModuleDef:
	_serial += 1
	var d := ModuleDef.new()
	d.id = id
	d.polygon = ModuleDef.make_rect(w, h)
	d.material = ModuleDef.MAT_MACHINE
	# 口的角度按"前/后/左/右"写在四边中点（位置由 solve_ports 现算）
	var angles := {&"f": 0.0, &"b": 180.0, &"l": 90.0, &"r": 270.0}
	for pid in port_ids:
		d.add_mount_port(pid, float(angles.get(pid, 0.0)))
	d.solve_ports()
	return d


func angle_diff(a: float, b: float) -> float:
	return wrapf(a - b, -PI, PI)


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
