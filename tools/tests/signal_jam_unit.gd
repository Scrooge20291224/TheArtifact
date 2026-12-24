extends Node2D

## 【测试工装 · 不属于引擎】干扰机与 EMP 噪声场（TESTPLAN 57-E · DESIGN §28.4 / §28.5）。
##
## **判据表在 JSON 里**（`tools/tests/signal/cases/e4_jam_field.json`）：
## 一行 = 一种摆场（kind）+ 一条期望，加口径只改表、不动脚本。
##   link        基准：310px 链路，场上没有干扰机
##   jammer      干扰机摆在离 A 的无线模块 jam_dist 处（噪声按距离衰减）
##   self        干扰机与 A 的无线模块重合 —— 全局噪声含自己，一台干扰机是双刃剑
##   fuel_out    干扰机断油 → 噪声当场从场上消失
##   fuel_burn   常开耗油：跑一段时长后油箱掉了多少
##   emp         EMP 干扰条直接当噪声功率（§28.5"不新增第二套数值"）
##   emp_jammer  EMP 与干扰机叠加在同一份噪声场
##
## 真车来自 `player_demo`（自带 `core:wl1_link`，620 → d0=310）；干扰机是内容件
## `core:jammer`（jam_power 0.35）+ 一块 10 秒油箱，摆成一台独立的小车。
##
## 用法：godot --headless --path . res://tools/tests/signal_jam_unit.tscn
## 退出码 = 失败条数（0 = 全过）。会动账本：先备份、测完写回。

const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const FleetSpawn = preload("res://engine/strategy/fleet_spawn.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")
const SignalField = preload("res://engine/sim/rules/signal_field.gd")

const CASES := "res://tools/tests/signal/cases/e4_jam_field.json"
const FLAT := "res://tools/tests/signal/levels/e1_link.json"
const D0 := 310.0

var _pass := 0
var _fail := 0
var _backup := ""
var _arena = null
var _a = null
var _b = null
var _jam_body = null
var _tank = null


func _ready() -> void:
	_backup = _read(PlayerFleet.PATH)
	PlayerFleet.clear()
	ContentResolver.set_level_file(FLAT)
	_arena = ArenaScene.instantiate()
	add_child(_arena)
	for _i in 20:
		await get_tree().physics_frame
	_build()
	if _a == null or _b == null or _jam_body == null:
		_check(false, "场上的车没造出来")
	else:
		_run(CASES)
	PlayerFleet.clear()
	_restore(PlayerFleet.PATH, _backup)
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _build() -> void:
	_a = _spawn_car("sig:a")
	_b = _spawn_car("sig:b")
	if _a == null or _b == null:
		return
	_check(_a.pair_wireless(_b.wireless_module()), "两台车配对成功（各自一块 core:wl1_link）")
	var jd = ModuleDefs.get_module(&"core:jammer")
	_check(jd != null and jd.jam_power > 0.0,
		"内容件 core:jammer 存在且 jam_power > 0（%.2f）" % (jd.jam_power if jd != null else 0.0))
	if jd == null:
		return
	_jam_body = _arena.bake.spawn_component([
		{"def": jd, "xform": Transform2D.IDENTITY},
		{"def": DemoDefs.fuel_tank(10.0), "xform": Transform2D(0.0, Vector2(-40.0, 0.0))},
	])
	_arena.assemblies.append(_jam_body)
	for m in _jam_body.modules:
		if m.def.fuel_seconds > 0.0:
			_tank = m
	_check(_tank != null, "干扰机车上带一块油箱（10 秒）")


