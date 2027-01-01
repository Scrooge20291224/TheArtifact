extends Node2D

## 【测试工装 · 不属于引擎】关卡 JSON 加载回归（v0.0.5 重构内容层验收）。
## 回归方式 = 用 JSON 加载关卡：levels.json / maps.json / npcs.json /
## data/modules/ 统一模块目录全链路走一遍，断言的是"数据 → 场上实体"的
## 结构不变量，不观察行为。
##
## 用法：godot --headless --path . res://tools/tests/level_json_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const TypesScript = preload("res://engine/core/types.gd")
const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const NatureBlockerScript = preload("res://engine/sim/world/nature_blocker.gd")
const LevelLoaderScript = preload("res://game/prefabs/level_loader.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[level_json] 关卡 JSON 加载回归 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	await _scene_e1_data_tables()
	await _scene_e2_dock_demo()
	await _scene_e3_physics_settle()
	print("[level_json] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[level_json] PASS  ", msg)
	else:
		_fail += 1
		print("[level_json] FAIL  ", msg)


## ---- E1 · 数据表完整性：四张内容表都能读、schema 在位 ----
func _read_table(rel: String):
	var text := ContentResolverScript.read_text(rel)
	if text.is_empty():
		return null
	return JSON.parse_string(text)


func _scene_e1_data_tables() -> void:
	var levels = _read_table("data/levels.json")
	_ok(levels is Dictionary, "levels.json 可读")
	_ok(int(levels.get("schema", 0)) == 1, "levels.json schema=1")
	var lv_list: Array = levels.get("levels", [])
	_ok(not lv_list.is_empty(), "levels.json 至少一关")
	var ok_shape := true
	for lv in lv_list:
		if not (lv is Dictionary) or not lv.has("id") or not lv.has("map"):
			ok_shape = false
	_ok(ok_shape, "每关都有 id + map")
	_ok(_read_table("data/world/maps.json") is Dictionary, "maps.json 可读")
	_ok(_read_table("data/units/npcs.json") is Dictionary, "npcs.json 可读")
	var module_files: PackedStringArray = ContentResolverScript.list_files("data/modules")
	_ok(module_files.size() > 0, "统一模块目录 data/modules 可读（%d 个单文件）" % module_files.size())


## ---- E2 · dock_demo 真加载：数据 → 场上实体 ----
func _scene_e2_dock_demo() -> void:
	var sim := ArenaSimScript.new()
	add_child(sim)
	var out: Dictionary = sim.load_level(&"dock_demo")
	_ok(not out.is_empty(), "load_level(dock_demo) 返回清单")
	# NPC 全部变成装配体（数据驱动的布场，不靠手摆）
	var npcs: Array = out.get("npcs", [])
	_ok(npcs.size() >= 6, "关卡清单登记 NPC ≥ 6（实际 %d）" % npcs.size())
	_ok(sim.assemblies.size() >= npcs.size(),
		"场上装配体数 ≥ NPC 数（%d ≥ %d）" % [sim.assemblies.size(), npcs.size()])
	# 每台 NPC 装配体都带活核（装配体烘焙链路在 JSON 驱动下成立）
	var cores := 0
	for a in sim.assemblies:
		if a.has_method("has_active_core") and a.has_active_core():
			cores += 1
	_ok(cores >= npcs.size(), "活核装配体 ≥ NPC 数（%d）" % cores)
	# 地形：dock 图有墙 → 有阻挡层在栈里；带高度的层按需（边界墙无高度=不进 height_layers）
	var blockers := 0
	for c in sim.get_children():
		if c is NatureBlockerScript:
			blockers += 1
	_ok(blockers > 0, "NatureBlocker 墙体 > 0（实际 %d）" % blockers)
	_ok(sim.nature.get("pass_regions") != null, "通行分档场已初始化")
	_ok(sim.nature_rects().size() > 0, "墙矩形登记 > 0")
	sim.queue_free()
	await get_tree().process_frame


## ---- E3 · 物理稳定：加载后步进若干帧，装配体不散架 ----
func _scene_e3_physics_settle() -> void:
	var sim := ArenaSimScript.new()
	add_child(sim)
	var out: Dictionary = sim.load_level(&"dock_demo")
	var n0: int = sim.assemblies.size()
	for i in 30:
		await get_tree().physics_frame
	var alive := 0
	for a in sim.assemblies:
		if is_instance_valid(a):
			alive += 1
	_ok(alive >= n0 - 1, "30 物理帧后装配体存活 ≥ n0-1（%d/%d）" % [alive, n0])
	_ok(is_instance_valid(sim.nature), "仿真宿主与地形栈稳定")
	sim.queue_free()
	await get_tree().process_frame
