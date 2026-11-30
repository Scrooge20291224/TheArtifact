class_name NatureStack
extends RefCounted

## Nature overlay 覆盖层级：priority 越大越优先，且独占——命中即返回，不与下层叠加。
## area 为空表示全图生效（PlainNature 底层）。

class Layer:
	var id: StringName = &""
	var priority := 0
	var blocking := false
	var friction_multiplier := 1.0
	var area := PackedVector2Array()

	func covers(p: Vector2) -> bool:
		if area.is_empty():
			return true
		return Geometry2D.is_point_in_polygon(p, area)

var _layers: Array = []


func add_layer(layer: Layer) -> void:
	_layers.append(layer)
	_layers.sort_custom(func(a, b): return a.priority > b.priority)


func resolve_at(p: Vector2) -> Layer:
	for layer in _layers:
		if layer.covers(p):
			return layer
	return null


func friction_multiplier_at(p: Vector2) -> float:
	var layer := resolve_at(p)
	if layer == null:
		return 1.0
	return layer.friction_multiplier
