extends Node2D

## 【回归 · 富尔顿触发口径（2026-12-26 用户定音）】
## 任何弹头只对发射器从属逻辑树上的模块做碰撞豁免；目标车部分模块被黑客模块
## 控制后：
##   ① 打在已归入我逻辑树的模块 → 穿过去，不起富尔顿窗口；
##   ② 打在其余未被控制的模块 → 一定触发 Fulton 窗口，开始倒计时；
##   ③ 倒计时结束判决成功 → **整个装配体**离场加入舰队，不看哪些模块属于我。
##
## 用法：godot --headless --path . res://tools/tests/fulton_partial_control_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const GameSession = preload("res://game/scenes/game_session.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

const STEP := 0.05

var _pass := 0
var _fail := 0
var _ledger_backup := ""


func _ready() -> void:
	_ledger_backup = _read_text(PlayerFleet.PATH)
	PlayerFleet.clear()
	ContentResolver.set_level_file(
		"res://tools/tests/signal/levels/e9_fulton_manual.json")
	GameSession.level_id = &"e9_fulton_manual"
	var arena = ArenaViewScene.instantiate()
	add_child(arena)
	for _i in 30:
		await get_tree().physics_frame
	_run(arena)
	print("[fulton_partial] 通过 %d · 失败 %d" % [_pass, _fail])
	PlayerFleet.clear()
	_restore_ledger()
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[fulton_partial] PASS  ", msg)
	else:
		_fail += 1
		print("[fulton_partial] FAIL  ", msg)


func _run(arena) -> void:
	var sim = arena.sim
	var p = sim.player_assembly
	var npcs: Array = sim.get_meta(&"level_load", {}).get("npcs", [])
	var rec: Dictionary = {}
	var target = null
	for r in npcs:
		if r is Dictionary and String(r.get("npc", "")) == "pull_target":
			rec = r
			target = r["asm"]
			break
	if not is_instance_valid(target) or not is_instance_valid(p):
		_ok(false, "前置：玩家车与静止靶就位")
		return
	# E9 手测车只有富尔顿装置，没有无线模块；用引擎既有 add_module 接一块天线，
	# 才能构造出"跨刚体父边归玩家核心"的真实拓扑（不新增任何测试专用机制）。
	var wl_def = ModuleDefs.get_module(&"core:wl1_link")
	_ok(wl_def != null, "前置：内容表有无线模块 core:wl1_link")
	p.add_module(sim.bake.make_module(wl_def), Transform2D(0.0, Vector2(0.0, -50.0)))

	var pair: Array = []
	for e in p.abilities:
		if e["ability"] is AbilitiesScript.Fulton:
			pair = [e["ability"], e["module"]]
			break
	_ok(not pair.is_empty() and target.wireless_module() != null
		and p.wireless_module() != null,
		"前置：玩家带富尔顿装置与无线模块，靶车带无线模块")
	if pair.is_empty():
		return
	var ab: AbilitiesScript.Fulton = pair[0]
	var fm = pair[1]

	# 用引擎既有拓扑把靶车的第一块模块挂到玩家逻辑树（黑客模块控制后的真实形状）：
	# 跨刚体父边靠活入侵关系导电，与夺取/入侵完全同一条 owner_root / conducts 判据。
	var my_core = p.control_core()
	target.add_intrusion(p)
	# 核心模块自己永远是根，只能挑一块非核心模块挂到玩家逻辑树下
	var controlled = null
	var free = null
	for m in target.modules:
		if m.def.is_core:
			continue
		if controlled == null:
			controlled = m
		else:
			free = m
	_ok(controlled != null and free != null, "靶车有非核心模块可对照")
	controlled.connected_by = my_core
	_ok(target.owner_root(controlled) == my_core,
		"被控制模块沿 owner_root 归到玩家核心")
	_ok(target.owner_root(free) != my_core,
		"其余模块仍不归玩家核心")

	# ① 打被控制模块：豁免、不起窗口
	ab.on_hit(p, fm, controlled, &"impact")
	_ok(fm.get_state(&"fulton_target", null) == null,
		"打在已归入我逻辑树的模块上：不起窗口（穿过去）")

	# ② 打未被控制模块：一定起窗口，视图开始画气球与倒计时环
	target.global_position = p.global_position + Vector2(100.0, 0.0)
	var rng := RandomNumberGenerator.new()
	var seed_v := 1
	while seed_v < 1000:
		rng.seed = seed_v
		if rng.randf() > 0.70:
			break
		seed_v += 1
	fm.set_state(ab.seed_key, seed_v)
	ab.on_hit(p, fm, free, &"impact")
	_ok(fm.get_state(&"fulton_target", null) == target,
		"打在未被控制的模块上：起窗口（挂在整车）")
	_ok(arena._has_fulton_window(), "窗口期间视图有富尔顿窗口可画")

	# ③ 倒计时跑完 → 判决成功 → 整个装配体离场入队
	for _i in 70:
		if fm.get_state(&"fulton_target", null) == null:
			break
		ab.tick(p, fm, STEP)
	_ok(String(arena._fulton_flash.back()["text"]) == "富尔顿：到手",
		"倒计时结束：结算提示「富尔顿：到手」")
	_ok(not sim.assemblies.has(target), "成功离场：整个装配体从场上撤走")
	_ok(bool(rec.get("captured", false)), "成功离场：这一格副本打 captured")
	_ok(_has_fleet_ship("pull_target"), "成功离场：整个装配体加入舰队账本")


func _has_fleet_ship(base: String) -> bool:
	for v in PlayerFleet.vehicles():
		if String(v.get("id", "")).begins_with("fulton:%s@" % base):
			return true
	return false


func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


func _restore_ledger() -> void:
	if _ledger_backup.is_empty():
		return
	var f := FileAccess.open(PlayerFleet.PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(_ledger_backup)
		f.close()
