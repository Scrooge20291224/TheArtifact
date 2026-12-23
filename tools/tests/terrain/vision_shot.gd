extends Node2D

## 【测试工装 · 不属于引擎】视线/黑幕截图：加载 c_sight 关卡（坑形高台），
## 把玩家放到台面上、相机对准坑，等黑幕算完截图存 PNG。
## 用途：肉眼验证"近处被崖沿挡住、越过崖沿远处重新亮起"这条判据的画面对不对。
##
## 用法（要窗口，不能 --headless）：
##   godot --path . res://tools/tests/terrain/vision_shot.tscn
## 环境变量（可选）：EYE="x,y" 玩家车心位置；ZOOM=0.55；OUT=vision_shot.png
## 产物：user://vision_shot.png

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const GameSession = preload("res://game/scenes/game_session.gd")

const LEVEL_FILE := "res://tools/tests/terrain/levels/c_sight.json"


func _ready() -> void:
	ContentResolver.set_level_file(LEVEL_FILE)
	GameSession.external_file = LEVEL_FILE
	GameSession.level_id = &"c_sight"
	var view = ArenaViewScene.instantiate()
	add_child(view)
	for i in 10:
		await get_tree().physics_frame
	var sim = view.get("sim")
	var p = sim.get("player_assembly")
	if p == null:
		print("[vision-shot] c_sight 关卡加载失败")
		get_tree().quit(1)
		return
	# 默认：台面上、坑南侧 150px，车头朝北（正对坑）
	var eye_env := OS.get_environment("EYE")
	var pos := Vector2(75.0, 400.0)
	if not eye_env.is_empty():
		var parts := eye_env.split(",")
		pos = Vector2(float(parts[0]), float(parts[1]))
	p.position = pos
	# ROT = 车头朝向（度，屏幕坐标系：0=东、-90=北、180=西、90=南）
	var rot := float(OS.get_environment("ROT")) if not OS.get_environment("ROT").is_empty() else -90.0
	p.rotation = deg_to_rad(rot)
	var zoom := float(OS.get_environment("ZOOM")) if not OS.get_environment("ZOOM").is_empty() else 0.55
	var cam := view.get_viewport().get_camera_2d()
	if cam == null:
		cam = Camera2D.new()
		view.add_child(cam)
		view.get_viewport().camera = cam
	cam.position = pos
	cam.zoom = Vector2(zoom, zoom)
	# 等黑幕首算 + 画面稳定
	for i in 30:
		await get_tree().physics_frame
	if OS.get_environment("FOG_OFF") == "1":
		view.get("_vision").set("fog_enabled", false)
		for i in 4:
			await get_tree().physics_frame
	cam.position = pos
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var fname := OS.get_environment("OUT")
	if fname.is_empty():
		fname = "vision_shot.png"
	var out := "user://" + fname
	img.save_png(out)
	print("[vision-shot] 车心=%s 相机=%s zoom=%.2f → %s"
		% [str(pos), str(cam.position), zoom, ProjectSettings.globalize_path(out)])
	# 诊断：黑幕用的眼、射线数、四个正方向射线的可见区间
	var fog = view.get("_vision").get("fog")
	print("[vision-shot] fog.eye=%s radius=%.0f dirs=%d"
		% [str(fog.eye), fog.radius, fog.dirs.size()])
	for label in [["北", -PI * 0.5], ["东", 0.0], ["南", PI * 0.5], ["西", PI]]:
		var bi := -1
		var bd := INF
		for i in fog.dirs.size():
			var dd := absf(angle_difference((fog.dirs[i] as Vector2).angle(), float(label[1])))
			if dd < bd:
				bd = dd
				bi = i
		if bi >= 0:
			print("[vision-shot] %s向 dir=%s reach=%.0f spans=%s"
				% [String(label[0]), str(fog.dirs[bi]), fog.reach[bi], str(fog.spans[bi])])
	print("[vision-shot] 玩家世界位置=%s 屏幕中心=%s"
		% [str(p.global_position), str(cam.get_screen_center_position())])
	print("[vision-shot] 三角形=%d 露头目标=%d" % [fog.last_tri_count,
		view.get("_vision").get("_exposed").size()])
	ContentResolver.set_level_file("")
	GameSession.external_file = ""
	get_tree().quit(0)
