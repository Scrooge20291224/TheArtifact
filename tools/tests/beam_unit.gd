extends Node2D

## 【测试工装 · 不属于引擎】hitscan 光束武器验收（2027-01-01 用户定音，
## 对齐原作引擎的 laser 实现）。
##
## 链路：Zeus/14mm 无壳弹这类超高速武器不走弹体物理——开火瞬间沿瞄准线
## 结算两层 Nature（伤害层 = 超短命高 DoT 束、轨迹层 = 固定世界坐标的
## 无伤害束）。本探针验收：
##   1) 能力解析：zeus/w4_semiauto 的 beam 标记与参数落位；
##   2) 伤害结算：一跳打满预算、剂量带装甲遮挡（穿透挂装甲值，一杆穿一列
##      从遮挡模型涌现——前板满剂量、后模块被前板挡掉 armor/200 份额）；
##   3) 生命周期：伤害束活 interval+ε 恰好一跳、轨迹束活 trail 后析构；
##   4) 武器开火路径：zeus 扳机走 beam_requested，不再生成弹体。
##
## 用法：godot --headless --path . res://tools/tests/beam_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const DamageNatureScript = preload("res://engine/sim/world/damage_nature.gd")
const AssemblyBodyScript = preload("res://engine/sim/body/assembly.gd")
const NatureBlockerScript = preload("res://engine/sim/world/nature_blocker.gd")
const LEVEL_FILE := "res://tools/tests/levels/a1_flat.json"
const LEVEL_ID := &"a1_flat"

var _pass := 0
var _fail := 0


func _ok(ok: bool, msg: String) -> void:
	if ok:
		_pass += 1
		print("PASS  ", msg)
	else:
		_fail += 1
		print("FAIL  ", msg)


## headless 下 step_physics 没有视图层驱动，探针自己推（drag_probe 同款）：
## 能力 tick（武器扳机/冷却）都住在 step_physics 里，不推就永远不开火。
func _frames(n: int) -> void:
	var dt := 1.0 / 60.0
	for i in n:
		await get_tree().physics_frame
		for a in AssemblyBodyScript._all_bodies.duplicate():
			if is_instance_valid(a):
				a.step_physics(dt)


func _beam_natures(root: Node) -> Array:
	var out: Array = []
	var stack: Array = [root]
	while not stack.is_empty():
		var n = stack.pop_back()
		for c in n.get_children():
			stack.push_back(c)
			if c is DamageNatureScript:
				out.append(c)
	return out


