extends Node2D

## 【测试工装 · 不属于引擎】战略图速度接入冒烟（DESIGN §26.6 P1）。
##
## 验证用户口径：
##   * 大地图移动速度 = **舰队巡航速度**（不再读 `map.json` 的 `move_speed`）；
##   * 舰队速度取"自己走的载具里最慢的那台"，被运载的不参与；
##   * 还没有舰队（P4 之前就是这个状态）/ 舰队走不动时，退回"人自己走"的速度，
##     否则玩家一步都动不了；
##   * HUD 必须写清"速度多少、瓶颈是哪台"，不然看不出运一台车有没有用。
##
## 这个工装会动真实存档（`player_fleet.json` / `avatar.json`），所以先备份、测完写回。
##
## 用法：godot --headless --path . --quit-after 900 res://tools/tests/strategy_fleet_speed.tscn
## 退出码 = 失败条数（0 = 全过）。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const StrategyMapScene = preload("res://game/scenes/strategy_map.tscn")
const StrategyMapScript = preload("res://game/scenes/strategy_map.gd")

var _pass := 0
var _fail := 0
var _backup := {}


func _ready() -> void:
	_backup[PlayerFleet.PATH] = _read_text(PlayerFleet.PATH)
	_backup[StrategyMapScript.AVATAR_PATH] = _read_text(StrategyMapScript.AVATAR_PATH)

	# 三台车：快车 1.2 格/秒、慢车 0.2 格/秒、运输船 0.4667 格/秒（甲板 2000）
	PlayerFleet.clear()
	PlayerFleet.import_ship({"kind": "npc", "npc": "快车", "cell": [98, 98],
		"modules": [_row(400.0, 100.0, 10000.0, 4000.0, false)]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "慢车", "cell": [98, 98],
		"modules": [_row(900.0, 200.0, 6000.0, 4000.0, false)]})
	PlayerFleet.import_ship({"kind": "hull", "blueprint": "运输船", "cell": [98, 98],
		"modules": [_row(2000.0, 300.0, 8000.0, 1000.0, true)]})
	var fast := "npc:快车@98,98"
	var slow := "npc:慢车@98,98"
	var ship := "hull:运输船@98,98"

	var map = StrategyMapScene.instantiate()
	add_child(map)
	for i in 3:
		await get_tree().process_frame

	var c: Dictionary = PlayerFleet.fleet_cruise()
	_check(is_equal_approx(float(c["cells_per_s"]), 0.2),
		"账本算出的舰队速度 = 最慢的慢车 0.2 格/秒（实际 %.3f）" % float(c["cells_per_s"]))
	_check(is_equal_approx(float(map._speed), 0.2),
		"战略图移动速度取自舰队（%.3f 格/秒）" % float(map._speed))
	_check(String(map._info.text).contains("瓶颈") and String(map._info.text).contains("慢车"),
		"HUD 写明速度与瓶颈：%s" % String(map._info.text))

	# 把慢车装上运输船 → 新瓶颈是运输船（0.4667），速度上升
	var r: Dictionary = PlayerFleet.set_carrier(slow, ship)
	_check(bool(r["ok"]), "慢车装上运输船")
	map._refresh()
	_check(is_equal_approx(float(map._speed), 1400.0 / 3000.0),
		"运走慢车后速度提升到运输船的 0.467 格/秒（实际 %.3f）" % float(map._speed))
	_check(not String(map._info.text).contains("瓶颈 慢车"), "HUD 的瓶颈换成了运输船")

	# 把快车也装上 → 只剩运输船自己走
	PlayerFleet.set_carrier(fast, ship)
	map._refresh()
	_check(is_equal_approx(float(map._speed), 1400.0 / 3000.0),
		"只有运输船自己走时，速度还是它的 0.467 格/秒")

	# 全部运载（把运输船也算进去就没人自己走了）→ 退回步行，不许玩家卡死在地图上
	PlayerFleet.clear()
	map._refresh()
	var walk := maxf(float(map._map.get("move_speed", 2.6)), 0.1)
	_check(is_equal_approx(float(map._speed), walk),
		"没有舰队时退回步行速度 %.2f 格/秒（一步都走不动才是事故）" % walk)
	_check(String(map._info.text).contains("步行"), "HUD 标成步行：%s" % String(map._info.text))

	map.free()
	await get_tree().process_frame
	_restore()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _row(area: float, mass: float, thrust: float, grip: float, passable: bool) -> Dictionary:
	return {"def": "test:row", "pos": [0.0, 0.0], "rot": 0.0, "area": area, "mass": mass,
		"thrust": thrust, "grip": grip, "fallback": 0.0, "grip_scale": 1.0,
		"passable": passable, "alive": true}


func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


func _restore() -> void:
	for path in _backup.keys():
		var text := String(_backup[path])
		if FileAccess.file_exists(String(path)):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(String(path)))
		if text.is_empty():
			continue
		var f := FileAccess.open(String(path), FileAccess.WRITE)
		if f == null:
			push_error("[test] 还原不了 %s" % String(path))
			continue
		f.store_string(text)
		f.close()


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
