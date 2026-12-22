extends Node2D

## 【测试工装 · 不属于引擎】A5c 砖墙黑幕截图：实拍"砖缝漏视线"现象。
## 起一个 arena 加载 a5c_brick_wall 关卡，相机对准玩家与墙之间，
## 等黑幕算完截图存 PNG。要窗口，不能 --headless：
##   godot --path . res://tools/tests/terrain/fog_shot.tscn
## 产物：user://fog_shot.png

const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

const LEVEL_FILE := "res://tools/tests/terrain/levels/a5c_brick_wall.json"


## 世界坐标标记层（排查用）：z=200 压在黑幕之上。
class MarkerLayer extends Node2D:
	func _draw() -> void:
		var th := 3.0
		# 砖范围框（应覆盖 [-32,52]×[-202,202]）
		draw_rect(Rect2(-32, -202, 84, 404), Color(1, 1, 0, 0.9), false, th)
		# 墙中心十字
		draw_line(Vector2(-30, 0), Vector2(30, 0), Color(1, 0, 0, 0.9), th)
		draw_line(Vector2(0, -30), Vector2(0, 30), Color(1, 0, 0, 0.9), th)
		# 参考竖线 x=60（崖线嫌疑位置）、x=80（采样格边界）、x=100
		for gx in [60.0, 80.0, 100.0]:
			draw_line(Vector2(gx, -400), Vector2(gx, 400),
				Color(0, 1, 0, 0.8) if gx == 80.0 else Color(0, 1, 1, 0.8), 2.0)


func _ready() -> void:
	ContentResolver.set_level_file(LEVEL_FILE)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 5:
		await get_tree().physics_frame
	# 关掉开场说明（"按任意键开始"）：注入一次空格按键
	var ev := InputEventKey.new()
	ev.keycode = KEY_SPACE
	ev.physical_keycode = KEY_SPACE
	ev.pressed = true
	Input.parse_input_event(ev)
	# 等黑幕首算 + 视野稳定（玩家出生静止，fog 第一帧就会算）
	for i in 40:
		await get_tree().physics_frame
	# 【排查标记】世界坐标基准：墙中心十字(红)、砖范围框(黄)、x=52/60/80 竖线
	var marker := MarkerLayer.new()
	arena.add_child(marker)
	marker.z_index = 200
	marker.position = Vector2.ZERO
	# 【分层排查】 fog_off=1 时关掉黑幕再截图，定位光条属于哪一层
	# 注意：arena 每帧会强制 _fog.enabled=true，所以这里直接换 shade 透明 + 清 poly
	if OS.get_environment("FOG_OFF") == "1":
		var f = arena.get("_fog")
		f.poly = PackedVector2Array()
		f.queue_redraw()
		for i in 4:
			await get_tree().physics_frame

	# 相机对准玩家(-540,-140)与墙(x=0)之间，把墙和影子轮廓都框进来
	var cam := arena.get_viewport().get_camera_2d()
	if cam == null:
		cam = Camera2D.new()
		arena.add_child(cam)
		arena.get_viewport().camera = cam
	# 【排查】CAM 环境变量 "x,y,zoom" 可指定相机位置与缩放
	var cam_env := OS.get_environment("CAM")
	print("[fog-shot] CAM='%s' FOG_OFF='%s'" % [cam_env, OS.get_environment("FOG_OFF")])
	if cam_env.is_empty():
		cam.position = Vector2(-260.0, -120.0)
		cam.zoom = Vector2(0.45, 0.45)
	else:
		var parts := cam_env.split(",")
		cam.position = Vector2(float(parts[0]), float(parts[1]))
		cam.zoom = Vector2(float(parts[2]), float(parts[2]))
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw

	var img := get_viewport().get_texture().get_image()
	var out := "user://fog_shot.png"
	img.save_png(out)
	print("[fog-shot] 截图 = %s 尺寸=%s" % [ProjectSettings.globalize_path(out), str(img.get_size())])
	print("[fog-shot] viewport=%s cam.pos=%s cam.zoom=%s" % [
		str(get_viewport().get_visible_rect().size), str(cam.position), str(cam.zoom)])
	print("[fog-shot] canvas=%s arena.pos=%s arena.scale=%s" % [
		str(get_viewport().get_canvas_transform()),
		str(arena.position), str(arena.scale)])
	_analyze_fog(arena)
	ContentResolver.set_level_file("")
	get_tree().quit(0)


## 离线诊断：把运行中游戏的黑幕多边形逐顶点回查——
## 顶点达到方向性 reach 且射线本应穿过砖墙 = 逃逸（漏光）。
func _analyze_fog(arena) -> void:
	var fog = arena.get("_fog")
	var perc = arena.get("_perception")
	if fog == null or perc == null:
		print("[fog-diag] fog/perception 不存在")
		return
	var eye: Vector2 = fog.eye
	var facing: Vector2 = arena.get("_fog_facing")
	var radius: float = arena.get("_vision_radius")
	var bricks: Array = []
	var seg_count: int = perc._sa.size()
	for c in arena.get_children():
		if c is NatureBlocker and c.destructible():
			bricks.append(c.rect)
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for b in bricks:
		var r: Rect2 = b
		lo = lo.min(r.position)
		hi = hi.max(r.end)
	print("[fog-diag] 砖范围 x[%s,%s] y[%s,%s]" % [str(lo.x), str(hi.x), str(lo.y), str(hi.y)])
	print("[fog-diag] eye=%s facing=%s 视野半径=%s 线段=%d 活砖=%d 顶点=%d" \
		% [str(eye), str(facing), str(radius), seg_count, bricks.size(), fog.poly.size()])
	var escaped := 0
	for v in fog.poly:
		var d: Vector2 = v - eye
		var dist := d.length()
		var cos_t := 0.0
		if facing.length() > 0.001:
			cos_t = facing.normalized().dot(d / dist)
		var reach: float = radius * (0.2 + 0.8 * pow((1.0 + cos_t) * 0.5, 1.5))
		if dist < reach - 0.5:
			continue
		for br in bricks:
			if _ray_crosses_rect(eye, d / dist, br):
				escaped += 1
				print("[fog-diag] 逃逸@角%.3f dist=%.0f reach=%.0f → %s" \
					% [atan2(d.y, d.x), dist, reach, str(v)])
				break
	print("[fog-diag] 逃逸总数=%d" % escaped)


## 射线（origin, 单位 dir）是否与 rect 相交。
func _ray_crosses_rect(o: Vector2, d: Vector2, r: Rect2) -> bool:
	if r.has_point(o):
		return true
	var tmin := -INF
	var tmax := INF
	for axis in 2:
		var o_c := o.x if axis == 0 else o.y
		var d_c := d.x if axis == 0 else d.y
		var lo := r.position.x if axis == 0 else r.position.y
		var hi := r.end.x if axis == 0 else r.end.y
		if absf(d_c) < 0.0000001:
			if o_c < lo or o_c > hi:
				return false
		else:
			var t1 := (lo - o_c) / d_c
			var t2 := (hi - o_c) / d_c
			if t1 > t2:
				var tmp := t1
				t1 = t2
				t2 = tmp
			tmin = maxf(tmin, t1)
			tmax = minf(tmax, t2)
			if tmin > tmax or tmax < 0.0:
				return false
	return tmax > 0.0
