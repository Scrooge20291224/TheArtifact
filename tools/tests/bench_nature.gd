extends SceneTree

## 【性能基准 · 临时探针】dock 地图高频地形查询微基准（改造前后对比用）。
const LevelLoaderScript = preload("res://game/prefabs/level_loader.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")

func _init() -> void:
	var sim = load("res://engine/sim/arena_sim.gd").new()
	root.add_child(sim)
	ContentResolverScript.set_level_file("res://tools/tests/terrain/levels/wall_ballistic.json")
	sim.load_level(&"wall_ballistic")
	var nature = sim.nature
	print("layers=", nature._layers.size(),
		" height_layers=", nature.height_layers().size(),
		" pass_regions=", nature.pass_regions.size(),
		" wall_regions=", nature.wall_regions.size())
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	var pts: PackedVector2Array = PackedVector2Array()
	for i in 2000:
		pts.append(Vector2(rng.randf_range(-1500, 1500), rng.randf_range(-1500, 1500)))

	# height_at ×2000
	var t := Time.get_ticks_usec()
	var acc := 0.0
	for p in pts:
		acc += TerrainRulesScript.height_at(nature, p)
	print("height_at x2000: %d usec (acc %.1f)" % [Time.get_ticks_usec() - t, acc])

	# ground_spans x200（黑幕射线同款）
	t = Time.get_ticks_usec()
	var from := Vector2(-800, 0)
	var reach := 900.0
	for i in 200:
		var a := TAU * i / 200.0
		VisibilityScript.ground_spans(nature, from,
			Vector2(cos(a), sin(a)), reach, 20.0)
	print("ground_spans x200: %d usec" % [Time.get_ticks_usec() - t])

	# los_ok x200（AI 索敌同款）
	t = Time.get_ticks_usec()
	for i in 200:
		var a := TAU * i / 200.0
		var b := from + Vector2(cos(a), sin(a)) * 600.0
		VisibilityScript.los_ok(nature, from, b, 20.0, 20.0)
	print("los_ok x200: %d usec" % [Time.get_ticks_usec() - t])

	# region_at x2000（车通行探针/弹体 gated 同款）
	t = Time.get_ticks_usec()
	for p in pts:
		nature.region_at(p)
	print("region_at x2000: %d usec" % [Time.get_ticks_usec() - t])
	quit(0)
