extends Node2D

## 【排查工装 · 用完即删】复现用户截图：c_sight 里斜坡/高台侧面低点被黑幕盖住。
## 起真实 arena_view 加载 c_sight，把玩家传送到候选机位，用引擎同一套
## perception.rings 取射线可见区间，栅格化成 PNG 与 los_ok 真值逐格对比：
##   * 引擎雾=黑 但 los_ok=亮 且该格高度<眼高  →  渲染与判据脱节（真 bug）
##   * 雾=黑 且 los_ok=黑                      →  判据几何如此（输出剖面归因）

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const GameSessionScript = preload("res://game/scenes/game_session.gd")

const CELL := 20.0
const EYES := [
	Vector2(-200.0, -650.0),
	Vector2(100.0, -650.0),
	Vector2(-500.0, -650.0),
	Vector2(-900.0, 0.0),
	Vector2(-450.0, 0.0),
	Vector2(-100.0, -750.0),
]


func _ready() -> void:
	GameSessionScript.level_id = &"c_sight"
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
		# 栅格化：雾判据（沿最近射线查区间）与 los_ok 真值
		var img := Image.create(int(2400 / CELL), int(1800 / CELL), false, Image.FORMAT_RGB8)
		var mismatch := 0
		var gy := 0
		var wy := -900.0 + CELL * 0.5
		while wy < 900.0:
			var gx := 0
			var wx := -1200.0 + CELL * 0.5
			while wx < 1200.0:
				var cell := Vector2(wx, wy)
				var to_c: Vector2 = cell - eye
				var dist: float = to_c.length()
				var h: float = nature.height_at(cell)
				var fog_lit := false
				var in_reach := false
				if dist < minf(reachs[0], 1.0):
					fog_lit = true
				else:
					var ang: float = to_c.angle()
					var best := 0
					var bd := INF
					for i2 in dirs.size():
						var d := absf(wrapf(dirs[i2].angle() - ang, -PI, PI))
						if d < bd:
							bd = d
							best = i2
					# 距离差换算：射线 reach 是"沿该方向的可见距离表"
					var sp: PackedFloat32Array = spans[best]
					var k := 0
					while k < sp.size():
						if dist >= sp[k] - CELL and dist <= sp[k + 1] + CELL:
							fog_lit = true
							break
						k += 2
					# 射线本身衰减后够不到该格 → 雾
					in_reach = dist <= reachs[best]
				var truth := VisibilityScript.los_ok(nature, eye, cell, eye_h, 0.0)
				var col := Color(0, 0, 0)
				if fog_lit and truth:
					col = Color(0.35, 0.45, 0.62)      # 亮：雾与真值一致
				elif not fog_lit and not truth:
					col = Color(0.10, 0.10, 0.12)      # 黑：一致（正确遮挡）
				elif truth and not fog_lit and not in_reach:
					col = Color(0.55, 0.30, 0.55)      # 衰减外（los_ok 无方向性，预期差）
				elif truth and not fog_lit:
					col = Color(1.0, 0.25, 0.1)        # 真 bug：衰减内 los_ok 亮但雾黑
					if h < eye_h:
						mismatch += 1
				else:
					col = Color(0.2, 0.9, 0.3)         # 雾亮但 los_ok 黑（保守雾）
				img.set_pixel(gx, gy, col)
				gx += 1
				wx += CELL
			gy += 1
			wy += CELL
		var out := "user://fog_repro_%d.png" % idx
		img.save_png(out)
		print("[repro] eye=%s 低点错挡=%d 图=%s" % [eye, mismatch,
			ProjectSettings.globalize_path(out)])
		idx += 1
	get_tree().quit(0)
