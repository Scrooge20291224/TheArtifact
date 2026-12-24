extends Node2D

## 【测试工装 · 不属于引擎】黑客拔河读条（TESTPLAN 57-D1..D4 · DESIGN §28.4）。
##
## **判据表在 JSON 里**（`tools/tests/signal/cases/e5_pull.json`）：
## 一行 = 一种摆场（kind / channel / link_dist / jammers / defending）+ 一条期望。
## 加口径只改表、不动脚本。
##   rate    按秒推进（守方停手可单独量攻方速率）
##   tap     连打 N 次（次数不变，冲量按链路质量缩放）
##   break   质量跌破 0.05 → 进度归零 + 关系断开
##   finish  打满 → 那一块被制服（DISABLED）
##
## 场上有三种车，全部由脚本 bake 出来（关卡只给地形）：
##   A 攻方：core:hull_track + 黑客 + core:wl1_link    （远程入侵的资格凭证是黑客）
##   B 守方：core:hull_track + core:wl1_link
##   B′ 守方带黑客：同上 + 黑客（回拽 0.6+0.8，硬推必输）
## 干扰机 = 内容件 core:jammer + 10 秒油箱，重合摆在**攻方无线模块**上（噪声按接收端量）。
##
## 车全部 freeze：摆位即事实，测的是读条口径，不是物理漂移。
##
## 用法：godot --headless --path . res://tools/tests/signal_pull_unit.tscn
## 退出码 = 失败条数（0 = 全过）。会动账本：先备份、测完写回。

const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")
const IntrusionRules = preload("res://engine/sim/rules/intrusion_rules.gd")
const TypesScript = preload("res://engine/core/types.gd")

const CASES := "res://tools/tests/signal/cases/e5_pull.json"
const FLAT := "res://tools/tests/signal/levels/e1_link.json"
const D0 := 310.0
## 与引擎同频的步长：判据表里的 seconds 按它积分。
const DT := 1.0 / 60.0
## 没用到的车停这儿（远到不干扰链路，也不出 `_all_bodies` 的噪声场）
const FAR := Vector2(3200.0, 2400.0)

var _pass := 0
var _fail := 0
var _backup := ""
var _arena = null
var _atk = null
var _tgt = null
var _tgt_h = null
var _jammers: Array = []


func _ready() -> void:
	_backup = _read(PlayerFleet.PATH)
	PlayerFleet.clear()
	ContentResolver.set_level_file(FLAT)
	_arena = ArenaScene.instantiate()
	add_child(_arena)
	for _i in 20:
		await get_tree().physics_frame
	_build()
	if _atk == null or _tgt == null or _tgt_h == null or _jammers.is_empty():
		_check(false, "场上的车没造出来")
	else:
		_run(CASES)
	PlayerFleet.clear()
	_restore(PlayerFleet.PATH, _backup)
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _build() -> void:
	var hull = ModuleDefs.get_module(&"core:hull_track")
	var wl = ModuleDefs.get_module(&"core:wl1_link")
	var jam = ModuleDefs.get_module(&"core:jammer")
	# 攻方用**内容件** core:hacker（不是 DemoDefs 的临时件）：装配台拼出来的车走的就是这条表
	var hack = ModuleDefs.get_module(&"core:hacker")
	_check(hull != null and wl != null and jam != null and hack != null,
		"内容件 core:hull_track / core:wl1_link / core:jammer / core:hacker 都在")
	if hull == null or wl == null or jam == null or hack == null:
		return
	_atk = _spawn([hull, hack, wl])
	_tgt = _spawn([hull, wl])
	_tgt_h = _spawn([hull, hack, wl])
	# 判据车补物理邻接（摆位是散开的，真实车的模块是焊在一起的）：
	# 核心 ↔ 其它模块，整台车一棵树——回拽的"子树规模"（D3）才有意义。
	for b in [_atk, _tgt, _tgt_h]:
		for i in range(1, b.modules.size()):
			_arena.bake.link(b.modules[0], b.modules[i])
		b.refresh_links()
	for _i in 2:
		_jammers.append(_spawn([jam, DemoDefs.fuel_tank(10.0)]))
	_check(_atk.hacker_power() > 0.0, "攻方黑客强度 %.2f（远程入侵的资格）" % _atk.hacker_power())
	_check(_tgt.hacker_power() <= 0.0, "守方 B 没有黑客模块（回拽只有规模项 0.333）")
	_check(absf(_tgt_h.hacker_power() - 0.8) < 0.001,
		"守方 B′ 黑客强度 %.2f（回拽 0.544 = 规模 0.5 + 黑客 0.044）" % _tgt_h.hacker_power())
	# 摆位即事实：读条口径与物理漂移无关，全部冻住
	for b in [_atk, _tgt, _tgt_h] + _jammers:
		b.freeze = true


