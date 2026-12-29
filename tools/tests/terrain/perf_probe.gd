extends SceneTree

## 【探针 · 不属于引擎】视线性能实测：把 rings() 的耗时分布拆开量出来，
## 回答「瓶颈在顶点扫描、宽相位、还是逐射线解算」——bake 前先看数据。
## 用法：godot --headless --path . --script res://tools/tests/terrain/perf_probe.gd
## 可选参数：-- level=c_sight,stage56_vision （逗号分隔，缺省跑内置三关）

const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const FogLayerScript = preload("res://engine/view/fog_layer.gd")

const RADIUS := 1500.0
const EYE := 20.0
const RING_ITERS := 20
const SPAN_ITERS := 200
const LOS_ITERS := 500
const PROF_ITERS := 200
## 帧预算（60fps 一帧）微秒数
const FRAME_US := 16666.0

var _perc = null
var _nature = null
var _eye := Vector2.ZERO
var _from := Vector2.ZERO
var _to := Vector2.ZERO
var _rings_result := {}


func _init() -> void:
	var levels := ["c_sight", "stage56_vision", "a5c_brick_wall"]
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("level="):
			levels = arg.substr(6).split(",", false)
	for lv in levels:
		_probe(lv)
	quit(0)


func _probe(lv: String) -> void:
	ContentResolverScript.set_level_file("res://game/data/levels/%s.json" % lv)
	var sim = ArenaSimScript.new()
	root.add_child(sim)
	sim.load_level(StringName(lv))
	_nature = sim.nature
	_perc = PerceptionScript.new()
	_perc.nature = _nature
	print("[perf] === %s ===" % lv)

	# 静态几何规模：高度层数 / 顶点总数 / 坡折痕点数
	var layers: Array = _nature.height_layers()
	var verts := 0
	var creases := 0
	for layer in layers:
		verts += (layer.area as PackedVector2Array).size()
		creases += (TerrainRulesScript.ramp_crease_points(layer) as PackedVector2Array).size()
	print("[perf] 高度层 %d · 顶点合计 %d · 坡折痕点 %d" % [layers.size(), verts, creases])

	# 眼位：层包围盒并集中心 + 各大层中心（覆盖顶点密集区）
	var bounds := Rect2()
	var first := true
	var eyes: Array = []
	for layer in layers:
		var ab: Rect2 = layer.aabb()
		bounds = ab if first else bounds.merge(ab)
		first = false
		if ab.size.x > 20.0 and ab.size.y > 20.0:
			eyes.append(ab.get_center())
	if not first:
		eyes.append(bounds.get_center())
	if eyes.is_empty():
		eyes.append(Vector2.ZERO)

	var ring_us := 0
	var enum_us := 0
	var ray_total := 0
	var vert_ray_total := 0
	var quads_us := 0
	for i in eyes.size():
		_eye = eyes[i]
		# 预热一次（首调含 AABB 懒算/缓存填充，不计入均值）
		_rings_result = _perc.rings(_eye, RADIUS, Vector2.RIGHT, 0.2, 1.5, EYE)
		ring_us += _bench(_bench_rings, RING_ITERS)
		enum_us += _bench(_bench_enum, RING_ITERS)
		ray_total += (_rings_result["dirs"] as PackedVector2Array).size()
		vert_ray_total += _vert_rays(_nature, _eye, RADIUS)
		quads_us += _bench(_bench_quads, 50)
	var n_eyes := eyes.size()
	print("[perf] 眼位 %d 个 · 射线均值 %.0f 条（其中顶点/折痕补射线 %.0f）"
		% [n_eyes, ray_total / float(n_eyes), vert_ray_total / float(n_eyes)])
	print("[perf] rings()           %6.0f µs/次（%d 次均值）" % [ring_us / float(n_eyes), RING_ITERS])
	print("[perf]   顶点扫描段      %6.0f µs（复刻 enumeration 循环）" % [enum_us / float(n_eyes)])
	print("[perf]   射线解算均摊    %6.2f µs/条" % [(ring_us - enum_us) / float(ray_total)])
	print("[perf] build_shadow_quads %5.1f µs" % [quads_us / float(n_eyes)])

	# 单条射线拆解：ground_spans = profile(宽相位+分段) + 弦斜率解算
	_eye = eyes[0]
	_from = _eye
	_to = _eye + Vector2.RIGHT * RADIUS
	var prof := VisibilityScript.profile(_nature, _from, _to)
	print("[perf] ground_spans 单条 %6.2f µs（%d 段剖面）"
		% [_bench(_bench_spans, SPAN_ITERS), prof["t0"].size()])
	print("[perf]   profile        %6.2f µs（宽相位+分段+闭式高度）"
		% [_bench(_bench_profile, PROF_ITERS)])
	print("[perf] los_ok  单对      %6.2f µs"
		% [_bench(_bench_los, LOS_ITERS)])

	# 帧占比外推：行驶中以 30Hz 重算 rings → 每秒 CPU ms 与单核占比
	var per_ring := ring_us / float(n_eyes)
	print("[perf] 外推：rings @30Hz ≈ 每秒 %.0f ms CPU ≈ %.0f%% 帧预算（60fps 均摊）"
		% [per_ring * 30.0 / 1000.0, per_ring * 30.0 / 10000.0])

	sim.free()
	ContentResolverScript.set_level_file("")


