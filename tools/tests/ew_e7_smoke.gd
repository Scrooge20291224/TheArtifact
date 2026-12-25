extends Node2D

## 【临时冒烟 · 验完即删】E7 EMP/对接手测场加载冒烟：
## set_level_file 指向 e7 → 实例化 arena_view → 等 load_level 完成 →
## 断言：玩家 build（e7_tool）带上 EMP 枪 / 捕获模块 / 黑客；
## 两台靶车就位；EMP 弹种登记为抛射体；靶车链式结构成立。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	ContentResolver.set_level_file(
		"res://tools/tests/signal/levels/e7_emp_capture_manual.json")
	var arena = ArenaViewScene.instantiate()
	add_child(arena)
	# 等 load_level 与首帧物理稳定
	for _i in 30:
		await get_tree().physics_frame
	var sim = arena.sim
	# 数据层：EMP 弹种 / EMP 枪 / 捕获模块 / 震荡器都登记上了
	_ok(ModuleDefsScript.is_ballistic(&"core:emp_round"),
		"core:emp_round 已登记为抛射体（EMP 枪的弹药引用能成立）")
	var emp_round = ModuleDefsScript.get_module(&"core:emp_round")
	_ok(emp_round != null and absf(emp_round.emp_charge - 0.34) < 0.001,
		"emp_round.emp_charge = %.2f（0.0.6 原数值）" % (emp_round.emp_charge if emp_round else -1.0))
	var capture_def = ModuleDefsScript.get_module(&"core:capture_unit")
	var has_capture_ability := false
	if capture_def != null:
		for ab in capture_def.abilities:
			if ab is AbilitiesScript.Capture:
				has_capture_ability = true
	_ok(has_capture_ability, "core:capture_unit 带 Capture 能力（强制对接资格）")
	var npcs: Array = sim.get_meta(&"level_load", {}).get("npcs", [])
	_ok(npcs.size() == 2, "两台靶车就位（npcs=%d）" % npcs.size())
	if npcs.size() < 2:
		return _finish()
	var tug = npcs[0]["asm"]
	var chain = npcs[1]["asm"]
	_ok(String(npcs[0]["npc"]) == "pull_target" and String(npcs[1]["npc"]) == "e7_orphan_target",
		"拔河靶 = pull_target · EMP 靶 = e7_orphan_target（竖链三块）")
	_ok(chain.has_active_core(), "EMP 靶车核心活着（链式结构的前提）")
	# 链式结构：hull → hacker → wl（connected_by 逐级上挂）。
	# 0.0.6 口径：`wireless_module()` 取模块表序第一块 is_active 的 bank 模块——
	# 黑客模块 bank_size > 0（加强版无线），所以在这台车上它先于 wl1_link 被选中。
	# 断言改按 def id 直查 wl1_link 的 connected_by（拓扑意图不变）。
	var wl = null
	for m in chain.modules:
		if String(m.def.id) == "core:wl1_link":
			wl = m
	_ok(wl != null and wl.connected_by != null
		and wl.connected_by != chain.control_core(),
		"wl1_link 挂在 hacker（中间块）下，不是直接挂核心——EMP 打满中间块才有下游游离段")
	# 玩家 build：EMP 枪 + 捕获模块 + 黑客都装上了
	var p = sim.player_assembly
	_ok(is_instance_valid(p), "玩家车就位")
	var gun_ok := false
	var cap_ok := false
	for e in p.abilities:
		if e["ability"] is AbilitiesScript.Weapon and not (e["ability"] is AbilitiesScript.Fulton):
			gun_ok = true
		if e["ability"] is AbilitiesScript.Capture:
			cap_ok = true
	_ok(gun_ok, "玩家带武器（EMP 枪，build e7_tool 生效）")
	_ok(cap_ok, "玩家带捕获模块（F 强制对接资格）")
	var hacker_ok := false
	for e in p.abilities:
		if e["ability"] is AbilitiesScript.Hacker and e["module"].is_active() \
				and p.owns_module(e["module"]):
			hacker_ok = true
	_ok(hacker_ok, "玩家带活的黑客模块（0.0.6 `_hacker_active` 口径：U 能建入侵链）")
	# 几何：两台靶车都在 EMP 枪射程内（弹速 520 × 寿命 2.0 ≈ 1040px）
	if is_instance_valid(p) and wl != null:
		var d_tug: float = p.global_position.distance_to(tug.global_position)
		var d_chain: float = p.global_position.distance_to(
			chain.module_world_position(wl))
		_ok(d_tug < 1040.0, "拔河靶距玩家 %.0f px（EMP 射程内）" % d_tug)
		_ok(d_chain < 1040.0, "EMP 靶车距玩家 %.0f px（EMP 射程内）" % d_chain)
	_finish()


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[e7_smoke] PASS  ", msg)
	else:
		_fail += 1
		print("[e7_smoke] FAIL  ", msg)


func _finish() -> void:
	print("[e7_smoke] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
