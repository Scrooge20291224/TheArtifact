extends Node2D

## 【测试工装 · 不属于引擎】地形视觉层独立截图。
## 不加载 arena（避开内容关/黑幕干扰），直接建 NatureStack + 斜坡层 + TerrainView，
## 把高度画出来截图——确定性验证"色带/等高线/崖线真的画对了"。
##
## 用法（要窗口）：godot --path . res://tools/tests/terrain/terrain_view_shot.tscn
## 产物：user://terrain_view_shot.png

const NatureStackScript = preload("res://engine/sim/world/nature_stack.gd")
const TerrainViewScript = preload("res://engine/view/terrain_view.gd")

var _view  # TerrainView
var _stack  # NatureStack


func _ready() -> void:
	# 造一条斜坡：a=(-400,0) dir=(1,0) L=600 H=60，和 a2_ramp 关卡同参
	_stack = NatureStackScript.new()
	var plain := NatureStackScript.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	_stack.add_layer(plain)
	var ramp := NatureStackScript.Layer.new()
	ramp.id = &"ramp"
	ramp.priority = 5
	ramp.height = {"kind": "ramp", "a": [-400, 0], "dir": [1, 0], "L": 600, "H": 60}
	# 斜坡只在 rect 内生效（关卡加载器也是这么设 area 的），否则会无限延伸
	ramp.area = PackedVector2Array([
		Vector2(-400, -300), Vector2(200, -300),
		Vector2(200, 300), Vector2(-400, 300),
	])
	_stack.add_layer(ramp)

	_view = TerrainViewScript.new()
	# 相机对准斜坡中心（-100,0），放大到斜坡铺满画面
	var cam := Camera2D.new()
	cam.position = Vector2(-100.0, 0.0)
	cam.zoom = Vector2(1.6, 1.6)
	add_child(cam)
	# 用自绘触发：把 draw_into 委托给本节点
	z_index = 0
	queue_redraw()
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw

	var img := get_viewport().get_texture().get_image()
	var out := "user://terrain_view_shot.png"
	img.save_png(out)
	print("[terrain-view-shot] 截图 = %s" % ProjectSettings.globalize_path(out))
	get_tree().quit(0)


func _draw() -> void:
	if _view != null and _stack != null:
		_view.draw_into(self, _stack)
	# 画个坐标参照：斜坡起止点 + 网格线
	draw_line(Vector2(-400, -50), Vector2(-400, 50), Color(0, 1, 0), 2.0)
	draw_line(Vector2(200, -50), Vector2(200, 50), Color(1, 0, 0), 2.0)
