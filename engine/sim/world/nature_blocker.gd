class_name NatureBlocker
extends StaticBody2D

## 可阻挡的 Nature 本体：只有碰撞体，无质量、不可推动。
## 效果归 NatureStack 的 Layer 描述，这里只承担"实体阻挡"。

const TerrainRules = preload("res://engine/sim/rules/terrain_rules.gd")

## 墙体蒙皮：可平铺的工业钢板贴图。只影响观感，方块尺寸与碰撞完全由 `rect` 决定。
const WALL_TEX := preload("res://assets/tex/wall.png")
## 一格贴图覆盖多少世界像素。改这个只改"贴图看起来多大"，不改墙。
const WALL_TILE := 140.0

var rect := Rect2()
## 装甲：决定子弹能不能打穿（穿甲够的弹直接穿过去，而不是啃墙）。
var armor := 20.0
## 耐久：>0 才是**可破坏墙**，爆炸能把它炸塌；0（默认）= 不可破坏（场地边界、脚本墙）。
## 单位与模块血量同一套：一次爆炸对墙的伤害 = dps × 寿命 × 距离衰减。
var max_hp := 0.0
var hp := 0.0
## 墙的满高（DESIGN §760）：墙也是 nature，有高度。可损墙随血量缩放。
## 0 = 不表达高度（普通边界墙，只挡不占高度维度）。
var max_height := 0.0

## 墙被炸塌时发一次（持久化靠"这面墙还在不在"判断，信号只给需要即时反馈的地方）。
signal destroyed(blocker)
## 墙高变化（受击掉血）时发一次：mount 的 height layer 据此刷新高度。
signal height_changed(new_height: float)


func setup(p_rect: Rect2, p_armor := 20.0, p_hp := 0.0, p_max_height := 0.0) -> void:
	rect = p_rect
	armor = p_armor
	max_hp = maxf(p_hp, 0.0)
	hp = max_hp
	max_height = maxf(p_max_height, 0.0)
	position = p_rect.get_center()
	collision_layer = Types.LAYER_NATURE
	collision_mask = 0
	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = p_rect.size
	cs.shape = shape
	add_child(cs)
	queue_redraw()


func destructible() -> bool:
	return max_hp > 0.0


## 当前墙高：统一走 TerrainRules 纯函数（§760），与地形高度同一套顶面语义。
func current_height() -> float:
	return TerrainRules.wall_height_at(max_height, hp, max_hp)


## 吃一次爆炸伤害。不可破坏的墙直接忽略。
func take_damage(amount: float) -> void:
	if max_hp <= 0.0 or amount <= 0.0 or hp <= 0.0:
		return
	hp = maxf(hp - amount, 0.0)
	queue_redraw()
	if max_height > 0.0:
		height_changed.emit(current_height())
	if hp <= 0.0:
		destroyed.emit(self)
		queue_free()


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
	# 可破坏墙受损后整体压暗：不用裂纹贴图也能一眼看出"这面墙快塌了"
	if max_hp > 0.0 and hp < max_hp:
		var hurt := 1.0 - hp / max_hp
		draw_rect(r, Color(0.06, 0.03, 0.02, 0.55 * hurt), true)
