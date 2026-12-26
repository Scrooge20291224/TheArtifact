extends Node2D

## 【回归 · 0.0.6 富尔顿命中后处理】验真实 arena_view 接住了 `bus.fulton_resolved`：
##   ① 真实命中 → 3 秒窗口 → 结算 → 入账 / 撤场 / 提示（不靠手工 emit 造结果）；
##   ② 未挂上（LAYER_MISS）：不动账本、不撤场、只留「脱钩未成」提示；
##   ③ 收容失败（LAYER_RUIN）：撤场并剔副本，但不进舰队账本。
##
## 用法：godot --headless --path . res://tools/tests/fulton_resolve_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const GameSession = preload("res://game/scenes/game_session.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const FultonRulesScript = preload("res://engine/sim/rules/fulton_rules.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

const STEP := 0.05

var _pass := 0
var _fail := 0
var _ledger_backup := ""
var _arena = null


func _ready() -> void:
	_ledger_backup = _read_text(PlayerFleet.PATH)
	PlayerFleet.clear()
	ContentResolver.set_level_file(
		"res://tools/tests/signal/levels/e9_fulton_manual.json")
	GameSession.level_id = &"e9_fulton_manual"
	_arena = ArenaViewScene.instantiate()
	add_child(_arena)
	for _i in 30:
		await get_tree().physics_frame
	_t_branches()
	_t_real_chain()
	print("[fulton_resolve] 通过 %d · 失败 %d" % [_pass, _fail])
	PlayerFleet.clear()
	_restore_ledger()
	await get_tree().process_frame
	get_tree().quit(_fail)


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[fulton_resolve] PASS  ", msg)
	else:
		_fail += 1
		print("[fulton_resolve] FAIL  ", msg)


func _npc_record(npc_id: String) -> Dictionary:
	var npcs: Array = _arena.get_meta(&"level_load", {}).get("npcs", [])
	for r in npcs:
		if r is Dictionary and String(r.get("npc", "")) == npc_id:
			return r
	return {}


func _fulton_of(p) -> Array:
	for e in p.abilities:
		if e["ability"] is AbilitiesScript.Fulton:
			return [e["ability"], e["module"]]
	return []


func _flash_text() -> String:
	var f: Array = _arena._fulton_flash
	return String(f.back()["text"]) if not f.is_empty() else ""


func _has_fleet_ship(base: String) -> bool:
	for v in PlayerFleet.vehicles():
		if String(v.get("id", "")).begins_with("fulton:%s@" % base):
			return true
	return false


## 先走两条"直接结算"分支：目标不重复利用，按顺序 MISS → RUIN（RUIN 后撤场）。
func _t_branches() -> void:
	var sim = _arena.sim
	var p = sim.player_assembly
	var rec := _npc_record("e9_struggle_target")
	var target = rec.get("asm", null)
	_ok(is_instance_valid(target), "挣扎靶就位（分支测试目标）")
	var pair := _fulton_of(p)
	_ok(not pair.is_empty(), "玩家带富尔顿装置")
	if not is_instance_valid(target) or pair.is_empty():
		return
	var n0: int = sim.assemblies.size()

	# ① 未挂上：什么都没发生，只在目标原地留一行提示
	sim.bus.fulton_resolved.emit(p, pair[1], target,
		{"layer": FultonRulesScript.LAYER_MISS, "attached": false})
	_ok(sim.assemblies.has(target) and sim.assemblies.size() == n0,
		"LAYER_MISS：目标留在场上")
	_ok(not bool(rec.get("captured", false)), "LAYER_MISS：记录未打 captured")
	_ok(_flash_text() == "富尔顿：脱钩未成", "LAYER_MISS：提示「脱钩未成」")
	_ok(not _has_fleet_ship("e9_struggle_target"), "LAYER_MISS：账本未新增")

	# ② 收容失败：撤场、剔副本，但不进账本
	sim.bus.fulton_resolved.emit(p, pair[1], target,
		{"layer": FultonRulesScript.LAYER_RUIN, "attached": true})
	_ok(not sim.assemblies.has(target), "LAYER_RUIN：目标当场撤场")
	_ok(bool(rec.get("captured", false)), "LAYER_RUIN：这一格的副本被剔除")
	_ok(_flash_text() == "富尔顿：收容失败（已损毁）",
		"LAYER_RUIN：提示「收容失败（已损毁）」")
	_ok(not _has_fleet_ship("e9_struggle_target"), "LAYER_RUIN：不进舰队账本")


## 真实链路：弹头贴上静止靶 → 起窗口 → 采样 3 秒 → FultonRules.resolve 定层 →
## bus.fulton_resolved → arena_view._on_fulton_resolved 入账 + 撤场 + 提示。
func _t_real_chain() -> void:
	var sim = _arena.sim
	var p = sim.player_assembly
	var pair := _fulton_of(p)
	var rec := _npc_record("pull_target")
	var target = rec.get("asm", null)
	if not is_instance_valid(target) or pair.is_empty():
		_ok(false, "真实链路前置条件不足")
		return
	var ab: AbilitiesScript.Fulton = pair[0]
	var fm = pair[1]

	# 贴到 100px 内（leash 560px 内，静止靶 R≈0，保证窗口跑满）
	target.global_position = p.global_position + Vector2(100.0, 0.0)
	# 选一个使静止靶落在「完好收容」区间的固定种子，避免概率抽样抖动
	var rng := RandomNumberGenerator.new()
	var seed_v := 1
	while seed_v < 1000:
		rng.seed = seed_v
		if rng.randf() > 0.70:
			break
		seed_v += 1
	fm.set_state(ab.seed_key, seed_v)

	ab.on_hit(p, fm, target.modules[0], &"impact")
	_ok(fm.get_state(&"fulton_target", null) == target,
		"命中 → 起窗口（窗口挂在目标车上）")
	_ok(_arena._has_fulton_window(), "视图检测到窗口在跑")

	for _i in 70:
		if fm.get_state(&"fulton_target", null) == null:
			break
		ab.tick(p, fm, STEP)
	_ok(ab.progress_of(fm) == 0.0, "3 秒窗口跑完并清掉状态")
	_ok(_flash_text() == "富尔顿：到手", "结算提示「富尔顿：到手」")
	_ok(not sim.assemblies.has(target), "到手后当场撤场")
	_ok(bool(rec.get("captured", false)), "这一格副本打 captured（离场不再写回）")
	_ok(_has_fleet_ship("pull_target"), "捕获车写进舰队账本")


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
