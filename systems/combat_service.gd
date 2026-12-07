class_name CombatService
extends RefCounted

## 子弹同样是 Artifact：它由 BakeService 烘焙成"单模块装配体"，
## 碰撞、伤害、生命周期全部走装配体那一套，没有专属的子弹类。

var host: Node
var bus = null
var lifecycle = null
var bake = null


func spawn_bullet(
	pos: Vector2,
	dir: Vector2,
	speed: float,
	def: ModuleDef,
	faction: int,
	ignored_assembly = null,
	v_altitude := 0.0
) -> void:
	if bake == null:
		return
	# 一颗子弹 = 一个单模块分量。质量/装甲/血量/跳弹/穿透/寿命都在这个模块定义里
	var asm = bake.spawn_component([{
		"def": def,
		"xform": Transform2D.IDENTITY,
		"faction": faction,
	}])
	if asm == null:
		return
	# ignored 可以是装配体（普通武器，己方 = 本车控制核心），
	# 也可以是 {body, core}（被夺的炮：枪在敌车上，己方却是玩家的核心）。
	var owner_body = null
	var owner_core = null
	if ignored_assembly is Dictionary:
		owner_body = ignored_assembly.get("body")
		owner_core = ignored_assembly.get("core")
	elif ignored_assembly != null and is_instance_valid(ignored_assembly):
		owner_body = ignored_assembly
		owner_core = ignored_assembly.control_core()
	# 不再给整块刚体加碰撞例外：强制对接后敌我同体，整块例外会让焊上来的敌件打不着。
	# 只把出膛点推到本车轮廓之外，之后一切交给物理与"按模块查己方"的伤害判定。
	var start := pos
	if owner_body != null and is_instance_valid(owner_body):
		start = _clear_of_body(owner_body, pos, dir.normalized(), 120.0, owner_core)
		asm.ignore_core = owner_core
	asm.position = start
	# 例外：出生初始化。之后一切由物理引擎和碰撞规则接管
	asm.linear_velocity = dir.normalized() * speed
	# 出生当帧就可能接触（炮口埋在别的刚体里），必须把"上一帧速度"同步成出膛速度，
	# 否则第一次撞击按 0 相对速度结算，伤害恒为 0。
	asm.prime_motion()
	# 榴弹的竖直初速：高度不参与 2D 物理，只能从这里注入弹体，由它自己积分
	if v_altitude != 0.0 and asm.has_altitude:
		asm.v_altitude = v_altitude
	if bus != null:
		bus.assembly_spawned.emit(asm)


## 武器能力的广播入口：总线上收到"要开火"就生成子弹。
func on_bullet_request(pos, dir, speed, def, faction, ignored, v_altitude) -> void:
	spawn_bullet(pos, dir, speed, def, faction, ignored, v_altitude)


## 沿开火方向找第一个"不在己方模块轮廓内"的点。
## 炮口常常埋在车体里（车顶炮），不给例外就会一出生撞自己的车；
## 但整块例外又会让焊上来的敌件打不着——所以只把**自己人**的轮廓算进去，
## 敌件（写入权不是 ignore_core 的模块）不算遮挡，子弹可以直接从它身上开始。
func _clear_of_body(body, from: Vector2, dir: Vector2, max_dist: float, friendly_core) -> Vector2:
	if dir.length_squared() < 0.0001:
		return from
	var p := from
	var walked := 0.0
	while walked <= max_dist:
		if not _point_in_friendly(body, p, friendly_core):
			return p
		p += dir * 4.0
		walked += 4.0
	return p


func _point_in_friendly(body, world_p: Vector2, friendly_core) -> bool:
	var local_p: Vector2 = body.to_local(world_p)
	for m in body.modules:
		if m.def == null or m.def.polygon.is_empty():
			continue
		if friendly_core != null and body.signal_source(m) != friendly_core:
			continue
		var mp: Vector2 = m.local_xform.affine_inverse() * local_p
		if Geometry2D.is_point_in_polygon(mp, m.def.polygon):
			return true
	return false
