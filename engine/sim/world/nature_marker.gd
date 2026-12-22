class_name NatureMarker
extends Node2D

## 纯标记型 Nature：没有碰撞体、不挡视线、不产生任何力学效果，
## 只在地图上画一块"这里是什么"的区域。
##
## 目前唯一的用途是**出生点**（playerSpawn Nature）：关卡加载时把玩家放到它的正中，
## 然后按模式决定要不要把它析构掉——故事局"用掉一个出生点"，
## 训练局留着，方便反复重开时仍然有地方可站。
##
## 效果（挡不挡、磨不磨、看不看得见）全部由材质描述，见 nature_materials.json。

var rect := Rect2()
var visual: Dictionary = {}
## 出生点类型（"player" …）。空字符串 = 单纯标记。
var tag := ""
## 这块标记用的材质 id：析构判定要回查材质（同样的"拆不拆"规则写在材质里）。
var material_id := &""


func setup(p_rect: Rect2, p_visual: Dictionary, p_tag := "", p_material := &"") -> void:
	rect = p_rect
	visual = p_visual
	tag = p_tag
	material_id = p_material
	position = p_rect.get_center()
	queue_redraw()


func _draw() -> void:
	var h := rect.size * 0.5
	var r := Rect2(-h, rect.size)
	var fill: Color = visual.get("fill", Color(0, 0, 0, 0))
	var border: Color = visual.get("border", Color(0, 0, 0, 0))
	var highlight: Color = visual.get("highlight", Color(0, 0, 0, 0))
	if fill.a > 0.0:
		draw_rect(r, fill, true)
	if border.a > 0.0:
		draw_rect(r, border, false, 3.0)
	if highlight.a > 0.0:
		var inner := Rect2(r.position + Vector2(7.0, 7.0), r.size - Vector2(14.0, 14.0))
		if inner.size.x > 0.0 and inner.size.y > 0.0:
			draw_rect(inner, highlight, false, 2.0)
