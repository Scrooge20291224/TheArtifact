class_name NatureStack
extends RefCounted

## Nature overlay 覆盖层级：priority 越大越优先。
## 覆盖是**按属性独立**的：一层只覆盖它自己表达了的属性，
## 没表达的属性继续往下找"最上面一个有该属性的层"。
## 例：激光的伤害层叠在地面上，它没有 blocking 属性，所以不会改变通行。
## area 为空表示全图生效（PlainNature 底层）。

class Layer:
	var id: StringName = &""
	var priority := 0
	## 这三个属性用 null 表示"本层不表达该属性"，查询时被跳过
	var blocking = null
	var friction_multiplier = null
	var damage_dps = null
	var area := PackedVector2Array()

	func covers(p: Vector2) -> bool:
		if area.is_empty():
			return true
		return Geometry2D.is_point_in_polygon(p, area)


var _layers: Array = []


func add_layer(layer: Layer) -> void:
	_layers.append(layer)
	_layers.sort_custom(func(a, b): return a.priority > b.priority)


## 摘掉一层（可破坏墙塌了：它的阻挡层必须一起消失，否则会留下一堵看不见的墙）。
func remove_layer(layer: Layer) -> void:
	_layers.erase(layer)


## 该点最上层的"有这一属性的层"；返回 null 表示没有任何层表达它。
func _top_layer_with(p: Vector2, prop: String) -> Layer:
	for layer in _layers:
		if layer.covers(p) and layer.get(prop) != null:
			return layer
	return null


## 该点最上层（不论属性），仅用于调试展示
func resolve_at(p: Vector2) -> Layer:
	for layer in _layers:
		if layer.covers(p):
			return layer
	return null


func friction_multiplier_at(p: Vector2) -> float:
	var layer := _top_layer_with(p, "friction_multiplier")
	return 1.0 if layer == null else float(layer.friction_multiplier)


## 通行由实体碰撞体承担；这个查询给"非实体阻挡区"和 AI 预留
func blocking_at(p: Vector2) -> bool:
	var layer := _top_layer_with(p, "blocking")
	return false if layer == null else bool(layer.blocking)


func damage_dps_at(p: Vector2) -> float:
	var layer := _top_layer_with(p, "damage_dps")
	return 0.0 if layer == null else float(layer.damage_dps)