func _ready() -> void:
	print("==== hitscan 光束武器验收 ====")
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var combat = sim.combat

	# ---- 1) 能力解析 ----
	var zeus_w = ModuleDefsScript.get_module(&"core:zeus").abilities[0]
	_ok(zeus_w.beam == true, "zeus beam 标记落位")
	_ok(absf(zeus_w.cooldown - 5.0) < 0.001, "zeus 慢充能 cooldown 5.0s（%.2f）" % zeus_w.cooldown)
	_ok(zeus_w.beam_damage > 0.0 and zeus_w.beam_trail > 0.0,
		"zeus 伤害/轨迹参数非零（%.0f / %.2fs）" % [zeus_w.beam_damage, zeus_w.beam_trail])
	_ok(zeus_w.beam_pierce_walls == true and zeus_w.beam_pierce > 1.0,
		"zeus 穿墙束落位（pierce %.1f，隔建筑穿透）" % zeus_w.beam_pierce)
	var semia = ModuleDefsScript.get_module(&"core:w4_semiauto").abilities[0]
	_ok(semia.beam == true and semia.beam_trail < zeus_w.beam_trail,
		"14mm 无壳弹 beam 化、轨迹更短（%.2fs < %.2fs，高射速闪烁）"
		% [semia.beam_trail, zeus_w.beam_trail])
	_ok(semia.beam_pierce_walls == false and absf(semia.beam_pierce - 1.0) < 0.001,
		"14mm 不穿墙、标准遮挡口径（pierce %.1f）" % semia.beam_pierce)

	# ---- 2) 伤害结算：板（armor 80）在前、枪（armor 10）在后，沿 +X 一列 ----
	var plate = ModuleDefsScript.get_module(&"core:m2_plate")
	var gun = ModuleDefsScript.get_module(&"core:m2_missile_gun")
	var target = combat.bake.spawn_component([
		{"def": plate, "xform": Transform2D(0.0, Vector2(120.0, 0.0)), "faction": 2},
		{"def": gun, "xform": Transform2D(0.0, Vector2(180.0, 0.0)), "faction": 2},
	])
	var plate_m = null
	var gun_m = null
	for m in target.modules:
		if m.def == plate:
			plate_m = m
		elif m.def == gun:
			gun_m = m
	_ok(plate_m != null and gun_m != null, "目标装配体两模块落位")
	var plate_hp0: float = plate_m.hp
	var gun_hp0: float = gun_m.hp
	var specs := {"damage": 30.0, "range": 2200.0, "width": 6.0, "trail": 0.5, "color": []}
	combat.on_beam_request(Vector2(-100.0, 0.0), Vector2.RIGHT, specs, null, 1, null, null)
	# 剂量在 ~3 帧后落地（interval 0.05 → 凑满一跳），等 10 帧足够
	await _frames(10)
	# 前板满剂量：正好 30（一次性预算，无帧量化）
	_ok(absf((plate_hp0 - plate_m.hp) - 30.0) < 0.5,
		"前板满剂量（掉了 %.1f ≈ 30，一次性预算无帧量化）" % (plate_hp0 - plate_m.hp))
	# 后模块被前板挡 armor/200（材质修正后的实际装甲值）：正好 30×(1−block)
	var block: float = plate_m.def.armor / 200.0
	_ok(absf((gun_hp0 - gun_m.hp) - 30.0 * (1.0 - block)) < 1.0,
		"后模块穿列剂量（掉了 %.1f ≈ %.1f，被 armor%.1f 板挡 %.0f%%）"
		% [gun_hp0 - gun_m.hp, 30.0 * (1.0 - block), plate_m.def.armor, block * 100.0])

	# ---- 3) 生命周期：伤害束已析构、轨迹束还在 ----
	var natures := _beam_natures(sim)
	var dmg_alive := 0
	var trail_alive := 0
	for d in natures:
		if d.dps > 0.0:
			dmg_alive += 1
		else:
			trail_alive += 1
	_ok(dmg_alive == 0, "伤害束已按 lifetime 析构（存活 %d）" % dmg_alive)
	_ok(trail_alive == 1, "轨迹束存活中（%d）" % trail_alive)
	# 轨迹束固定在世界坐标：位置不随任何东西变
	var trail_node = null
	for d in natures:
		if d.dps <= 0.0:
			trail_node = d
	var trail_pos: Vector2 = trail_node.global_position if trail_node != null else Vector2.ZERO
	await _frames(50)  # 0.5s 轨迹寿命到期
	natures = _beam_natures(sim)
	_ok(natures.is_empty(), "轨迹束到点析构（存活 %d）" % natures.size())
	if trail_node != null and is_instance_valid(trail_node):
		_ok(trail_node.global_position == trail_pos, "轨迹束固定世界坐标不随动")

	# ---- 4) 武器开火路径：zeus 扳机 → beam_requested → 不生成弹体 ----
	var hull = ModuleDefsScript.get_module(&"core:hull_track")
	var launcher = combat.bake.spawn_component([
		{"def": hull, "xform": Transform2D(0.0, Vector2.ZERO), "faction": 1},
		{"def": ModuleDefsScript.get_module(&"core:zeus"),
			"xform": Transform2D(0.0, Vector2(44.0, 0.0)), "faction": 1},
	])
	launcher.global_position = Vector2(-500.0, -300.0)
	var core = launcher.controller_module if launcher.controller_module != null else launcher.modules[0]
	var slot: int = sim.players.claim_slot()
	sim.players.bind_core(core, slot)
	# 目标 2：站在炮口正前方
	var target2 = combat.bake.spawn_component([
		{"def": plate, "xform": Transform2D(0.0, Vector2.ZERO), "faction": 2},
	])
	target2.global_position = Vector2(100.0, -300.0)
	var t2m = target2.modules[0]
	# 穿墙束验收（2027-01-01 用户定音）：弹道中间立一面可破坏墙——
	# 墙吃一份预算但**不挡光束**，墙后的目标照常吃满穿透剂量
	var wall = NatureBlockerScript.new()
	sim.add_child(wall)
	wall.setup(Rect2(-215.0, -360.0, 30.0, 120.0), 20.0, 400.0, 0.0)
	var wall_hp0: float = wall.hp
	var hp0: float = t2m.hp
	var body_count0: int = sim.assemblies.size()
	var f := InputFrame.new()
	f.fire = true
	sim.players.set_frame(slot, f)
	await _frames(10)
	sim.players.set_frame(slot, InputFrame.new())
	_ok(t2m.hp < hp0 - 1.0,
		"zeus 扳机打出光束并命中（hp %.1f → %.1f）" % [hp0, t2m.hp])
	_ok(sim.assemblies.size() == body_count0,
		"光束不开弹体（装配体数 %d → %d）" % [body_count0, sim.assemblies.size()])
	_ok(wall.hp < wall_hp0 and wall.hp > 0.0,
		"穿墙束打墙不拆迁（hp %.0f → %.0f，吃半份预算后残血）"
		% [wall_hp0, wall.hp])

	print("[beam_unit] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
