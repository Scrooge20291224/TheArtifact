extends Node2D

## 【测试工装 · 不属于引擎】舰队捕获冒烟（DESIGN §25.17）。
##
## 验证四条用户口径：
##   ① 判据是"**逻辑链接通**"，不是距离/血量：U 配对过的无核件算捕获，
##      没配对的（哪怕就停在旁边）不算，玩家自己那台也不算；
##   ② 捕获的载具记进 `user://strategy/fleet.json`，每条都带一份
##      **关卡文件同形的 placement**（pos / rot / damage），以后能原样塞回别的格；
##   ③ 被捕获的记录在 `level_load` 上打 `captured = true`——
##      `level_state.dump` 靠它把船/敌人从这一格的副本里剔出去（下次不原地刷出来）；
##   ④ `clear()` 清空舰队（重置战役进度会调它）。
##
## 用法：godot --headless --path . res://tools/smoke/fleet_capture.tscn
## 退出码 = 失败条数（0 = 全过）。

const Fleet = preload("res://engine/strategy/fleet.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")

const CELL := Vector2i(7, 9)
## 旧档 `fleet.json`（只读迁移来源）
const LEGACY_FLEET := "user://strategy/fleet.json"

## `Fleet.record(host, ...)` 从 host 上读这两个口，所以本测试脚本自己当 host。
var player_assembly = null

var _fail := 0
var _bake = null
## 舰队文件是全局存档：测前备份、测后原样写回，别把玩家真实的舰队吞掉
var _fleet_backup := ""
## 舰队账本（§26）同样是存档：捕获会顺手入库，测完也要写回
var _ledger_backup := ""


func _ready() -> void:
	_fleet_backup = _read_text(LEGACY_FLEET)
	_ledger_backup = _read_text(PlayerFleet.PATH)
	PlayerFleet.clear()
	var bus := EventBusScript.new()
	var life := LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)

	# 玩家：履带核心 + 无线模块（配对发起方必须有无线模块与活跃核心）
	var player = _bake.spawn_component([
		{"def": DemoDefs.tank_tread(), "faction": Types.Faction.PLAYER},
		{"def": DemoDefs.wireless(), "xform": Transform2D(0.0, Vector2(-56.0, 0.0)),
			"faction": Types.Faction.PLAYER},
	])
	player.controller_module = player.modules[0]
	player_assembly = player
	# 无人平台：无核，只有一块甲板 + 一块无线（U 配对的目标）
	var drone = _bake.spawn_component([
		{"def": DemoDefs.deck_floor(120.0, 120.0), "faction": Types.Faction.NEUTRAL},
		{"def": DemoDefs.wireless(), "faction": Types.Faction.NEUTRAL},
	])
	drone.global_position = Vector2(0.0, -120.0)
	# 敌车：自带核心、没被配对——它就在旁边，但不该被算成捕获
	var foe = _bake.spawn_component([
		{"def": DemoDefs.tank_tread(), "faction": Types.Faction.HOSTILE},
	])
	foe.controller_module = foe.modules[0]
	foe.global_position = Vector2(0.0, 120.0)

	# ① 配对前：谁都不算（链路没接通）
	var before := Fleet.captured(player)
	_check(bool(before["ok"]), "捕获判定跑得起来（%s）" % String(before["reason"]))
	_check((before["bodies"] as Array).is_empty(), "配对前没有任何载具归玩家")
	# ② 配对后：无核平台算捕获，敌车与玩家自己那台都不算
	_check(player.pair_wireless(drone.wireless_module()), "U 配对成功（无核件走①号路径）")
	var after := Fleet.captured(player)
	var bodies: Array = after["bodies"]
	_check(bodies.has(drone), "配对过的无核平台算捕获（链路接通）")
	_check(not bodies.has(foe), "没接通的敌车不算（就在旁边也不算）")
	_check(not bodies.has(player), "玩家自己那台不算捕获")

	# ③ 记进舰队：placement 与关卡文件同形
	set_meta(&"level_load", {
		"npcs": [
			{"npc": "hunter_mbt", "asm": foe,
				"placement": {"npc": "hunter_mbt", "pos": [0, 120], "face": "center"}},
			{"npc": "hunter_ifv", "asm": drone,
				"placement": {"npc": "hunter_ifv", "pos": [0, -120]}},
		],
		"hulls": [], "wall_bodies": {}, "regions": [], "events_by_index": {},
	})
	var rec := Fleet.record(self, CELL)
	_check(bool(rec["ok"]) and int(rec["count"]) == 1,
		"记进舰队 1 艘（实际 %d，%s）" % [int(rec.get("count", -1)), String(rec.get("reason", ""))])
	var npc_recs: Array = get_meta(&"level_load")["npcs"]
	_check(bool(npc_recs[1].get("captured", false)), "被捕获的记录打了 captured 标记（副本会剔除它）")
	_check(not bool(npc_recs[0].get("captured", false)), "没捕获的记录不受影响")
	# 记录形状直接看 `record()` 交回来的清单（舰队只有一个真源：账本，不再另写 fleet.json）
	var ships: Array = rec.get("ships", [])
	_check(ships.size() == 1, "record() 交回 1 艘（实际 %d）" % ships.size())
	if ships.size() == 1:
		var s: Dictionary = ships[0]
		_check(String(s.get("kind", "")) == "npc", "船的种类记成 npc（%s）" % String(s.get("kind", "")))
		_check(String(s.get("id", "")).begins_with("npc:hunter_ifv@7,9"),
			"id = 类型:id@格（%s）" % String(s.get("id", "")))
		var pl: Dictionary = s.get("placement", {})
		_check(pl.has("pos") and pl.has("rot"), "placement 带位置与朝向（%s）" % str(pl.keys()))
		_check(pl.has("damage"), "placement 带损伤记录（满血时是空数组）")
		# 储物：捕获顺手进了账本，而且带着模块物理快照（大地图速度要用）
		var v := PlayerFleet.find(String(s.get("id", "")))
		_check(not v.is_empty(), "捕获同时进入舰队账本")
		_check((v.get("modules", []) as Array).size() > 0,
			"账本里的载具有模块快照（%d 块）" % (v.get("modules", []) as Array).size())
		_check(bool(PlayerFleet.cruise_of(v)["known"]), "账本里的载具算得出巡航速度")

	# ④ 清空（舰队只有一个真源：账本。旧档 `fleet.json` 不再被写，只作迁移来源）
	PlayerFleet.clear()
	_check(PlayerFleet.count() == 0, "clear() 之后账本里没有载具")
	var ledger = JSON.parse_string(_read_text(PlayerFleet.PATH))
	_check(ledger is Dictionary and ((ledger as Dictionary).get("vehicles", []) as Array).is_empty(),
		"clear() 之后账本文件里也没有载具")

	print("[smoke] 失败 %d" % _fail)
	_restore_fleet()
	_restore_text(PlayerFleet.PATH, _ledger_backup)
	await get_tree().process_frame
	get_tree().quit(_fail)


## 旧档 `fleet.json` 只是迁移来源：本测试不再写它，但会先把玩家的原文件备份/还原。
func _restore_fleet() -> void:
	_restore_text(LEGACY_FLEET, _fleet_backup)


## 存档原样写回：备份为空 = 测前本来就没有这个文件，删掉即可。
func _restore_text(path: String, backup: String) -> void:
	if backup.is_empty():
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(backup)
	f.close()


func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


func _check(cond: bool, what: String) -> void:
	if cond:
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
