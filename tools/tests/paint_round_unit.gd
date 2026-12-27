extends Node2D

## 【测试工装 · 不属于引擎】EW 49 卡 · 喷涂器 + 油漆弹（DESIGN EW 第 10 条，L3-4）。
##
## 验：
##   P1 内容件：paint_round 是零伤害榴弹带 paint_charge；sprayer 发它；
##   P2 弹体聚合：paint_round 模块 → 装配体 paint_charge 聚合出值；
##   P3 涂装结算：圈内全模块涂上、圈外不碰、非 ACTIVE（WRECK）不碰；
##   P4 构造即检：残血模块涂不上（血量驱动失效由 ew_l2 C1/C2 兜底）。
##
## 用法：godot --headless --path . res://tools/tests/paint_round_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const AssemblyScript = preload("res://engine/sim/body/assembly.gd")
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ArtifactModuleScript = preload("res://engine/sim/body/artifact_module.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const TypesG = preload("res://engine/core/types.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	_t_defs()
	_t_aggregate()
	_t_apply_paint()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _check(cond: bool, name: String) -> void:
	if cond:
		_pass += 1
		print("  [PASS] " + name)
	else:
		_fail += 1
		print("  [FAIL] " + name)


func _def(polygon := PackedVector2Array([Vector2(-26, -17), Vector2(26, -17),
		Vector2(26, 17), Vector2(-26, 17)])) -> ModuleDef:
	var d: ModuleDef = ModuleDefScript.new()
	d.polygon = polygon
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


# ---------------------------------------------------------------- P1 内容件

func _t_defs() -> void:
	var pr = ModuleDefs.get_module(&"core:paint_round")
	_check(pr != null, "油漆弹内容件存在（core:paint_round）")
	if pr == null:
		return
	_check(pr.grenade and pr.gravity > 0.0, "油漆弹是曲射榴弹（受重力积分）")
	_check(pr.explode_dps == 0.0 and pr.explode_impulse == 0.0, "油漆弹零伤害零冲量")
	_check(pr.paint_charge > 0.0, "paint_charge 标记油漆弹")
	_check(pr.explode_radius > 0.0, "油漆弹有涂装圈（半径 %.0f）" % pr.explode_radius)

	var sp = ModuleDefs.get_module(&"core:sprayer")
	_check(sp != null, "喷涂器内容件存在（core:sprayer）")
	if sp == null:
		return
	var bullets: Array = []
	for ab in sp.abilities:
		var b = ab.current_bullet() if ab.has_method("current_bullet") else null
		if b != null:
			bullets.append(b.id)
	_check(bullets.has(&"core:paint_round"),
		"喷涂器发的弹就是油漆弹（got %s）" % str(bullets))


# ---------------------------------------------------------------- P2 弹体聚合

func _t_aggregate() -> void:
	var pr = ModuleDefs.get_module(&"core:paint_round")
	if pr == null:
		return
	var a := _vehicle(Vector2.ZERO, [pr])
	a._rebuild_projectile()
	_check(a.paint_charge > 0.0, "弹体聚合：paint_round 模块把 paint_charge 带到装配体")
	_check(a.is_lob, "聚合后按曲射弹积分（is_lob）")
	var plain := _vehicle(Vector2.ZERO, [_def()])
	plain._rebuild_projectile()
	_check(plain.paint_charge == 0.0, "普通装配体 paint_charge 保持 0")


# ---------------------------------------------------------------- P3/P4 涂装结算

func _t_apply_paint() -> void:
	var sim: ArenaSim = ArenaSimScript.new()
	var pr = ModuleDefs.get_module(&"core:paint_round")

	# 圈内友军：两块满血模块 + 一块 WRECK
	var near := _vehicle(Vector2(80, 0), [_def(), _def()])
	sim.assemblies.append(near)
	var wreck_def: ModuleDef = _def()
	var wreck: ArtifactModule = ArtifactModuleScript.new(wreck_def, 3)
	wreck.state = TypesG.State.WRECK
	near.modules.append(wreck)

	# 圈外友军
	var far := _vehicle(Vector2(5000, 0), [_def()])
	sim.assemblies.append(far)

	# 圈内残血（构造即检涂不上）
	var hurt := _vehicle(Vector2(-70, 0), [_def()])
	var hm: ArtifactModule = hurt.modules[0]
	hm.hp = hm.hp_max * 0.5
	sim.assemblies.append(hurt)

	# 发射方：油漆弹本体（必须有 sim 引用，涂装从它出发）
	var shell := _vehicle(Vector2.ZERO, [pr])
	shell.sim = sim
	sim.assemblies.append(shell)

	var n: int = shell._apply_paint(Vector2.ZERO, pr.explode_radius)
	_check(near.modules[0].is_coated(), "圈内满血模块涂上涂料")
	_check(near.modules[1].is_coated(), "圈内第二块也涂上（全模块口径）")
	_check(not wreck.is_coated(), "WRECK 不涂（非 ACTIVE）")
	_check(not far.modules[0].is_coated(), "圈外不碰")
	_check(not hurt.modules[0].is_coated(), "残血构造即检涂不上（≤90%）")
	_check(n == 3, "涂上块数 = 圈内两块 + 弹体自己（不分敌我口径，实际 %d）" % n)

	# 幂等：再喷一遍不炸不翻倍
	var n2: int = shell._apply_paint(Vector2.ZERO, pr.explode_radius)
	_check(near.modules[0].is_coated(), "重复喷涂幂等（仍有效）")
	_check(n2 == 3, "重复喷涂返回值不变（实际 %d）" % n2)

	# 无 sim 引用不崩
	var orphan := _vehicle(Vector2.ZERO, [pr])
	_check(orphan._apply_paint(Vector2.ZERO, 100.0) == 0, "无 sim 引用安全返回 0")