func _run(path: String) -> void:
	var doc = _load_json(path)
	if not (doc is Dictionary):
		_check(false, "读不到判据表 %s" % path)
		return
	if absf(float(doc.get("d0", D0)) - D0) > 0.01:
		_check(false, "表里的 d0=%.0f 与 core:wl1_link 的半量程不一致" % float(doc.get("d0", D0)))
	var cases: Array = doc.get("cases", [])
	_check(not cases.is_empty(), "%s 至少有一条判据" % path.get_file())
	for c in cases:
		_play(c)


## 一种摆场：复位 → 摆位 → 开场 → 按 kind 量一条期望。
func _play(c: Dictionary) -> void:
	var label := String(c.get("name", "?"))
	var channel := String(c.get("channel", "wireless"))
	var dist := float(c.get("link_dist", 0.0))
	var jammers := int(c.get("jammers", 0))
	var tgt = _tgt_h if String(c.get("target", "plain")) == "hacker" else _tgt
	_reset()
	_place(_atk, Vector2(-dist * 0.5, 0.0))
	_place(tgt, Vector2(dist * 0.5, 0.0))
	var at: Vector2 = _atk.module_world_position(_atk.wireless_module())
	for i in mini(jammers, _jammers.size()):
		_place(_jammers[i], at)
	if jammers > _jammers.size():
		_check(false, "%s｜表里要 %d 台干扰机，场上只摆了 %d 台" % [label, jammers, _jammers.size()])

	var host = tgt
	var ch: StringName = IntrusionRules.CHANNEL_CAPTURE if channel == "capture" \
		else IntrusionRules.CHANNEL_WIRELESS
	var d: Dictionary = _arena.sim.duels.open(_atk, _target_module(tgt), ch)
	if d.is_empty():
		_check(false, "%s｜开不了这场（链路不成立 / 攻方没黑客模块？）" % label)
		return
	d["defending"] = bool(c.get("defending", true))
	d["progress"] = float(c.get("start", 0.0))

	if c.has("expect_quality"):
		var want := float(c["expect_quality"])
		var got: float = _atk.link_quality_to(host)
		_check(absf(got - want) <= 0.02, "%s｜攻方链路 quality %.3f（期望 %.3f）" % [label, got, want])

	var tol := float(c.get("tol", 0.01))
	match String(c.get("kind", "rate")):
		"rate":
			_tick_seconds(float(c.get("seconds", 1.0)))
			_expect_progress(label, d, float(c.get("expect_progress", 0.0)), tol)
		"tap":
			for _i in int(c.get("taps", 1)):
				_arena.sim.duels.tap(_atk, d["target"])
			_expect_progress(label, d, float(c.get("expect_progress", 0.0)), tol)
		"lose":
			# 挂机不出力：守方回拽把条子顶到 −1（反推满）→ D12 罚锁 + 关系断开
			_tick_seconds(float(c.get("seconds", 5.0)))
			var m = d["target"]
			_check(_arena.sim.duels.of_target(m).is_empty(),
				"%s｜守方反推满 → 这一场散场" % label)
			_check(_arena.sim.duels.is_locked(m),
				"%s｜D12 目标锁写入（%.2fs）" % [label, float(m.hack_lock_remaining)])
			_check(host.intrusion_from(_atk) == null,
				"%s｜攻方入侵关系断开" % label)
		"break":
			_tick_seconds(1.0 / 60.0)
			_check(float(d["progress"]) <= 0.0001,
				"%s｜进度归零（实际 %.3f）" % [label, float(d["progress"])])
			_check(_arena.sim.duels.of_target(d["target"]).is_empty(),
				"%s｜这场已经散场" % label)
			_check(host.intrusion_from(_atk) == null,
				"%s｜入侵关系已断开" % label)
		"finish":
			# 连打推满（0.0.6：冲量过顶即结算），再等 tick 走完收场
			for _i in int(c.get("taps", 5)):
				_arena.sim.duels.tap(_atk, d["target"])
			var ticks := 0
			while not _arena.sim.duels.of_target(d["target"]).is_empty() and ticks < 1200:
				_arena.sim.duels.tick(DT)
				ticks += 1
			var m = d["target"]
			_check(m.state == TypesScript.State.DISABLED,
				"%s｜目标模块被制服（state=%d）" % [label, int(m.state)])
			_check(1.0 - float(m.hp_ratio()) < 0.0001,
				"%s｜制服不掉血（完好度 %.2f）" % [label, float(m.hp_ratio())])
			_check(_arena.sim.duels.of_target(m).is_empty(), "%s｜打满即散场" % label)
		_:
			_check(false, "%s｜kind=%s 不认识" % [label, String(c.get("kind", ""))])


