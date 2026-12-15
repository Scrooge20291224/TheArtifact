extends Node2D

## 玩家出生点（DESIGN §25.13）：**只是一个位置标记**。
##
## 它不生成玩家、不参与物理、不进 `NatureStack`、也**不会自己析构**：
## 生不生成玩家、生成之后要不要把这块标记拆掉，全是引擎（arena / LevelLoader）的决定。
## 这里只负责两件事：报出自己的矩形/中心，以及把位置画出来给人看。
##
## 为什么单独一个类：这张标记会被"战略打击观测"这类视角跳过（那里没有玩家），
## 但它本身不该知道这些规则——否则"哪里会出生玩家"和"这一局要不要玩家"就纠缠在一起了。

var rect := Rect2()
var visual: Dictionary = {}
## 出生点类型（`player`）
var spawn_tag := ""
## 来源材质 id（引擎按模式判断要不要拆标记时用）
var material_id := &""


func setup(p_rect: Rect2, p_visual: Dictionary = {}, p_tag := "player",
		p_material := &"") -> void:
	rect = p_rect
	visual = p_visual
	spawn_tag = p_tag
	material_id = p_material
	position = p_rect.get_center()
	queue_redraw()


## 画法与其它 marker 同一套 visual 字段：填充 + 描边 + 内缩高光 + 文字。
## 不画任何物理轮廓——它本来就不挡路。
func _draw() -> void:
	var half := rect.size * 0.5
	var r := Rect2(-half, rect.size)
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
	var text := "玩家出生点"
	var font := ThemeDB.fallback_font
	var size := 13
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	var color := Color(0.70, 0.92, 1.0, 0.9) if border.a <= 0.0 else border.lightened(0.3)
	draw_string(font, Vector2(-w * 0.5, 0.5), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)
