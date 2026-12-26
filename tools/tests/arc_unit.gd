extends Node2D

const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
## 【测试工装 · 不属于引擎】C6 曲射规则回归（弹道弧 vs terrain_height_at）。
## 用例全在 tools/tests/terrain/cases/c6_arc.json，关卡用 JSON 加载，
## 加用例 = 加 JSON，不改测试代码（承接 REBUILD_TESTPLAN 的抄表原则）。
##
## 用法：godot --headless --path . res://tools/tests/arc_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")
const CASE_FILE := "res://tools/tests/terrain/cases/c6_arc.json"
const DT := 1.0 / 60.0

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[arc] C6 曲射规则回归 · %s" % ProjectSettings.globalize_path("res://"))
	var f := FileAccess.open(CASE_FILE, FileAccess.READ)
	if f == null:
		_ok(false, "打不开用例表 %s" % CASE_FILE)
		_finish()
		return
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	if not (doc is Dictionary):
		_ok(false, "用例表不是合法 JSON 对象")
		_finish()
		return
	var grenade_def: ModuleDef = ModuleDefsScript.get_module(&"core:grenade", {}, -1)
	_ok(grenade_def != null and grenade_def.grenade, "榴弹弹种定义可从内容 JSON 构造")
	for lv in doc.get("levels", []):
		await _run_level(lv, grenade_def)
	_finish()


func _finish() -> void:
	print("[arc] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[arc] PASS  ", msg)
	else:
		_fail += 1
		print("[arc] FAIL  ", msg)


## 每个用例独立加载一次关卡：前一颗榴弹的爆炸伤害区带冲击波，
## 共用同一个 sim 会把下一发推慢（上一发爆炸半径 130、冲量 500）。
func _run_level(lv: Dictionary, def: ModuleDef) -> void:
	var path: String = String(lv.get("path", ""))
	var id: StringName = StringName(String(lv.get("id", "")))
	for c in lv.get("cases", []):
		ContentResolverScript.set_level_file(path)
		var sim := ArenaSimScript.new()
		add_child(sim)
		sim.load_level(id)
		await get_tree().process_frame
		await _run_case(sim, c, def)
		sim.queue_free()
		await get_tree().process_frame
	ContentResolverScript.set_level_file("")


func _run_case(sim, c: Dictionary, def: ModuleDef) -> void:
	var name: String = String(c.get("name", ""))
	var a: Array = c.get("start", [])
	var d: Array = c.get("dir", [])
	if a.size() < 2 or d.size() < 2:
		_ok(false, "%s：用例参数不全" % name)
		return
	var start := Vector2(float(a[0]), float(a[1]))
	var dir := Vector2(float(d[0]), float(d[1])).normalized()
	var speed: float = float(c.get("speed", 600.0))
	var vz: float = float(c.get("vz", 0.0))
	var exp: Dictionary = c.get("expect", {})
	var ground_start: float = TerrainRulesScript.height_at(sim.nature, start)

	# 记录引爆点（lifecycle.destroy 会先清空 modules 再 emit，回调里不能按模块名过滤）
	var det := [null, -1.0]
	sim.bus.assembly_destroyed.connect(func(body) -> void:
		if body != null:
			det[0] = body.global_position
			det[1] = body.altitude)

	sim.combat.spawn_bullet(start, dir, speed, def, TypesScript.Faction.PLAYER, null, vz)
	var bullet = null
	for asm in sim.assemblies:
		if asm != null and asm.modules.size() == 1 \
				and String(asm.modules[0].def.id) == "core:grenade":
			bullet = asm
			break
	if bullet == null:
		_ok(false, "%s：榴弹弹体未生成" % name)
		return
	_ok(absf(bullet.altitude - ground_start) < 0.01,
		"%s：出膛绝对高度 = 地表高（%.1f）" % [name, bullet.altitude])
	if exp.has("air_layer"):
		_ok((bullet.collision_layer == TypesScript.LAYER_AIR) == bool(exp["air_layer"]),
			"%s：首帧空中层判定 = %s" % [name, str(exp["air_layer"])])

	# 逐帧推进：先让 Godot 物理引擎推动 RigidBody2D 位姿，再调 step_physics 积分高度
	# （与 arena_view 主循环同一顺序；只调 step_physics 的话刚体位置不会动）
	for i in 360:
		if not is_instance_valid(bullet) or det[0] != null:
			break
		await get_tree().physics_frame
		if not is_instance_valid(bullet):
			break
		bullet.step_physics(DT)
	var fired: bool = det[0] != null
	if exp.has("detonated"):
		_ok(fired == bool(exp["detonated"]), "%s：弹体引爆 = %s" % [name, str(fired)])
	if fired:
		var px: float = (det[0] as Vector2).x
		if exp.has("x_lt"):
			_ok(px < float(exp["x_lt"]),
				"%s：爆点在崖前 x=%.1f < %.1f" % [name, px, float(exp["x_lt"])])
		if exp.has("x_le"):
			_ok(px <= float(exp["x_le"]) + 1.0,
				"%s：爆点停在崖面 x=%.3f ≤ %.1f（引爆高 %.1f）"
					% [name, px, float(exp["x_le"]), det[1]])
		if exp.has("x_gt"):
			_ok(px > float(exp["x_gt"]),
				"%s：爆点越过崖面 x=%.1f > %.1f（引爆高 %.1f）"
					% [name, px, float(exp["x_gt"]), det[1]])
