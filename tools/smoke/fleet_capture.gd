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
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
## 修理的定价口（装配间那条路用的就是它）
const CostModel = preload("res://engine/sim/rules/cost_model.gd")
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

	# ⑤ 玩家自己那台车也要回写账本（用户 2026-12-17 报的"配置界面缺一块车尾近防炮"）
	var main_id := "npc:player_demo@7,9"
	PlayerFleet.import_ship({"id": main_id, "kind": "npc", "npc": "player_demo", "cell": [7, 9]})
	var before_rows := (PlayerFleet.find(main_id).get("modules", []) as Array).size()
	# 模拟"关卡里内容层往车尾装了一块近防塔"（出厂清单里没有这块）
	var extra = _bake.spawn_component([{"def": DemoDefs.ciws_turret(),
		"xform": Transform2D(0.0, Vector2(-46.0, 0.0)), "faction": Types.Faction.PLAYER}])
	_bake.merge(player, extra)
	CampaignPlan.deploy_ids = [main_id]
	var refreshed := Fleet.record_player(self)
	_check(refreshed == main_id, "离场时玩家车回写账本（%s）" % refreshed)
	var after_rows: Array = PlayerFleet.find(main_id).get("modules", [])
	# 快照口径：账本 = **场上那台车**由哪些块构成（出厂 5 块被场上实际 3 块整体替换）
	_check(after_rows.size() == player.modules.size(),
		"账本快照 = 场上那台车的真实模块数（%d → %d）" % [before_rows, after_rows.size()])
	# 配置界面与下一关的玩家车都是**按账本重建**的，所以摊出来的规格里必须真有这块
	var specs: Array = PlayerFleet.to_specs(PlayerFleet.find(main_id))
	var got: Array = []
	for s in specs:
		got.append(String(((s as Dictionary)["def"] as ModuleDef).id))
	_check(got.has("core:w3_ciws_turret"), "按账本重建时车尾近防塔在（%s）" % str(got))
	if got.has("core:w3_ciws_turret"):
		var tail: ModuleDef = (specs[got.find("core:w3_ciws_turret")] as Dictionary)["def"]
		# 只有按内容表（modules.json）重建才会有武器能力；"按形状凑一块钢板"会丢炮塔
		_check(tail.abilities.size() > 0, "重建出来的是**能打的**近防塔（能力 %d 项）" % tail.abilities.size())

	# ⑥ 损伤口径（用户 2026-12-17 定）：
	#   打没的（DESTROYED）→ 永远没了，账本不留行、界面不画；
	#   打瘫的（WRECK）→ 留行 + `disabled`，界面画成暗色、可以修；
	#   好的 → 回舰队自动满血（所以好的行不存 hp）。
	var ciws_mod = null
	var link_mod = null
	for m in player.modules:
		if m.def.id == &"core:w3_ciws_turret":
			ciws_mod = m
		elif m.def.id == &"core:wl1_link":
			link_mod = m
	ciws_mod.state = Types.State.WRECK
	ciws_mod.hp = 0.0  # 真残骸：功能血量归零才会瘫
	link_mod.state = Types.State.DESTROYED
	var rows_ok := (PlayerFleet.find(main_id).get("modules", []) as Array).size()
	Fleet.record_player(self)
	var rows_now: Array = PlayerFleet.find(main_id).get("modules", [])
	_check(rows_now.size() == rows_ok - 1,
		"打没的模块不进账本（%d → %d）" % [rows_ok, rows_now.size()])
	var disabled_n := 0
	var with_hp := 0
	for r in rows_now:
		if bool((r as Dictionary).get("disabled", false)):
			disabled_n += 1
		if (r as Dictionary).has("hp"):
			with_hp += 1
	_check(disabled_n == 1, "打瘫的那块记成 disabled（%d 块）" % disabled_n)
	_check(with_hp == rows_now.size(),
		"每块都记当前功能血量（回港不补功能血，%d/%d）" % [with_hp, rows_now.size()])
	# 装配间预览走 `instantiate`（与实战同一条重建路）：暗的暗、没的不画
	var preview: AssemblyBody = PlayerFleet.instantiate(_bake, main_id)
	_check(preview != null and preview.modules.size() == rows_now.size(),
		"预览按账本重建（%d 块）" % (preview.modules.size() if preview != null else -1))
	var dark := false
	var ghost := false
	var active_n := 0
	var wreck_full := true
	if preview != null:
		for m in preview.modules:
			if m.def.id == &"core:w3_ciws_turret":
				dark = not m.is_active()
			if m.def.id == &"core:wl1_link":
				ghost = true
			if m.is_active():
				active_n += 1
			var full_wk := float(m.def.hp_wreck) if m.def.hp_wreck > 0.0 \
				else float(m.def.hp) * 2.0
			if not is_equal_approx(float(m.wreck_hp), full_wk):
				wreck_full = false
	_check(dark, "打瘫那块在预览里是暗的（is_active = false）")
	_check(wreck_full, "回港重建时结构血量一律是满的（账本不存结构血）")
	_check(not ghost, "打没那块在预览里根本不画")
	_check(active_n == rows_now.size() - 1, "其余模块在预览里是正常激活（%d 块）" % active_n)
	# 修理（用户 2026-12-17）：只修功能血量、按修多少计费；修一点也算"能干活"
	if preview != null:
		var repair_svc := LifecycleScript.new()
		for m in preview.modules:
			if m.def.id != &"core:w3_ciws_turret":
				continue
			var full := float(m.def.hp)
			# 模拟"结构也打掉了一截"：修理要把它**一次补满**（结构没有"修一半"这回事）
			m.wreck_hp = 7.0
			var full_wreck := float(m.def.hp_wreck) if m.def.hp_wreck > 0.0 \
				else float(m.def.hp) * 2.0
			var fixed_hp := repair_svc.repair_partial(preview, m, 5.0)
			_check(is_equal_approx(fixed_hp, 5.0) and is_equal_approx(float(m.hp), 5.0),
				"部分修理只补 5 点功能血量（%d/%d）" % [int(m.hp), int(full)])
			_check(int(m.state) == int(Types.State.ACTIVE),
				"功能血量 > 0 就能重新干活（ACTIVE）")
			_check(is_equal_approx(float(m.wreck_hp), full_wreck),
				"结构血量一修即满（7 → %d）" % int(m.wreck_hp))
		_check(CostModel.cost_of(CostModel.OP_REPAIR, {"hp": 5.0}) == 3,
			"修 5 点 = 3 零件（每点 %.2f）" % CostModel.REPAIR_PER_HP)
		# 带伤但没瘫的模块也能修（用户 2026-12-17 报的：装配间看不到受损、也没法修）
		for m in preview.modules:
			if m.def.id != &"core:t001_tank":
				continue
			m.hp = float(m.def.hp) * 0.5
			var fix2 := repair_svc.repair_partial(preview, m, 7.0)
			_check(is_equal_approx(fix2, 7.0),
				"带伤（未瘫）模块也能修（+%d 点）" % int(fix2))
			_check(int(m.state) == int(Types.State.ACTIVE), "修带伤模块不会把它改成瘫")
		# 修过之后回写账本：不再是 disabled，但**功能血量缺口要留在账本里**
		PlayerFleet.resync(main_id, preview)
		var still := 0
		var ciws_hp := -1.0
		for r in PlayerFleet.find(main_id).get("modules", []):
			if bool((r as Dictionary).get("disabled", false)):
				still += 1
			if String((r as Dictionary).get("def", "")) == "core:w3_ciws_turret":
				ciws_hp = float((r as Dictionary).get("hp", -1.0))
		_check(still == 0, "修过的模块在账本里不再是 disabled（%d 块）" % still)
		_check(is_equal_approx(ciws_hp, 5.0),
			"账本记住修到的功能血量（%d/20）" % int(ciws_hp))
		# 再重建一次（= 回港后再出击）：还是 5 点，不会被白补成满血
		var again: AssemblyBody = PlayerFleet.instantiate(_bake, main_id)
		var again_hp := -1.0
		if again != null:
			for m in again.modules:
				if m.def.id == &"core:w3_ciws_turret":
					again_hp = float(m.hp)
			again.free()
		_check(is_equal_approx(again_hp, 5.0),
			"回港再出击仍是 5 点功能血量（不自动补）")
	if preview != null:
		preview.free()

	# ⑦ 清空（舰队只有一个真源：账本。旧档 `fleet.json` 不再被写，只作迁移来源）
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
