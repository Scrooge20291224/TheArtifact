extends SceneTree

## 【探针 · 不属于引擎】c_sight 视线实测：把关键点的高度与可见区间打出来，
## 用于核对关卡高度标定（不跑渲染）。
## 用法：godot --headless --path . --script res://tools/tests/terrain/vision_probe.gd

const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const VisibilityScript = preload("res://engine/sim/rules/visibility.gd")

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
	ContentResolverScript.set_level_file("")
	quit(0)
