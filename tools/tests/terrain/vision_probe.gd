extends SceneTree

## 【探针 · 不属于引擎】c_sight 视线实测：把关键点的高度与可见区间打出来，
## 用于核对关卡高度标定（不跑渲染）。
## 用法：godot --headless --path . --script res://tools/tests/terrain/vision_probe.gd

const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

const LEVEL := "res://tools/tests/terrain/levels/c_sight.json"


func _init() -> void:
	ContentResolverScript.set_level_file(LEVEL)
	var sim = load("res://engine/sim/arena_sim.gd").new()
	root.add_child(sim)
	sim.load_level(&"c_sight")
	var nature = sim.nature
	print("[probe] 层数=%d" % nature.height_layers().size())

	print("[probe] --- 横断面（y=0，自西向东：引坡 → 平台 → 低地沟 → 高台西崖）")
	for x in [-800.0, -760.0, -700.0, -650.0, -600.0, -550.0, -450.0, -400.0, -300.0, -250.0, 0.0]:
		print("[probe]   height_at(%.0f,0) = %.1f" % [x, nature.height_at(Vector2(x, 0))])

	print("[probe] --- 平台上看高台（平台 x∈[-600,-450]，眼高 20）")
	for px in [-560.0, -470.0]:
		var eye := Vector2(px, 0)
		var sp := VisibilityScript.ground_spans(nature, eye, Vector2.RIGHT, 1400.0, 20.0)
		print("[probe]   站(%.0f,0) h=%.1f 眼=%.1f → 朝东 spans=%s"
			% [px, nature.height_at(eye), nature.height_at(eye) + 20.0, str(sp)])
		var far := Vector2(300, 0)
		print("[probe]     → 高台远端(300,0) h=%.1f los_ok=%s"
			% [nature.height_at(far),
				str(VisibilityScript.los_ok(nature, eye, far, 20.0, 20.0))])

	print("[probe] --- 沟里朝东（h=0，眼 20）：高台 40 应重新变黑")
	var ditch := Vector2(-380, 0)
	print("[probe]   站(-380,0) h=%.1f → 朝东 spans=%s"
		% [nature.height_at(ditch),
			str(VisibilityScript.ground_spans(nature, ditch, Vector2.RIGHT, 1400.0, 20.0))])

	print("[probe] --- 高台贴坑沿朝北（眼高 20，台 40 / 坑 -40）")
	for d in [150.0, 60.0, 20.0]:
		var eye := Vector2(75, 250 + d)
		var sp := VisibilityScript.ground_spans(nature, eye, Vector2.UP, 1500.0, 20.0)
		print("[probe]   距坑沿 %.0f px（眼 h=%.1f）spans=%s"
			% [d, nature.height_at(eye) + 20.0, str(sp)])
	print("[probe] --- 高台中部朝西看沟：沟底黑，但高底盘的车顶露出（暴露洞）")
	# 站高台北侧（避开中央凹坑）朝沟里看：沟底应在阴影里，车顶 34 应露出。
	var watch := Vector2(200, -350)
	var ditch_pt := Vector2(-370, 0)
	print("[probe]   站高台(200,-350) h=%.1f 眼=%.1f → 沟底点 %s 距 %.0f"
		% [nature.height_at(watch), nature.height_at(watch) + 20.0, str(ditch_pt),
			watch.distance_to(ditch_pt)])
	var wdir := (ditch_pt - watch).normalized()
	var wsp := VisibilityScript.ground_spans(nature, watch, wdir,
		watch.distance_to(ditch_pt) + 40.0, 20.0)
	print("[probe]   朝沟方向地表 spans=%s（沟底在 %.0f 处）"
		% [str(wsp), watch.distance_to(ditch_pt)])
	print("[probe]   沟底点 h=%.1f：" % nature.height_at(ditch_pt))
	print("[probe]     目标眼高 20（履带/轮式，车顶 20）→ 可见=%s"
		% str(VisibilityScript.los_ok(nature, watch, ditch_pt, 20.0, 20.0)))
	print("[probe]     目标眼高 34（悬浮，车顶 34）→ 可见=%s"
		% str(VisibilityScript.los_ok(nature, watch, ditch_pt, 20.0, 34.0)))
	print("[probe]     目标眼高 26（机甲，车顶 26）→ 可见=%s"
		% str(VisibilityScript.los_ok(nature, watch, ditch_pt, 20.0, 26.0)))
	print("[probe] --- 坑里的靶车：从各站位看车顶（坑底 0，车顶 = 0+34 = 34 > 台面 30）")
	for w in [Vector2(-560, 0), Vector2(-470, 0), Vector2(-150, 0), Vector2(75, -350),
			Vector2(75, -280)]:
		var p: Vector2 = Vector2(75, 0)
		var eye_b := 34.0
		print("[probe]   站%s h=%.1f 眼=%.1f → 车顶 %.1f 可见=%s"
			% [str(w), nature.height_at(w), nature.height_at(w) + 20.0,
				nature.height_at(p) + eye_b,
				str(VisibilityScript.los_ok(nature, w, p, 20.0, eye_b))])
	ContentResolverScript.set_level_file("")
	quit(0)
