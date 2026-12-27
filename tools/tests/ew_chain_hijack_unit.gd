extends Node2D

## 【测试工装 · 不属于引擎】链式拓扑的逐格夺取（用户 2026-12-27 bug 复现）。
##
## 用户场景：敌车 核心←上级←无线 一条链，无线模块被夺取后要能继续向上夺上级。
## signal_duel_unit ⑥ 的靶车是星形（hull 直连 wl），盖不住这条链。
##
## 用法：godot --headless --path . res://tools/tests/ew_chain_hijack_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")

const FLAT := "res://tools/tests/signal/levels/e1_link.json"
const DT := 1.0 / 60.0

var _pass := 0
var _fail := 0
var _backup := ""
var _arena = null
var _atk = null   # 攻方：hull + hacker + wl
var _tgt = null   # 守方链：hull(核) — mid(上级) — wl(无线)，链式链接


func _ready() -> void:
	_backup = _read(PlayerFleet.PATH)
	PlayerFleet.clear()
	ContentResolver.set_level_file(FLAT)
	_arena = ArenaScene.instantiate()
	add_child(_arena)
	for _i in 20:
		await get_tree().physics_frame
	_build()
	await _run()
	PlayerFleet.clear()
	_restore(PlayerFleet.PATH, _backup)
	print("[chain_hijack] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[chain_hijack] PASS  ", what)
	else:
		_fail += 1
		print("[chain_hijack] FAIL  ", what)


func _build() -> void:
	var hull = ModuleDefs.get_module(&"core:hull_track")
	var wl = ModuleDefs.get_module(&"core:wl1_link")
	var hack = ModuleDefs.get_module(&"core:hacker")
	var aim = ModuleDefs.get_module(&"core:s1_aim")
	if hull == null or wl == null or hack == null or aim == null:
		_check(false, "内容件缺失")
		return
	_atk = _spawn([hull, hack, wl])
	_tgt = _spawn([hull, aim, wl])
	for b in [_atk, _tgt]:
		for i in range(1, b.modules.size()):
			_arena.sim.bake.link(b.modules[0], b.modules[i])
	# 守方改链式：核心—上级—无线（拆掉 核心↔无线，补 上级↔无线）
	var t_hull: ArtifactModule = _tgt.modules[0]
	var t_mid: ArtifactModule = _tgt.modules[1]
	var t_wl: ArtifactModule = _tgt.modules[2]
	t_hull.links = t_hull.links.filter(func(w): return w.get_ref() != t_wl)
	t_wl.links = t_wl.links.filter(func(w): return w.get_ref() != t_hull)
	_arena.sim.bake.link(t_mid, t_wl)
	for b in [_atk, _tgt]:
		b.freeze = true
		b.controller_module = b.modules[0]
		b.refresh_links()
	_arena.sim.player_assembly = _atk
	_place(_atk, Vector2(0.0, 0.0))
	_place(_tgt, Vector2(80.0, 0.0))
	await get_tree().physics_frame
	# 拓扑自证：无线的树上上级确实是 mid（BFS 父 = mid，不是核心）
	_check(t_wl.connected_by == t_mid, "链式拓扑成立：无线的逻辑父 = 上级 mid")
	_check(_tgt.owner_root(t_wl) == t_hull, "归属完好：无线仍归守方核心")


func _run() -> void:
	var t_hull: ArtifactModule = _tgt.modules[0]
	var t_mid: ArtifactModule = _tgt.modules[1]
	var t_wl: ArtifactModule = _tgt.modules[2]
	# ① U 建信道 + 选无线 + K 打满 → 无线被夺
	_arena._toggle_link_with(_tgt, _atk.wireless_module())
	_check(_tgt.intrusion_from(_atk) != null, "U 建立入侵信道")
	_arena.hijack_sel = [t_wl]
	_check(_arena.hijack_sel == [t_wl], "第一格：无线模块右键选中")
	for _i in 7:
		_arena._hijack_step(DT, true)
	_check(_tgt.owner_root(t_wl) == _atk.control_core(), "无线模块被夺（归攻方）")
	_check(_tgt.intrusion_from(_atk) != null, "夺取后入侵信道保留")
	# ② 用户 bug 主判据：scope 要推进到无线的上级 mid
	var scope: Array = _atk.capture_scope
	_check(scope.has(t_mid), "D2′ scope 推进含上级 mid（实际 %d 块：%s）" % [
		scope.size(), ", ".join(scope.map(func(x): return String(x.def.id)))])
	_check(_arena._is_hijackable(t_mid), "上级 mid 过 _is_hijackable 全部闸门")
	# ③ 选上级 → 开打 → 打满 → 攻根
	_arena.hijack_sel = [t_mid]
	_arena._hijack_step(DT, true)   # 先开场
	var q2: float = _atk.link_quality_to(_tgt)
	var pull2: float = _arena._hijack_pull(t_mid, null)
	for _i in 30:
		if _duel_on(t_mid) == null:
			break
		_arena._hijack_step(DT, true)
	var dm = _duel_on(t_mid)
	print("[dbg] 第二格 q=%.3f pull=%.4f 剩余场=%s" % [q2, pull2, dm != null])
	_check(_tgt.owner_root(t_mid) == _atk.control_core(), "上级被夺（第二格完成）")
	var scope2: Array = _atk.capture_scope
	_check(scope2.has(t_hull), "第三格：敌核心进 scope（实际 %d 块）" % scope2.size())
	_arena.hijack_sel = [t_hull]
	_arena._hijack_step(DT, true)   # 先开场（循环里的判空会在开场前 break）
	for _i in 60:
		if _duel_on(t_hull) == null:
			break
		_arena._hijack_step(DT, true)
	_check(t_hull.state == TypesScript.State.DISABLED, "攻根完成：核心 DISABLED")


func _duel_on(m):
	for d in _arena.sim.duels:
		if d.target == m:
			return d
	return null


func _spawn(defs: Array):
	var specs: Array = [{"def": defs[0], "xform": Transform2D.IDENTITY}]
	var y := -34.0
	var bank_n := 0
	for i in range(1, defs.size()):
		var at := Vector2(60.0, 44.0 * bank_n) if defs[i].bank_size > 0 \
			else Vector2(0.0, y)
		if defs[i].bank_size <= 0:
			y -= 40.0
		else:
			bank_n += 1
		specs.append({"def": defs[i], "xform": Transform2D(0.0, at)})
	var asm = _arena.sim.bake.spawn_component(specs)
	if asm == null:
		_check(false, "spawn_component 失败")
	return asm


func _place(asm, pos: Vector2) -> void:
	if asm == null:
		return
	asm.position = pos
	asm.rotation = 0.0


func _read(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	var s = f.get_as_text()
	f.close()
	return s


func _restore(path: String, text: String) -> void:
	if text.is_empty():
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()
