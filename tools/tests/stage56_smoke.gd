extends Node2D

## 【临时冒烟 · 验完即删】S5 敌人视野手测场加载冒烟：
## set_level_file 指向 stage56_vision → 实例化 arena_view →
## 断言：两台不开火单模块敌车就位、走 VisionAI、纵墙在场。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const VisionAIScript = preload("res://game/ai/vision_ai.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	ContentResolver.set_level_file(
		"res://game/data/levels/stage56_vision.json")
	var arena = ArenaViewScene.instantiate()
	add_child(arena)
	for _i in 30:
		await get_tree().physics_frame
	var sim = arena.sim
	var npcs: Array = sim.get_meta(&"level_load", {}).get("npcs", [])
	_ok(npcs.size() == 2, "两台视野敌车就位（npcs=%d）" % npcs.size())
	if npcs.size() < 2:
		return _finish()
	for i in npcs.size():
		var asm = npcs[i]["asm"]
		_ok(is_instance_valid(asm) and asm.modules.size() == 1
			and String(asm.modules[0].def.id) == "core:hull_track",
			"敌车 %d = 单模块履带底盘（无炮塔）" % i)
		var ai = null
		for c in sim.controllers:
			if c.get("source") is VisionAIScript and c.assemblies.has(asm):
				ai = c.source
		_ok(ai != null, "敌车 %d 挂 VisionAI" % i)
		if ai != null:
			_ok(ai.can_fire == false, "敌车 %d 不开火（阶段 56 只验看见才靠近）" % i)
			_ok(ai.self_assembly == asm, "敌车 %d 感知主体正确" % i)
	# 纵墙在场：x=520 附近地表高 40
	var p = sim.player_assembly
	_ok(is_instance_valid(p), "玩家车就位")
	var h = 0.0
	var nature = sim.nature
	h = TerrainRules_height(nature, Vector2(520.0, 0.0))
	_ok(absf(h - 40.0) < 0.01, "纵墙在场（x=520 地表高 %.0f）" % h)
	_ok(absf(TerrainRules_height(nature, Vector2(400.0, 0.0))) < 0.01,
		"墙西侧平地（x=400 地表高 0）")
	_finish()


const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
func TerrainRules_height(nature, p: Vector2) -> float:
	return TerrainRulesScript.height_at(nature, p)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[stage56] PASS  ", msg)
	else:
		_fail += 1
		print("[stage56] FAIL  ", msg)


func _finish() -> void:
	print("[stage56] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
