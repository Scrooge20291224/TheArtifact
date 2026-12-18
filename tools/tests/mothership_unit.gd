extends Node2D

## 【测试工装 · 不属于引擎】W0 船体契约单测（DESIGN §25.11 ③④）。
##
## 测的是"船体件与普通模块不一样的那四条规则"，不是某一关的摆场：
##   1) 墙：有碰撞、不能通行；结构血量打空 → **就地变地板**（不析构、不换对象）；
##      "就地"是实例状态，**定义不许被回写**——同一定义的其它墙必须照旧挡人。
##   2) 地板：无碰撞、可通行、**不吃动能伤害**。
##   3) 地板：被范围伤害（爆炸/激光）把结构血量扣空 → 析构。
##   4) Contain：墙代理被装件的能力；被装件不进 modules、不计质量、不生成形状；
##      墙破成地板后，能力随形态一起失效。
##
## 用法：godot --headless --path . res://tools/tests/mothership_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")

const STEP := 1.0 / 60.0

## 计数能力：只用来证明"墙代理的确实是被装件的能力"。
class CountingAbility extends ModuleAbility:
	var ticks := 0

	func tick(_body, _module, _delta: float) -> void:
		ticks += 1


## 正向探针：在能力里读"这个模块的正向"，和真实武器/炮塔用的是同一条式子
## （`body.global_transform * module.local_xform` 的 +X）。
class ForwardProbe extends ModuleAbility:
	var forward := Vector2.ZERO
	var ticks := 0

	func tick(body, module, _delta: float) -> void:
		var xf: Transform2D = body.global_transform * module.local_xform
		forward = xf.basis_xform(Vector2.RIGHT).normalized()
		ticks += 1


var _pass := 0
var _fail := 0
var _bake = null
var _life = null


