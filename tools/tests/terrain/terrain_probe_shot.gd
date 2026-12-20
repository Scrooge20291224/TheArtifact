extends Node2D

## 【测试工装 · 不属于引擎】地形数值探针独立截图。
## 建 NatureStack 斜坡 + TerrainProbe，把鼠标 warp 到坡中点，截图确认读数面板。
## 用法（要窗口）：godot --path . --resolution 1280x720 res://tools/tests/terrain/terrain_probe_shot.tscn
## 产物：user://terrain_probe_shot.png

const NatureStackScript = preload("res://engine/sim/world/nature_stack.gd")
const TerrainProbeScript = preload("res://engine/view/terrain_probe.gd")

var _stack


func _ready() -> void:
	_stack = NatureStackScript.new()
	var plain := NatureStackScript.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	_stack.add_layer(plain)
	var ramp := NatureStackScript.Layer.new()
	ramp.id = &"ramp"
	ramp.priority = 5
	ramp.height = {"kind": "ramp", "a": [-300, 0], "dir": [1, 0], "L": 400, "H": 180}
	ramp.area = PackedVector2Array([
		Vector2(-400, -300), Vector2(200, -300),
		Vector2(200, 300), Vector2(-400, 300),
	])
	_stack.add_layer(ramp)

	var probe := TerrainProbeScript.new()
	add_child(probe)
	probe.setup(_stack)

	# 鼠标放到坡中点世界坐标 (−100, 0)：对应视口中心附近
	var cam := Camera2D.new()
	cam.position = Vector2(-100.0, 0.0)
	add_child(cam)
	Input.warp_mouse(get_viewport().size * 0.5)
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw

	var img := get_viewport().get_texture().get_image()
	var out := "user://terrain_probe_shot.png"
	img.save_png(out)
	print("[terrain-probe-shot] 截图 = %s" % ProjectSettings.globalize_path(out))
	get_tree().quit(0)
