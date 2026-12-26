extends Node2D

## 【临时冒烟 · 验完即删】S5 燃料手测场加载冒烟：
## set_level_file 指向 stage55_fuel → 实例化 arena_view →
## 断言：玩家 build（stage55_light）油箱生效（fuel_seconds=15、满油）；
## build_file 的 overrides 通道打通；重载车质量更大。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const BuildFileScript = preload("res://game/prefabs/build_file.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	ContentResolver.set_level_file(
		"res://game/data/levels/stage55_fuel.json")
	var arena = ArenaViewScene.instantiate()
	add_child(arena)
	for _i in 30:
		await get_tree().physics_frame
	var sim = arena.sim
	var p = sim.player_assembly
	_ok(is_instance_valid(p), "玩家车就位（player.build = stage55_light）")
	if not is_instance_valid(p):
		return _finish()
	for m in p.modules:
		print("[stage55] module %s fuel_seconds=%.1f live=%s" % [String(m.def.id), m.def.fuel_seconds, str(m.is_active())])
	var tanks = p.fuel_tanks()
	_ok(tanks.size() == 1, "轻载车带 1 块油箱（fuel_tanks=%d）" % tanks.size())
	_ok(tanks.size() == 1 and absf(tanks[0].def.fuel_seconds - 15.0) < 0.01,
		"overrides.fuel_seconds=15 生效（实际 %.1f，满推 ≈%.0f 秒见底）"
			% [tanks[0].def.fuel_seconds, tanks[0].def.fuel_seconds / 0.7])
	_ok(p.has_fuel_tank() and absf(p.fuel_left() - 15.0) < 0.01,
		"满油进场（fuel_left=%.1f）" % p.fuel_left())
	_ok(absf(p._fuel_gate() - 1.0) < 0.001, "燃料门放行（gate=1）")
	# 重载车：build 校验 + 总质量对比
	var heavy = BuildFileScript.load_build("stage55_heavy")
	_ok(not heavy.is_empty() and heavy.get("specs", []).size() == 4,
		"重载 build 可解析（4 块）")
	if not heavy.is_empty() and heavy.get("specs", []).size() == 4:
		var ml := 0.0
		var mh := 0.0
		var light = BuildFileScript.load_build("stage55_light")
		for s in light.get("specs", []):
			ml += s["def"].mass
		for s in heavy.get("specs", []):
			mh += s["def"].mass
		_ok(mh > ml + 2.5, "重载明显更重：%.1f → %.1f（+%.1f）" % [ml, mh, mh - ml])
	_finish()


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[stage55] PASS  ", msg)
	else:
		_fail += 1
		print("[stage55] FAIL  ", msg)


func _finish() -> void:
	print("[stage55] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
