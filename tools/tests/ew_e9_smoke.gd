extends Node2D

## 【临时冒烟 · 验完即删】E9 富尔顿手测场加载冒烟：
## set_level_file 指向 e9 → 实例化 arena_view → 等 load_level 完成 →
## 断言：玩家 build（e9_tool）带上富尔顿装置；静止靶与挣扎靶就位、
## 挣扎靶带 Oscillate 能力。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	ContentResolver.set_level_file(
		"res://tools/tests/signal/levels/e9_fulton_manual.json")
	var arena = ArenaViewScene.instantiate()
	add_child(arena)
	# 等 load_level 与首帧物理稳定
	for _i in 30:
		await get_tree().physics_frame
	var sim = arena.sim
	var npcs: Array = sim.get_meta(&"level_load", {}).get("npcs", [])
	_ok(npcs.size() == 2, "静止靶 + 挣扎靶就位（npcs=%d）" % npcs.size())
	if npcs.size() < 2:
		return _finish()
	var still = npcs[0]["asm"]
	var struggle = npcs[1]["asm"]
	_ok(String(npcs[0]["npc"]) == "pull_target" and String(npcs[1]["npc"]) == "e9_struggle_target",
		"静止靶 = pull_target · 挣扎靶 = e9_struggle_target")
	var has_osc := false
	for e in struggle.abilities:
		if e["ability"] is AbilitiesScript.Oscillate:
			has_osc = true
	_ok(has_osc, "挣扎靶带 Oscillate 能力（回收窗口内真的在挣扎）")
	var p = sim.player_assembly
	_ok(is_instance_valid(p), "玩家车就位")
	var fulton_ok := false
	for e in p.abilities:
		if e["ability"] is AbilitiesScript.Fulton:
			fulton_ok = true
	_ok(fulton_ok, "玩家带富尔顿装置（build e9_tool 生效）")
	# 几何：两台靶都在富尔顿射程附近（弹速 280 × 0.9s ≈ 250px，
	# 站到靶前再打是手测动作，这里只验摆位没跑出边界墙）
	if is_instance_valid(p):
		var d_still: float = p.global_position.distance_to(still.global_position)
		var d_str: float = p.global_position.distance_to(struggle.global_position)
		_ok(d_still > 120.0 and d_still < 800.0,
			"静止靶距玩家 %.0f px（打的时候开近到 250 内）" % d_still)
		_ok(d_str > 120.0 and d_str < 800.0,
			"挣扎靶距玩家 %.0f px（打的时候开近到 250 内）" % d_str)
	_finish()


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[e9_smoke] PASS  ", msg)
	else:
		_fail += 1
		print("[e9_smoke] FAIL  ", msg)


func _finish() -> void:
	print("[e9_smoke] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