func _run(path: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_check(false, "读不到判据表 %s" % path)
		return
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	if not (doc is Dictionary):
		_check(false, "%s 不是合法 JSON 对象" % path)
		return
	var link := float(doc.get("link_dist", 310.0))
	if absf(float(doc.get("d0", D0)) - D0) > 0.01:
		_check(false, "表里的 d0=%.0f 与 core:wl1_link 的半量程不一致" % float(doc.get("d0", D0)))
	var cases: Array = doc.get("cases", [])
	_check(not cases.is_empty(), "%s 至少有一条判据" % path.get_file())
	for c in cases:
		_reset(link)
		var kind := String(c.get("kind", ""))
		match kind:
			"link":
				_place_jammer(5000.0)
			"jammer", "emp_jammer":
				_place_jammer(float(c.get("jam_dist", 0.0)))
			"self":
				_place_jammer(0.0)
			"fuel_out":
				_place_jammer(float(c.get("jam_dist", 0.0)))
				_tank.fuel = 0.0
				_a.refresh_wireless_link()
			"emp":
				_a.wireless_module().add_jam(float(c.get("jam_amount", 0.0)))
				_a.refresh_wireless_link()
			"fuel_burn":
				pass
			_:
				_check(false, "%s 的 kind=%s 不认识" % [String(c.get("name", "?")), kind])
				continue
		if kind == "emp_jammer":
			_a.wireless_module().add_jam(float(c.get("jam_amount", 0.0)))
			_a.refresh_wireless_link()
		if kind == "fuel_burn":
			_check_burn(c)
		else:
			_check_link(c, link)


## 每行都从干净状态起：链路距离复位、干扰机挪出场、干扰条清零、油箱加满。
func _reset(link: float) -> void:
	_place(_a, Vector2(-link * 0.5, 0.0))
	_place(_b, Vector2(link * 0.5, 0.0))
	for m in _a.modules:
		m.jam = 0.0
	for m in _b.modules:
		m.jam = 0.0
	if _tank != null:
		_tank.fuel = _tank.def.fuel_seconds
	# 5000px 在场内（PHYS_BOUND 6000）但远到噪声可忽略：不把刚体摆到场外再让引擎拽回来
	_place_jammer(5000.0)


## 干扰机相对 **A 的无线模块**（接收端）摆位：噪声按它到接收端的距离衰减。
func _place_jammer(dist: float) -> void:
	var at: Vector2 = _a.module_world_position(_a.wireless_module())
	_place(_jam_body, at + Vector2(dist, 0.0))
	_a.refresh_wireless_link()


func _check_link(c: Dictionary, link: float) -> void:
	var label := String(c.get("name", "?"))
	var d := _link_dist()
	_check(absf(d - link) < 2.0, "%s｜摆场链路 %.1f px（名义 %.0f）" % [label, d, link])
	if c.has("expect_quality"):
		var want := float(c["expect_quality"])
		_check(absf(_a.link_quality - want) <= 0.02,
			"%s → quality %.3f（期望 %.3f）" % [label, _a.link_quality, want])
	if c.has("expect_latency"):
		var want_ms := float(c["expect_latency"])
		var got: float = _a.uplink_latency
		var got_s := "断链 −1" if got < 0.0 else "%.1f ms" % got
		var want_s := "断链 −1" if want_ms < 0.0 else "%.1f ms" % want_ms
		var tol := 1.5 if want_ms >= 0.0 else 0.01
		_check(absf(got - want_ms) <= tol, "%s → %s（期望 %s）" % [label, got_s, want_s])


## 常开耗油：干扰机没有推进器，油耗全部来自 `jam_power`。
## `_burn_fuel(seconds)` 一次调用等价于连续跑这么久（曲线是逐帧线性积分）。
func _check_burn(c: Dictionary) -> void:
	var label := String(c.get("name", "?"))
	var seconds := float(c.get("seconds", 2.0))
	var lo := float(c.get("expect_fuel_loss_min", 0.0))
	var hi := float(c.get("expect_fuel_loss_max", 99.0))
	var before: float = _tank.fuel
	_jam_body._burn_fuel(seconds)
	var lost: float = before - _tank.fuel
	_check(lost >= lo and lost <= hi,
		"%s → %.3f 秒油（期望 %.2f–%.2f）" % [label, lost, lo, hi])
	# 断油后：既不耗油、也不再发声（引擎在噪声场里把它剔掉，见 E4-6）
	_tank.fuel = 0.0
	_jam_body._burn_fuel(seconds)
	_check(is_equal_approx(_tank.fuel, 0.0), "%s｜断油后不再扣油（剩 %.3f）" % [label, _tank.fuel])
	var jammers: Array = _a.jam_sources_at(_a.wireless_module())
	_check(jammers.is_empty(), "%s｜断油后噪声场里没有源（%d 个）" % [label, jammers.size()])


func _link_dist() -> float:
	return _a.module_world_position(_a.wireless_module()) \
		.distance_to(_b.module_world_position(_b.wireless_module()))


func _spawn_car(id: String):
	PlayerFleet.import_ship({"id": id, "kind": "npc", "npc": "player_demo", "cell": [94, 94]})
	var rec: Dictionary = PlayerFleet.find(id)
	if rec.is_empty():
		return null
	var sp: Dictionary = FleetSpawn.spawn(_arena.bake, rec)
	if sp.is_empty():
		return null
	var asm = sp["asm"]
	if not _arena.assemblies.has(asm):
		_arena.assemblies.append(asm)
	return asm


func _place(asm, pos: Vector2) -> void:
	asm.position = pos
	asm.rotation = 0.0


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
