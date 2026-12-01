class_name NatureBlocker
extends StaticBody2D

## 可阻挡的 Nature 本体：只有碰撞体，无质量、不可推动。
## 效果归 NatureStack 的 Layer 描述，这里只承担"实体阻挡"。

var rect := Rect2()
## 装甲：决定子弹能不能打穿。墙有不代表会被摧毁（Nature 目前不可破坏），
## 只是"装甲够高的弹穿不过去，会被挡下来"。以后出可破坏 Nature 时，这个值同时当它的硬度。
var armor := 20.0


func setup(p_rect: Rect2, p_armor := 20.0) -> void:
	rect = p_rect
	armor = p_armor
	position = p_rect.get_center()
	collision_layer = Types.LAYER_NATURE
	collision_mask = 0
	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = p_rect.size
	cs.shape = shape
	add_child(cs)
	queue_redraw()


func polygon() -> PackedVector2Array:
	var h := rect.size * 0.5
	return PackedVector2Array([
		Vector2(-h.x, -h.y),
		Vector2(h.x, -h.y),
		Vector2(h.x, h.y),
		Vector2(-h.x, h.y),
	])


func _draw() -> void:
	draw_colored_polygon(polygon(), Color(0.12, 0.12, 0.15))
