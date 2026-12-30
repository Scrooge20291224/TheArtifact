extends SceneTree

## 【探针 · 不属于引擎】视线性能 A/B 实测：同进程内交替跑「旧 rings（逐层
## 枚举+无宽相位）」与「现 rings（烘焙顶点表+环级角度剔除）」，逐次交替
## 抵消机器漂移；另测开阔地眼位（层外）让宽相位真正生效。
## 用法：godot --headless --path . --script res://tools/tests/terrain/perf_probe.gd
## 可选参数：-- level=c_sight,stage56_vision （逗号分隔，缺省跑内置三关）

const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

const RADIUS := 1500.0
const EYE := 20.0
const ITERS := 16
const VERTEX_EPS := 0.0006

var _perc = null
var _nature = null
var _eye := Vector2.ZERO


func _init() -> void:
	var levels := ["c_sight", "stage56_vision", "a5c_brick_wall"]
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("level="):
			levels = arg.substr(6).split(",", false)
	for lv in levels:
		_probe(lv)
	quit(0)


func _probe(lv: String) -> void:
	ContentResolverScript.set_level_file("res://tools/tests/levels/%s.json" % lv)
	var sim = ArenaSimScript.new()
	root.add_child(sim)
	sim.load_level(StringName(lv))
	_nature = sim.nature
	_perc = PerceptionScript.new()
	_perc.nature = _nature
	print("[perf] === %s ===" % lv)

	var layers: Array = _nature.height_layers()
	var verts := 0
	for layer in layers:
		verts += (layer.area as PackedVector2Array).size()
	print("[perf] 高度层 %d · 顶点合计 %d" % [layers.size(), verts])

	# 眼位：各大层中心（眼在层上——宽相位对它失效，是常态场景）+ 开阔地点
	var bounds := Rect2()
	var first := true
	var eyes: Array = []
	for layer in layers:
		var ab: Rect2 = layer.aabb()
		bounds = ab if first else bounds.merge(ab)
		first = false
		if ab.size.x > 20.0 and ab.size.y > 20.0:
			eyes.append(["层上", ab.get_center()])
	if not first:
		var flat = _flat_eye(bounds, layers)
		if flat != null:
			eyes.append(["开阔", flat])

	for e in eyes:
		_eye = e[1]
		# 预热两个实现（烘焙表构建、AABB 懒算）
		_rings_legacy(_eye)
		_perc.rings(_eye, RADIUS, Vector2.RIGHT, 0.2, 1.5, EYE)
		var old_us := 0.0
		var new_us := 0.0
		var res := {}
		for i in ITERS:
			var t0 := Time.get_ticks_usec()
			_rings_legacy(_eye)
			old_us += Time.get_ticks_usec() - t0
			t0 = Time.get_ticks_usec()
			res = _perc.rings(_eye, RADIUS, Vector2.RIGHT, 0.2, 1.5, EYE)
			new_us += Time.get_ticks_usec() - t0
		var trivial := 0
		var sps: Array = res["spans"]
		for sp in sps:
			if (sp as PackedFloat32Array).size() == 2 \
					and is_equal_approx(sp[0], 0.0):
				trivial += 1
		print("[perf] %s眼 %s：旧 %.0f µs → 新 %.0f µs（%.2f×）· 全程可见射线 %d/%d"
			% [e[0], str(_eye), old_us / ITERS, new_us / ITERS,
			old_us / maxf(new_us, 0.001), trivial, sps.size()])
		# 精确性证明：新实现（烘焙表+宽相位+边级弧剪枝）必须与旧实现逐位一致
		var old_res := _rings_legacy(_eye)
		var bad := 0
		for i in sps.size():
			var so: PackedFloat32Array = old_res["spans"][i]
			var sn: PackedFloat32Array = sps[i]
			if so.size() != sn.size():
				bad += 1
				continue
			for k in so.size():
				if not is_equal_approx(so[k], sn[k]):
					bad += 1
					break
		print("[perf] 逐位一致性：%s（%d/%d 条射线差异）"
			% ["FAIL" if bad > 0 else "PASS", bad, sps.size()])

	sim.free()
	ContentResolverScript.set_level_file("")


## 找一个不在任何层 AABB（外扩 2px）内的点：网格采样并集 bounds。
func _flat_eye(bounds: Rect2, layers: Array):
	for gy in range(int(bounds.position.y), int(bounds.end.y), 200):
		for gx in range(int(bounds.position.x), int(bounds.end.x), 200):
			var p := Vector2(gx, gy)
			var ok := true
			for layer in layers:
				if (layer.aabb() as Rect2).grow(2.0).has_point(p):
					ok = false
					break
			if ok:
				return p
	return null


## 旧版 rings 照抄（2026-12-29 性能批之前）：逐层枚举顶点/折痕 + 无宽相位。
func _rings_legacy(from: Vector2) -> Dictionary:
	var dirs := PackedVector2Array()
	var reachs := PackedFloat32Array()
	var spans: Array = []
	var angles := PackedFloat32Array()
	var step := TAU / float(maxi(_perc.rays, 1))
	for i in _perc.rays:
		angles.append(wrapf(step * float(i), -PI, PI))
	if _nature != null:
		for layer in _nature.height_layers():
			for v in layer.area:
				var dv: Vector2 = v - from
				if dv.length_squared() <= (RADIUS + 8.0) * (RADIUS + 8.0):
					var ta := atan2(dv.y, dv.x)
					angles.append(ta - VERTEX_EPS)
					angles.append(ta)
					angles.append(ta + VERTEX_EPS)
			for cp in TerrainRulesScript.ramp_crease_points(layer):
				var dv2: Vector2 = cp - from
				if dv2.length_squared() <= (RADIUS + 8.0) * (RADIUS + 8.0):
					var ta2 := atan2(dv2.y, dv2.x)
					angles.append(ta2 - VERTEX_EPS)
					angles.append(ta2)
					angles.append(ta2 + VERTEX_EPS)
	angles.sort()
	var prev := -INF
	var face_ang := 0.0
	for ang in angles:
		if ang - prev < 0.00001:
			continue
		prev = ang
		var d := Vector2(cos(ang), sin(ang))
		# 与真实 rings 相同的方向性衰减——A/B 必须同参数，否则 spans 天然不同
		var cos_t := cos(ang - face_ang)
		var r := RADIUS * (0.2 + 0.8 * pow((1.0 + cos_t) * 0.5, 1.5))
		dirs.append(d)
		reachs.append(r)
		spans.append(VisibilityScript.ground_spans(_nature, from, d, r, EYE))
	return {"dirs": dirs, "reach": reachs, "spans": spans}
