class_name ModuleDef
extends RefCounted

## 模块定义（数据层）。只描述"是什么"，不持有任何运行时状态。

class ThrusterSpec:
	var offset := Vector2.ZERO
	var direction := Vector2.RIGHT
	var max_force := 0.0
	var side := Types.Side.LEFT
	var reverse := false

	func _init(
		p_offset: Vector2,
		p_direction: Vector2,
		p_force: float,
		p_side: int,
		p_reverse := false
	) -> void:
		offset = p_offset
		direction = p_direction.normalized()
		max_force = p_force
		side = p_side
		reverse = p_reverse

var id: StringName = &""
var polygon := PackedVector2Array()
var mass := 1.0
var grip := 0.0
var hp := 10.0
var is_core := false
var color := Color(0.62, 0.62, 0.68)
var sprite_path := ""
var thrusters: Array[ThrusterSpec] = []


static func make_rect(w: float, h: float) -> PackedVector2Array:
	var hw := w * 0.5
	var hh := h * 0.5
	return PackedVector2Array([
		Vector2(-hw, -hh),
		Vector2(hw, -hh),
		Vector2(hw, hh),
		Vector2(-hw, hh),
	])


func add_thruster(
	offset: Vector2,
	direction: Vector2,
	force: float,
	side: int,
	reverse := false
) -> ModuleDef:
	thrusters.append(ThrusterSpec.new(offset, direction, force, side, reverse))
	return self