func _bench_rings() -> void:
	_perc.rings(_eye, RADIUS, Vector2.RIGHT, 0.2, 1.5, EYE)


## 复刻 Perception.rings 的顶点/折痕扫描循环（不含逐射线解算）——
## 拿它和 rings 总耗时相减，归出「扫描」与「解算」的占比。
func _bench_enum() -> void:
	var lim := (RADIUS + 8.0) * (RADIUS + 8.0)
	var angles := PackedFloat32Array()
	for layer in _nature.height_layers():
		for v in layer.area:
			var dv: Vector2 = v - _eye
			if dv.length_squared() <= lim:
				var ta := atan2(dv.y, dv.x)
				angles.append(ta - 0.0006)
				angles.append(ta)
				angles.append(ta + 0.0006)
		for cp in TerrainRulesScript.ramp_crease_points(layer):
			var dv2: Vector2 = cp - _eye
			if dv2.length_squared() <= lim:
				var ta2 := atan2(dv2.y, dv2.x)
				angles.append(ta2 - 0.0006)
				angles.append(ta2)
				angles.append(ta2 + 0.0006)
	angles.sort()


func _bench_quads() -> void:
	FogLayerScript.build_shadow_quads(_rings_result["dirs"], _rings_result["reach"],
		_rings_result["spans"], _eye, RADIUS * 1.02, 58.0)


func _bench_spans() -> void:
	VisibilityScript.ground_spans(_nature, _from, Vector2.RIGHT, RADIUS, EYE)


func _bench_profile() -> void:
	VisibilityScript.profile(_nature, _from, _to)


func _bench_los() -> void:
	VisibilityScript.los_ok(_nature, _from, _from + Vector2(900, 0), EYE, EYE)


## 只数顶点/折痕补射线条数（3 条/点，去重前）
func _vert_rays(nature, eye: Vector2, radius: float) -> int:
	var lim := (radius + 8.0) * (radius + 8.0)
	var n := 0
	for layer in nature.height_layers():
		for v in layer.area:
			if (v - eye).length_squared() <= lim:
				n += 3
		for cp in TerrainRulesScript.ramp_crease_points(layer):
			if (cp - eye).length_squared() <= lim:
				n += 3
	return n


## 微基准：跑 iters 次无参回调，返回平均 µs。
func _bench(fn: Callable, iters: int) -> int:
	var t0 := Time.get_ticks_usec()
	for i in iters:
		fn.call()
	return int((Time.get_ticks_usec() - t0) / float(iters))
