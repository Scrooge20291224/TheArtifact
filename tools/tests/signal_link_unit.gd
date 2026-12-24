extends Node2D

## 【测试工装 · 不属于引擎】电子战真实链路（TESTPLAN 阶段 57-B）。
##
## 验"两台真车摆在场地上，`refresh_wireless_link()` 读出的质量/延迟对不对"：
##   B1 平地 310px（半量程）→ quality≈0.5、latency≈125
##   B2 平地 155px → quality≈0.80、latency≈20
##   B3 连线穿满高墙 → quality = 无遮挡 × 0.35
##   B4 两车错开、视线绕过墙端 → 按无遮挡
##   B5 0.25s 节流：不到 0.25s 不刷新
##   B6 超 4 倍量程 → uplink_latency = −1（断链）
##
## 场地来自 JSON（`tools/tests/signal/levels/{e1_link,e2_blocked}.json`），车由脚本造：
## player_demo 自带 `core:wl1_link`（620 → d0=310），两台各取一台，`pair_wireless` 配对。
##
## 用法：godot --headless --path . res://tools/tests/signal_link_unit.tscn
## 退出码 = 失败条数（0 = 全过）。会动账本：先备份、测完写回。

const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const FleetSpawn = preload("res://engine/strategy/fleet_spawn.gd")
const SignalField = preload("res://engine/sim/rules/signal_field.gd")

const FLAT := "res://tools/tests/signal/levels/e1_link.json"
const WALL := "res://tools/tests/signal/levels/e2_blocked.json"
const D0 := 310.0

var _pass := 0
var _fail := 0
var _backup := ""


func _ready() -> void:
	_backup = _read(PlayerFleet.PATH)
	PlayerFleet.clear()

	await _t_flat(FLAT, false)
	await _t_wall(WALL)

	PlayerFleet.clear()
	_restore(PlayerFleet.PATH, _backup)
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## B1 / B2 / B5 / B6：平地，只动距离
func _t_flat(level_path: String, _unused: bool) -> void:
	ContentResolver.set_level_file(level_path)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 20:
		await get_tree().physics_frame
	var pair := _make_pair(arena)
	var a = pair[0]
	var b = pair[1]
	if a == null or b == null:
		_check(false, "平地：两台车没造出来")
		arena.queue_free()
		return

	# B1：半量程
	_place(b, Vector2(310.0, 0.0))
	a.refresh_wireless_link()
	var d1 := _dist(a, b)
	_check(absf(d1 - 310.0) < 80.0, "B1 两车无线模块相距 %.0f px（约 310）" % d1)
	_check(absf(a.link_quality - SignalField.quality(d1, D0)) < 0.002,
		"B1 平地 quality %.3f（按实测距离算期望 %.3f）"
			% [a.link_quality, SignalField.quality(d1, D0)])
	_check(absf(a.link_quality - 0.5) < 0.08, "B1 半量程 quality ≈ 0.5（%.3f）" % a.link_quality)
	_check(absf(a.uplink_latency - 125.0) < 12.0,
		"B1 半量程延迟 ≈ 125 ms（%.1f）" % a.uplink_latency)

	# B2：四分之一量程
	_place(b, Vector2(155.0, 0.0))
	a.refresh_wireless_link()
	var d2 := _dist(a, b)
	_check(absf(a.link_quality - 0.8) < 0.07, "B2 近距离 quality ≈ 0.80（%.3f）" % a.link_quality)
	_check(absf(a.uplink_latency - 20.0) < 6.0,
		"B2 近距离延迟 ≈ 20 ms（%.1f）" % a.uplink_latency)

	# B5：节流（不到 0.25s 不重算）
	_place(b, Vector2(620.0, 0.0))
	var before: float = a.link_quality
	a._tick_wireless_links(0.1)
	_check(is_equal_approx(a.link_quality, before), "B5 0.10s 内不刷新（仍 %.3f）" % before)
	a._tick_wireless_links(0.1)
	_check(is_equal_approx(a.link_quality, before), "B5 累计 0.20s 仍不刷新")
	a._tick_wireless_links(0.06)
	_check(not is_equal_approx(a.link_quality, before),
		"B5 累计 0.26s 刷新（%.3f → %.3f）" % [before, a.link_quality])

	# B6：断链
	_place(b, Vector2(2000.0, 0.0))
	a.refresh_wireless_link()
	_check(a.uplink_latency == -1.0, "B6 超 4 倍量程：延迟 = −1（断链，不是很大的数）")
	_check(a.link_quality < SignalField.QUALITY_FLOOR,
		"B6 质量跌破门限（%.3f < %.2f）" % [a.link_quality, SignalField.QUALITY_FLOOR])

	arena.queue_free()
	await get_tree().process_frame


## B3 / B4：中间一堵满高墙
func _t_wall(level_path: String) -> void:
	ContentResolver.set_level_file(level_path)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 20:
		await get_tree().physics_frame
	var pair := _make_pair(arena)
	var a = pair[0]
	var b = pair[1]
	if a == null or b == null:
		_check(false, "挡墙：两台车没造出来")
		arena.queue_free()
		return

	# B3：连线穿墙
	_place(a, Vector2(-200.0, 0.0))
	_place(b, Vector2(200.0, 0.0))
	a.refresh_wireless_link()
	var dw := _dist(a, b)
	var open_w := SignalField.quality(dw, D0)
	_check(absf(a.link_quality - open_w * SignalField.OCCLUDED) < 0.01,
		"B3 穿墙 quality = 无遮挡 %.3f × 0.35 = %.3f（实测 %.3f）"
			% [open_w, open_w * SignalField.OCCLUDED, a.link_quality])

	# B4：两车移到墙的端头之外，视线绕过去 → 不算遮挡
	_place(a, Vector2(-200.0, 600.0))
	_place(b, Vector2(200.0, 600.0))
	a.refresh_wireless_link()
	var do_ := _dist(a, b)
	_check(absf(a.link_quality - SignalField.quality(do_, D0)) < 0.01,
		"B4 绕开墙端：按无遮挡算（%.3f，期望 %.3f）"
			% [a.link_quality, SignalField.quality(do_, D0)])
	_check(a.link_quality > open_w * SignalField.OCCLUDED,
		"B4 绕开后的质量高于穿墙（%.3f > %.3f）"
			% [a.link_quality, open_w * SignalField.OCCLUDED])

	arena.queue_free()
	await get_tree().process_frame


## 造两台 player_demo 并配对（a 是发起方）
func _make_pair(arena) -> Array:
	var a = _spawn_car(arena, "sig:a")
	var b = _spawn_car(arena, "sig:b")
	if a == null or b == null:
		return [null, null]
	var ok: bool = a.pair_wireless(b.wireless_module())
	_check(ok, "两台车配对成功（各自一块 core:wl1_link）")
	return [a, b]


func _spawn_car(arena, id: String):
	PlayerFleet.import_ship({"id": id, "kind": "npc", "npc": "player_demo", "cell": [94, 94]})
	var rec: Dictionary = PlayerFleet.find(id)
	if rec.is_empty():
		return null
	var sp: Dictionary = FleetSpawn.spawn(arena.bake, rec)
	if sp.is_empty():
		return null
	var asm = sp["asm"]
	if not arena.assemblies.has(asm):
		arena.assemblies.append(asm)
	return asm


func _place(asm, pos: Vector2) -> void:
	asm.position = pos
	asm.rotation = 0.0


func _dist(a, b) -> float:
	return a.module_world_position(a.wireless_module()) \
		.distance_to(b.module_world_position(b.wireless_module()))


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
