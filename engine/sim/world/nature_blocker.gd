class_name NatureBlocker
extends StaticBody2D

## 可阻挡的 Nature 本体：只有碰撞体，无质量、不可推动。
## 效果归 NatureStack 的 Layer 描述，这里只承担"实体阻挡"。

## 墙体蒙皮：可平铺的工业钢板贴图。只影响观感，方块尺寸与碰撞完全由 `rect` 决定。
const WALL_TEX := preload("res://assets/tex/wall.png")
## 一格贴图覆盖多少世界像素。改这个只改"贴图看起来多大"，不改墙。
const WALL_TILE := 140.0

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


## 分格贴图：按 WALL_TILE 一格一格铺，边缘那一格按剩余尺寸裁 UV。
## 直接拉伸整张图会把钢板纹理拉成条纹，而薄墙（40px 宽）恰好最常见。
func _draw() -> void:
	var h := rect.size * 0.5
	var origin := -h
	var area := rect.size
	var tex_size := Vector2(float(WALL_TEX.get_width()), float(WALL_TEX.get_height()))
	var x := 0.0
	while x < area.x - 0.5:
		var w: float = minf(WALL_TILE, area.x - x)
		var y := 0.0
		while y < area.y - 0.5:
			var hh: float = minf(WALL_TILE, area.y - y)
			var src := Rect2(Vector2.ZERO, tex_size * Vector2(w / WALL_TILE, hh / WALL_TILE))
			draw_texture_rect_region(WALL_TEX,
				Rect2(origin + Vector2(x, y), Vector2(w, hh)), src)
			y += hh
		x += w
	# 外描黑边 + 内侧一圈极淡高光：把"实体阻挡"和背景地面分开
	var r := Rect2(origin, area)
	draw_rect(r, Color(0, 0, 0, 0.85), false, 3.0)
	draw_rect(Rect2(r.position + Vector2(3.0, 3.0), r.size - Vector2(6.0, 6.0)),
		Color(1.0, 1.0, 1.0, 0.07), false, 1.5)
