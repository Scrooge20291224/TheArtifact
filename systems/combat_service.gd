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
	asm.position = pos
	# 例外：出生初始化。之后一切由物理引擎和碰撞规则接管
	asm.linear_velocity = dir.normalized() * speed
	# 榴弹的竖直初速：高度不参与 2D 物理，只能从这里注入弹体，由它自己积分
	if v_altitude != 0.0 and asm.has_altitude:
		asm.v_altitude = v_altitude
	# 刚出膛时别被自己的载具挡住
	if ignored_assembly != null and is_instance_valid(ignored_assembly):
		asm.add_collision_exception_with(ignored_assembly)
	if bus != null:
		bus.assembly_spawned.emit(asm)


## 武器能力的广播入口：总线上收到"要开火"就生成子弹。
func on_bullet_request(pos, dir, speed, def, faction, ignored, v_altitude) -> void:
	spawn_bullet(pos, dir, speed, def, faction, ignored, v_altitude)
