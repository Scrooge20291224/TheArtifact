extends Node2D

## 【回归工装 · 保留】黑幕 ≡ los_ok 一致性对拍（2026-12-26 斜坡侧面排查升级）。
## 起真实 arena_view 加载关卡，把玩家传送到候选机位，用引擎同一套
## perception.rings 取射线可见区间，然后**直接调 FogLayer.build_shadow_quads**
## 拿到与 GPU 实际画出的雾同构的四边形，逐格 point-in-polygon 与 los_ok 真值对比：
##   * 雾=黑 但 los_ok=亮 且该格高度<眼高且衰减内  →  错挡（真 bug，计数）
##   * 雾=亮 但 los_ok=黑                          →  漏光（真 bug，计数）
##   * 方向衰减边界 ±1 格（on_rim）                →  真值全向 / 雾带方向，天然差异，不计
## 判收口径（arc_wall 八机位）：垂直崖正面/斜视 0 错挡；正对坡面与坡上机位
## 的残余全部落在路堤肩线影子带内（≤2 格宽的角采样抖动，见 TESTPLAN S-FOG）。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const GameSessionScript = preload("res://game/scenes/game_session.gd")

const CELL := 20.0
## arc_wall 机位表：正对坡面 / 坡上路基位 / 路堤侧斜视 / 垂直崖正面 / 崖斜视。
const EYES := [
	Vector2(-650.0, 650.0),   # 正对坡面：坡向西起东升，眼在坡脚正西
	Vector2(-400.0, 700.0),   # 站在坡上（路堤内），脚底高>0
	Vector2(-450.0, 300.0),   # 高台西南角外，斜看西崖+南崖
	Vector2(-600.0, -300.0),  # 西崖正面（垂直崖，正对）
	Vector2(600.0, 0.0),      # 东崖正面（垂直崖，正对）
	Vector2(0.0, -700.0),     # 南崖正面（垂直崖，正对）
	Vector2(200.0, -650.0),   # 南崖斜视（东南斜看）
	Vector2(-100.0, -800.0),  # 南崖远距正视
]
const MIN_RADIUS := 58.0
const RADIUS := 1600.0


func _ready() -> void:
	GameSessionScript.level_id = &"arc_wall"
	var view = ArenaViewScene.instantiate()
	add_child(view)
	for i in 8:
		await get_tree().physics_frame
	var sim = view.sim
	var car = sim.player_assembly
	var nature = sim.nature
	var idx := 0
	for eye in EYES:
		car.global_position = eye
		car.rotation = 0.0  # 朝北（-y）
		await get_tree().physics_frame
		await get_tree().physics_frame
		var eye_h: float = TerrainRulesScript.chassis_eye(car.chassis)
		var p := PerceptionScript.new()
		p.nature = nature
		var facing := Vector2(0, -1)
		var rings: Dictionary = p.rings(eye, 1500.0, facing, 0.2, 1.5, eye_h)
		var dirs: PackedVector2Array = rings["dirs"]
		var reachs: PackedFloat32Array = rings["reach"]
		var spans: Array = rings["spans"]
		# 与 GPU 同构：直接调 FogLayer 的静态拼装函数拿阴影四边形。
		const FogLayerScript = preload("res://engine/view/fog_layer.gd")
		var quads: Array = FogLayerScript.build_shadow_quads(
			dirs, reachs, spans, eye, RADIUS, MIN_RADIUS)
		var img := Image.create(int(2400 / CELL), int(1800 / CELL), false, Image.FORMAT_RGB8)
		var blocked := 0    # 错挡：衰减内雾黑但 los_ok 亮（且是低格）
		var leak := 0       # 漏光：雾亮但 los_ok 黑
		var gy := 0
		var wy := -900.0 + CELL * 0.5
		while wy < 900.0:
			var gx := 0
			var wx := -1200.0 + CELL * 0.5
			while wx < 1200.0:
				var cell := Vector2(wx, wy)
				var h: float = nature.height_at(cell)
				var to_c: Vector2 = cell - eye
				var dist_c: float = to_c.length()
				if dist_c > RADIUS - CELL:
					img.set_pixel(gx, gy, Color(0.30, 0.30, 0.30))  # 屏幕外
					gx += 1
					wx += CELL
					continue
				# 该格所属扇区（FogLayer 用前导射线的区间+reach）
				var ang: float = to_c.angle()
				var sec := 0
				for i2 in dirs.size():
					var i_prev := (i2 - 1 + dirs.size()) % dirs.size()
					if _between_angles(ang, dirs[i_prev].angle(), dirs[i2].angle()):
						sec = i2
						break
				var fog_lit := true
				for q in quads:
					if Geometry2D.is_point_in_polygon(cell, q):
						fog_lit = false
						break
				var truth := VisibilityScript.los_ok(nature, eye, cell, eye_h, 0.0)
				# reach 按角度在扇区两射线间插值（弦配对后 rim 是条弦，逐格判内外）
				var i_prev := (sec - 1 + dirs.size()) % dirs.size()
				var d_seg := wrapf(dirs[sec].angle() - dirs[i_prev].angle(), -PI, PI)
				var d_in := wrapf(ang - dirs[i_prev].angle(), -PI, PI)
				var reach_interp: float = lerpf(reachs[i_prev], reachs[sec],
					d_in / d_seg if d_seg > 1e-6 else 0.0)
				# rim 贴边格：方向衰减边界 ±1 格内，真值（全向）与雾（带方向）天然差异
				var on_rim: bool = absf(dist_c - reach_interp) <= CELL
				var in_reach: bool = dist_c <= reach_interp
				var col := Color(0, 0, 0)
				if fog_lit and truth:
					col = Color(0.35, 0.45, 0.62)      # 亮：雾与真值一致
				elif not fog_lit and not truth:
					col = Color(0.10, 0.10, 0.12)      # 黑：一致（正确遮挡）
				elif truth and not fog_lit and not in_reach:
					col = Color(0.55, 0.30, 0.55)      # 衰减外（los_ok 无方向性，预期差）
				elif not truth and fog_lit:
					col = Color(0.2, 0.9, 0.3)         # 漏光
					leak += 1
				elif truth and not fog_lit:
					col = Color(1.0, 0.25, 0.1)        # 错挡
					if in_reach and h < eye_h and not on_rim:
						blocked += 1
				img.set_pixel(gx, gy, col)
				gx += 1
				wx += CELL
			gy += 1
			wy += CELL
		var out := "user://fog_repro_%d.png" % idx
		img.save_png(out)
		print("[repro] eye=%s 错挡=%d 漏光=%d 图=%s" % [eye, blocked, leak,
			ProjectSettings.globalize_path(out)])
		idx += 1
	get_tree().quit(0)


## 角度 a 是否落在 (a0, a1] 开区间内（环形，dirs 按升序闭环）。
func _between_angles(a: float, a0: float, a1: float) -> bool:
	var d0 := wrapf(a - a0, -PI, PI)
	var d1 := wrapf(a1 - a0, -PI, PI)
	return d0 > 0.0 and d0 <= d1
