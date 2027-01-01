extends Node2D

## 【测试工装 · 不属于引擎】§29.14/29.15 能力注册表元数据验收（2027-01-01）。
##
## 链路：能力类自己声明叠加策略（stacking）与消费/产出的接线（input_wiring /
## output_wiring）；ModuleDefs._auto_wire 在构建时聚合——手写 wiring 层退役。
## 本探针验收：
##   1) 注册表：叠加策略访问器（unique/per_instance）；
##   2) 声明：武器 trigger/muzzle（追踪弹加 lock）、雷达 target/locked、
##      导弹 lock、鼠标瞄准 aim/cw/ccw、富尔顿无 muzzle、AI 炮塔零声明；
##   3) 奇偶校验（迁移安全网）：主表每一条模块，手写 wiring 里声明的端口
##      必须被自动聚合覆盖——全绿才允许删主表手写 wiring；
##   4) 唯一型去重：同一模块两个手刹只留一个；
##   5) 锻造链：build_entry 产物不写 wiring 也能聚合出全部端口。
##
## 用法：godot --headless --path . res://tools/tests/ability_wiring_unit.tscn

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const ForgeRulesScript = preload("res://game/prefabs/forge_rules.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

var _pass := 0
var _fail := 0
var wired := 0


func _ok(ok: bool, msg: String) -> void:
	if ok:
		_pass += 1
		print("PASS  ", msg)
	else:
		_fail += 1
		print("FAIL  ", msg)


func _port_ids(ports: Array) -> Array:
	var out: Array = []
	for p in ports:
		out.append(String(p.id))
	return out


func _port_semantics(ports: Array) -> Array:
	var out: Array = []
	for p in ports:
		out.append(String(p.semantic))
	return out


func _ready() -> void:
	print("==== 能力注册表元数据验收（29.14/29.15）====")

	# ---- 1) 叠加策略 ----
	_ok(ModuleDefsScript.ability_stacking(&"handbrake") == &"unique",
		"手刹 = unique")
	_ok(ModuleDefsScript.ability_stacking(&"hacker") == &"unique",
		"黑客 = unique")
	_ok(ModuleDefsScript.ability_stacking(&"weapon") == &"per_instance",
		"武器 = per_instance")
	_ok(ModuleDefsScript.ability_stacking(&"radar") == &"per_instance",
		"雷达 = per_instance")
	_ok(ModuleDefsScript.ability_stacking(&"不存在的能力") == &"per_instance",
		"未知类型缺省 per_instance")

	# ---- 2) 声明抽查 ----
	var w = AbilitiesScript.Weapon.new()
	var w_in := w.input_wiring()
	_ok(w_in.size() == 1 and String(w_in[0]["id"]) == "trigger"
		and String(w_in[0]["semantic"]) == "fire", "武器声明扳机口")
	var w_out := w.output_wiring()
	_ok(w_out.size() == 1 and String(w_out[0]["id"]) == "muzzle",
		"武器声明 muzzle 口")
	var f = AbilitiesScript.Fulton.new()
	_ok(f.output_wiring().is_empty(), "富尔顿不声明 muzzle（回收钩无炮口速度）")
	var r = AbilitiesScript.Radar.new()
	var r_in := r.input_wiring()
	var r_out := r.output_wiring()
	_ok(r_in.size() == 2 and String(r_in[0]["id"]) == "aim"
		and String(r_in[1]["id"]) == "muzzle", "雷达声明 aim/muzzle 输入")
	_ok(r_out.size() == 2 and String(r_out[0]["id"]) == "target"
		and String(r_out[1]["id"]) == "locked", "雷达声明 target/locked 输出")
	var m = AbilitiesScript.Missile.new()
	_ok(m.input_wiring().size() == 1 and String(m.input_wiring()[0]["id"]) == "lock"
		and String(m.input_wiring()[0]["default"]) == "none", "导弹声明 lock 口（默认无来源）")
	var ma = AbilitiesScript.MouseAim.new()
	_ok(ma.input_wiring().size() == 1 and String(ma.input_wiring()[0]["id"]) == "aim"
		and ma.output_wiring().size() == 2, "鼠标瞄准声明 aim 进 cw/ccw 出")
	var tai = AbilitiesScript.TurretAI.new()
	_ok(tai.input_wiring().is_empty(), "AI 炮塔零声明（雷达自扫不被自动聚合改掉）")
	tai.manual_aim = true
	_ok(tai.input_wiring().size() == 2, "manual_aim 打开 → aim/trigger 两口")

	# ---- 3) 奇偶校验：手写 wiring ⊆ 自动聚合 ----
	# 主表每条模块造一遍（带手写接线的），手写声明的每个口必须出现在构建产物里。
	# id 对不上时按语义兜底（damaged/destroyed 这类面板口允许换 id）。
	# 注意 raw_entry 是 flatten 后的扁平表：手写接线在顶层 inputs/outputs 键上。
	var missing: Array = []
	for id in ModuleDefsScript.ids():
		var raw := ModuleDefsScript.raw_entry(id)
		var hand_in: Array = raw.get("inputs", [])
		var hand_out: Array = raw.get("outputs", [])
		if hand_in.is_empty() and hand_out.is_empty():
			continue
		wired += 1
		var d = ModuleDefsScript.get_module(StringName(String(id)))
		if d == null:
			missing.append("%s（构建失败）" % id)
			continue
		var in_ids := _port_ids(d.input_ports)
		var in_sems := _port_semantics(d.input_ports)
		for p in hand_in:
			var pid := String(p.get("id", ""))
			var sem := String(p.get("semantic", ""))
			if not (pid in in_ids) and not (sem in in_sems):
				missing.append("%s 输入 %s(%s)" % [id, pid, sem])
		var out_ids := _port_ids(d.output_ports)
		var out_sems := _port_semantics(d.output_ports)
		for p in hand_out:
			var pid2 := String(p.get("id", ""))
			var sem2 := String(p.get("semantic", ""))
			if not (pid2 in out_ids) and not (sem2 in out_sems):
				missing.append("%s 输出 %s(%s)" % [id, pid2, sem2])
	_ok(missing.is_empty(),
		"奇偶校验：主表 %d 条手写接线全部被自动聚合覆盖%s"
		% [wired, "" if missing.is_empty() else "；缺口：" + str(missing)])

	# ---- 4) 唯一型去重 ----
	var entry := {
		"id": "test:double_handbrake",
		"polygon": [[-10, -10], [10, -10], [10, 10], [-10, 10]],
		"material": "armor",
		"abilities": [{"type": "handbrake"}, {"type": "handbrake"}],
	}
	var dd = ModuleDefsScript._build(ModuleDefsScript.flatten(entry), "test:double_handbrake")
	_ok(dd != null and dd.abilities.size() == 1,
		"唯一型去重：两个手刹只留一个（%d）" % (dd.abilities.size() if dd != null else -1))

	# ---- 5) 锻造链：产物无 wiring 也能聚合 ----
	var rect := PackedVector2Array([Vector2(-30, -14), Vector2(30, -14),
		Vector2(30, 14), Vector2(-30, 14)])
	var fe := ForgeRulesScript.build_entry("接线试炮", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"weapon", "at": Vector2.ZERO, "preset": "core:abbot"}])
	_ok(not fe.has("wiring"), "锻造产物不再写 wiring 块")
	var fd = ModuleDefsScript._build(ModuleDefsScript.flatten(fe), "test:forged_wire")
	_ok(fd != null and ("trigger" in _port_ids(fd.input_ports)),
		"锻造直射炮：trigger 自动聚合")
	_ok(fd != null and ("muzzle" in _port_ids(fd.output_ports))
		and ("damaged" in _port_ids(fd.output_ports)),
		"锻造直射炮：muzzle + 面板口自动聚合")
	var fe2 := ForgeRulesScript.build_entry("接线试雷达", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"radar", "at": Vector2.ZERO}])
	var fd2 = ModuleDefsScript._build(ModuleDefsScript.flatten(fe2), "test:forged_radar")
	_ok(fd2 != null and ("target" in _port_ids(fd2.output_ports))
		and ("locked" in _port_ids(fd2.output_ports)),
		"锻造雷达：target/locked 自动聚合（旧踩坑不再复现）")
	var fe3 := ForgeRulesScript.build_entry("接线试炮塔", rect, &"weapon",
		[{"id": "front", "angle": 0}],
		[{"type": &"turret", "at": Vector2.ZERO}])
	var fd3 = ModuleDefsScript._build(ModuleDefsScript.flatten(fe3), "test:forged_turret")
	var tai3 = fd3.abilities[0] if fd3 != null and not fd3.abilities.is_empty() else null
	_ok(tai3 != null and bool(tai3.get("manual_aim"))
		and ("aim" in _port_ids(fd3.input_ports)) and ("trigger" in _port_ids(fd3.input_ports)),
		"锻造通用炮塔：manual_aim=true → aim/trigger 聚合（鼠标指哪打哪保留）")

	print("[ability_wiring] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
