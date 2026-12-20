extends Node2D

## 【测试工装 · 不属于引擎】地形高度视觉截图。
## 起一个 arena 加载指定关卡，把相机对准斜坡区域，截图存 PNG——
## 用来眼见为实地确认"地形色带/等高线/崖线真的画出来了"。
##
## 用法（要窗口，不能 --headless）：
##   godot --path . res://tools/tests/terrain/terrain_shot.tscn
## 产物：user://terrain_shot.png

const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

const LEVEL_FILE := "res://tools/tests/terrain/levels/a2_ramp.json"


func _ready() -> void:
	ContentResolver.set_level_file(LEVEL_FILE)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 12:
		await get_tree().physics_frame

	# 相机对准斜坡中段（斜坡 a=(-400,0) 到 (200,0)，中点 (-100,0)）
	var cam := arena.get_viewport().get_camera_2d()
	if cam == null:
		cam = Camera2D.new()
		arena.add_child(cam)
		arena.get_viewport().camera = cam
	cam.position = Vector2(-100.0, 0.0)
	cam.zoom = Vector2(0.55, 0.55)
	arena.queue_redraw()
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw

	var img := get_viewport().get_texture().get_image()
	var out := "user://terrain_shot.png"
	img.save_png(out)
	print("[terrain-shot] 截图 = %s" % ProjectSettings.globalize_path(out))
	print("[terrain-shot] 相机 = %s zoom=%s" % [str(cam.position), str(cam.zoom)])
	ContentResolver.set_level_file("")
	get_tree().quit(0)