func _ready() -> void:
	print("[test] W0 船体契约 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var bus := EventBusScript.new()
	_life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = _life
	_life.bake_ref = weakref(_bake)

	await _t_wall_breaks_to_floor()
	await _t_floor_ignores_kinetic()
	await _t_floor_dies_to_area()
	await _t_contain_proxies_ability()
	await _t_gun_mount_forward()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## ① 墙 → 地板：不析构、碰撞形状当场消失，而且**只影响这一块**。
func _t_wall_breaks_to_floor() -> void:
	var shared := _wall_def(Vector2(200.0, 80.0))
	var asm := _spawn(shared)
	var other := _spawn(shared)
	await get_tree().physics_frame
	var m = asm.modules[0]
	_ok(m.blocks_movement and not m.is_passable(), "墙：有碰撞、不能通行")
	_ok(_shape_count(asm) == 1, "墙生成了 1 个碰撞形状")
	var hp0: float = m.hp
	_life.damage(asm, m, hp0, Types.DMG_KINETIC)
	_ok(m.state == Types.State.ACTIVE and m.hp > 0.0, "结构血量打空不析构（墙不消失）")
	_ok(not m.blocks_movement and m.is_passable(), "墙被打穿 → 就地变地板")
	await get_tree().physics_frame
	_ok(_shape_count(asm) == 0, "变地板后碰撞形状消失（重烘生效）")
	_ok(not shared.no_collision and other.modules[0].blocks_movement,
		"同一定义的其它墙照旧挡人（定义没被回写）")
	# 变性后的地板再吃一次范围伤害就该散架——"破门容易、拆船难"。
	_life.damage(asm, m, m.hp + 1.0, Types.DMG_AREA)
	_ok(m.state == Types.State.DESTROYED, "变性后的地板被范围伤害打空 → 析构")


## ② 地板不吃动能伤害。
func _t_floor_ignores_kinetic() -> void:
	var asm := _spawn(_floor_def(Vector2(200.0, 200.0)))
	await get_tree().physics_frame
	var m = asm.modules[0]
	var hp0: float = m.hp
	_ok(m.is_passable() and not m.blocks_movement, "地板：可通行、无碰撞")
	_ok(_shape_count(asm) == 0, "地板不生成碰撞形状")
	_life.damage(asm, m, hp0 * 10.0, Types.DMG_KINETIC)
	_ok(m.hp == hp0 and m.state == Types.State.ACTIVE, "地板完全不吃动能伤害")


## ③ 地板怕炸：范围伤害扣空结构血量照样析构。
func _t_floor_dies_to_area() -> void:
	var asm := _spawn(_floor_def(Vector2(200.0, 200.0)))
	await get_tree().physics_frame
	var m = asm.modules[0]
	_life.damage(asm, m, m.hp * 0.5, Types.DMG_AREA)
	_ok(m.state == Types.State.ACTIVE, "范围伤害没打空时地板还活着")
	_life.damage(asm, m, m.hp + 1.0, Types.DMG_AREA)
	_ok(m.state == Types.State.DESTROYED, "范围伤害打空结构血量 → 地板析构")


## ④ Contain：能力代理 + 物理参数不参与 + 形态消失后能力跟着消失。
func _t_contain_proxies_ability() -> void:
	var turret := ModuleDef.new()
	turret.id = &"test:contain_turret"
	turret.polygon = ModuleDef.make_rect(28.0, 20.0)
	turret.mass = 999.0
	var counter := CountingAbility.new()
	turret.abilities.append(counter)

	var asm = _bake.spawn_component([
		{"def": _wall_def(Vector2(200.0, 80.0)), "contain": turret},
		# 2026-12-19 起"游离体不工作"（§25.18 结构闸）：能力要跑，链路根必须是一颗活核，
		# 所以这里补一颗核把这块墙变成"一台车"，与真实母舰（舰桥核心）同形。
		{"def": _core_def(), "xform": Transform2D(0.0, Vector2(120.0, 0.0))},
	])
	await get_tree().physics_frame
	var wall = asm.modules[0]
	_ok(asm.modules.size() == 2, "被装件不进 modules（墙 + 核两块，被装件不在里面）")
	_ok(asm.mass < 100.0, "被装件的质量没进母舰（%.2f）" % asm.mass)
	_ok(_shape_count(asm) == 2, "只有墙和核自己生成碰撞形状")
	var entry = _find_ability(asm, counter)
	_ok(entry != null and entry["module"].def == turret, "墙代理出了被装件自己的能力")
	_ok(entry != null and entry["module"].local_xform == wall.local_xform,
		"被装件的位姿同步到宿主（炮口长在墙上）")
	asm.step_physics(STEP)
	_ok(counter.ticks > 0, "代理的能力真的在跑（本帧 tick %d 次）" % counter.ticks)
	# 墙破成地板：功能没了，代理也就该消失——不需要额外的注销逻辑。
	_life.damage(asm, wall, wall.hp, Types.DMG_KINETIC)
	await get_tree().physics_frame
	_ok(_find_ability(asm, counter) == null, "墙变地板后不再代理能力")


## ⑤ 炮基座：Contain 里的炮按**基座正向**求值（不是它自己的朝向，也不是车头方向）。
func _t_gun_mount_forward() -> void:
	var probe := ForwardProbe.new()
	var cannon := ModuleDef.new()
	cannon.id = &"test:cannon"
	cannon.polygon = ModuleDef.make_rect(40.0, 12.0)
	cannon.barrel_len = 26.0
	cannon.barrel_width = 6.0
	cannon.abilities.append(probe)

	# 外装甲贴在船的上侧：基座正向朝上（-Y）。
	# 同样补一颗核：游离体（没有活核根）的能力整条不跑（§25.18 结构闸）。
	var asm = _bake.spawn_component([
		{
			"def": _gun_mount_def(Vector2(160.0, 80.0)),
			"xform": Transform2D(0.0, Vector2(0.0, -860.0)),
			"forward": Vector2.UP,
			"contain": cannon,
		},
		{"def": _core_def(), "xform": Transform2D(0.0, Vector2(100.0, -860.0))},
	])
	await get_tree().physics_frame
	var mount = asm.modules[0]
	_ok(mount.mount_forward.is_equal_approx(Vector2.UP), "炮基座记住自己的正向（朝上）")
	_ok(mount.contain != null
		and is_equal_approx(mount.contain.local_xform.get_rotation(), Vector2.UP.angle()),
		"被装的炮按基座正向对齐（局部旋转 = -90°）")
	asm.step_physics(STEP)
	_ok(probe.ticks > 0 and probe.forward.is_equal_approx(Vector2.UP),
		"炮在能力里读到的正向 = 基座正向（%s）" % str(probe.forward))
	# 整船转 90°：炮的正向跟着整船转，仍然等于"基座正向的世界朝向"。
	# Godot 的 +90° 是顺时针（y 向下），所以"朝上"转到"朝右"。
	asm.global_rotation = PI * 0.5
	await get_tree().physics_frame
	asm.step_physics(STEP)
	_ok(probe.forward.is_equal_approx(Vector2.RIGHT),
		"整船转向后正向跟着转（%s）" % str(probe.forward))


# ---------------------------------------------------------------- 工装


func _wall_def(wh: Vector2) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:hull_wall"
	d.hull = true
	d.no_collision = false
	d.polygon = ModuleDef.make_rect(wh.x, wh.y)
	d.material = ModuleDef.MAT_ARMOR
	return d


## 测试用的核：只为把"一块墙"变成"一台车"（§25.18 结构闸：链路根必须是活核）。
func _core_def() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:hull_core"
	d.polygon = ModuleDef.make_rect(40.0, 40.0)
	d.mass = 1.0
	d.hp = 50.0
	d.is_core = true
	return d


## 炮基座定义：外装甲（Hull 的子类），带独立正向。
func _gun_mount_def(wh: Vector2) -> ModuleDef:
	var d := _wall_def(wh)
	d.id = &"test:hull_gun_mount"
	d.gun_mount = true
	return d


## 地板定义：可通行的船体件（`no_collision`）。豁免件，质量/血量按这里写的算。
func _floor_def(wh: Vector2) -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"test:hull_floor"
	d.hull = true
	d.no_collision = true
	d.polygon = ModuleDef.make_rect(wh.x, wh.y)
	d.material = ModuleDef.MAT_FRAME
	d.mass = 5.0
	d.hp = 200.0
	d.surface_grip = 900.0
	return d


func _spawn(def: ModuleDef) -> AssemblyBody:
	return _bake.spawn_component([{"def": def}])


## 本刚体当前注册的碰撞形状数（包含形状 + 退出形状都应该跟着重烘）。
func _shape_count(asm) -> int:
	var n := 0
	for oid in asm.get_shape_owners():
		n += asm.shape_owner_get_shape_count(oid)
	return n


func _find_ability(asm, ability):
	for e in asm.abilities:
		if e["ability"] == ability:
			return e
	return null


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
