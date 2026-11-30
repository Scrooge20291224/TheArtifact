class_name DemoDefs
extends RefCounted

## 重制版 demo 用的模块定义。对称四推进器布局：
## 左/右舷各一组主推(+X)与反推(-X)，故意不对称就会偏航。

const PLAYER_THRUST := 620.0
const MINOTAUR_THRUST := 260.0


static func player_hull() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"player_hull"
	d.polygon = ModuleDef.make_rect(52.0, 34.0)
	d.mass = 2.0
	d.grip = 800.0
	d.hp = 80.0
	d.is_core = true
	d.color = Color(0.30, 0.58, 0.95)
	_add_four_thrusters(d, PLAYER_THRUST, 15.0)
	return d


static func minotaur() -> ModuleDef:
	var d := ModuleDef.new()
	d.id = &"minotaur"
	d.polygon = ModuleDef.make_rect(30.0, 30.0)
	d.mass = 1.2
	d.grip = 180.0
	d.hp = 12.0
	d.is_core = true
	d.color = Color(0.75, 0.28, 0.24)
	d.sprite_path = "res://minotaur-svgrepo-com.svg"
	_add_four_thrusters(d, MINOTAUR_THRUST, 12.0)
	return d


static func _add_four_thrusters(d: ModuleDef, force: float, half_h: float) -> void:
	d.add_thruster(Vector2(0, -half_h), Vector2.RIGHT, force, Types.Side.LEFT)
	d.add_thruster(Vector2(0, half_h), Vector2.RIGHT, force, Types.Side.RIGHT)
	d.add_thruster(Vector2(0, -half_h), Vector2.LEFT, force * 0.8, Types.Side.LEFT, true)
	d.add_thruster(Vector2(0, half_h), Vector2.LEFT, force * 0.8, Types.Side.RIGHT, true)