func _expect_progress(label: String, d: Dictionary, want: float, tol: float) -> void:
	var got := float(d["progress"])
	_check(absf(got - want) <= tol, "%s｜进度 %.3f（期望 %.3f ±%.3f）" % [label, got, want, tol])


## 每行都从干净状态起：场清空、全部车挪走、油箱加满。
func _reset() -> void:
	_arena.sim.duels.clear()
	# 上一用例可能把目标核心制服（D5-1）：复位状态与关系，避免串案
	for b in [_atk, _tgt, _tgt_h]:
		b.intrusions.clear()
		b.capture_scope.clear()
		for m in b.modules:
			m.state = TypesScript.State.ACTIVE
			m.hack_lock_remaining = 0.0
			m.hack_lock_core = null
		b.refresh_links()
	_place(_atk, FAR)
	_place(_tgt, FAR + Vector2(0.0, 200.0))
	_place(_tgt_h, FAR + Vector2(0.0, 400.0))
	for i in _jammers.size():
		_place(_jammers[i], FAR + Vector2(0.0, 600.0 + 200.0 * float(i)))
		for m in _jammers[i].modules:
			if m.def.fuel_seconds > 0.0:
				m.fuel = m.def.fuel_seconds


func _tick_seconds(seconds: float) -> void:
	for _i in int(round(seconds / DT)):
		_arena.sim.duels.tick(DT)


## 被夺的那一块：守方的核心（一台车一颗核心，读条就画在它上面）。
func _target_module(tgt):
	for m in tgt.modules:
		if m.def.is_core and m.is_active():
			return m
	return tgt.modules[0]


func _spawn(defs: Array):
	var specs: Array = [{"def": defs[0], "xform": Transform2D.IDENTITY}]
	var y := -34.0
	for i in range(1, defs.size()):
		# 容器件贴车体、无线件挂在车头右侧：所有车用同一套局部偏移，
		# 于是"两台车位置差 = 两块无线模块的距离"，判据表里的 link_dist 才成立。
		var at := Vector2(60.0, 0.0) if defs[i].bank_size > 0 else Vector2(0.0, y)
		specs.append({"def": defs[i], "xform": Transform2D(0.0, at)})
		y -= 40.0
	var asm = _arena.bake.spawn_component(specs)
	if asm == null:
		return null
	_arena.assemblies.append(asm)
	return asm


func _place(asm, pos: Vector2) -> void:
	if asm == null:
		return
	asm.position = pos
	asm.rotation = 0.0


func _load_json(path: String):
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	return doc


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)


func _read(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	var s := f.get_as_text()
	f.close()
	return s


func _restore(path: String, text: String) -> void:
	if text.is_empty():
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()
