extends Node2D

## 【测试工装 · 不属于引擎】战役关卡持久化（DESIGN §25.15）。
##
## 逐段移植自 0.0.6 `tools/smoke/level_persist.gd`，验的是同一件事：
## **这一格发生过的事会留到下一次**。
##   ① 观瞄视角进关 → 打掉一台敌人 + 炸塌一面可破坏墙 → 离开 → 副本被覆盖；
##   ② 再进一次 → 敌人少了、塌掉的墙不在、残墙耐久按存档恢复；
##   ③ 母舰残舰：模块血量跨场景保留；
##   ④ 敌人受损：血量与模块状态（残骸）一起存回来，析构的模块不再装；
##   ⑤ 玩家正常进关（有玩家、走内容脚本）同样写回；
##   ⑥ 丢在关卡里的载具：登记成 `loose` → 写进副本（最后位置 + 损伤 + 整份模块行）
##      → 重进原位重生，且账本里那条被 `release_left` 删掉。
##
## 与 0.0.6 的差别只有两处：宿主的 meta/lifecycle 在 `arena.sim` 上（0.0.5 的 arena 是
## `arena_view` + `ArenaSim` 两层），以及 ⑥ 不走出击编队（空投布场还没接，归 1.8）——
## 改为按同一条登记口径手动登记，验的仍是"登记 → 写回 → 重生 → 账本结算"这四件事。
##
## 用法：godot --headless --path . res://tools/tests/level_state_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const LevelState = preload("res://engine/strategy/level_state.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const FleetSpawn = preload("res://engine/strategy/fleet_spawn.gd")

const TEMPLATE := "res://game/data/strategy/templates/dock.json"
const CELL := Vector2i(99, 99)

var _pass := 0
var _fail := 0


func _ready() -> void:
	var path := LevelState.StrategyLevelForge.level_path(CELL)
	_cleanup(path)
	_make_copy(path)
	print("[test] 关卡持久化 · 副本 %s" % path)

	# ① 第一次进关：三台敌人、可破坏墙都在
	ContentResolver.set_level_file(path)
	StrikePlan.begin_targeting(CELL, StrikePlan.WARHEAD_HE)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 6:
		await get_tree().physics_frame
	StrikePlan.clear()  # 观瞄计划只用来选"打击视角"，进关后清掉

	var res: Dictionary = _load_rec(arena)
	_check(not res.is_empty(), "第一次进关拿到了加载记录")
	var npcs: Array = res.get("npcs", [])
	_check(npcs.size() == 3, "开局三台敌人（实际 %d）" % npcs.size())
	var regions0: Array = res.get("regions", [])
	_check(regions0.size() > 0, "地形区域 %d 块" % regions0.size())

	# ② 制造变化：打掉一台敌人、炸塌一面可破坏墙
	var victim = npcs[0]["asm"] if npcs.size() > 0 else null
	if is_instance_valid(victim):
		arena.sim.lifecycle.destroy(victim)
	var walls: Dictionary = res.get("wall_bodies", {})
	var fallen_index := -1
	var fallen_bricks: Array = []
	for i in walls.keys():
		# 墙砖网格化后 wall_bodies[i] 是砖块数组（未网格化是单体），两种都认
		var rec = walls[i]
		var list: Array = rec if rec is Array else [rec]
		var destructible := false
		for b in list:
			if is_instance_valid(b) and b.destructible():
				destructible = true
				break
		if destructible:
			fallen_index = int(i)
			fallen_bricks = list
			break
	_check(fallen_index >= 0, "地图里有可破坏墙（区域 #%d）" % fallen_index)
	if fallen_index >= 0:
		# 走真实路径：一次带冲量的爆炸（和巡航导弹同一条 DamageNature）伤墙。
		# 砖块语义下区域 = 多块砖，**全塌才删区域**——所以对准每块活砖逐发补炸。
		for wave in 8:
			var alive := false
			for b in fallen_bricks:
				if is_instance_valid(b) and b.destructible() and float(b.hp) > 0.0:
					alive = true
					DamageNature.explosion(arena.sim, b.global_position, 120.0, 900.0, 0.2,
						arena.sim.lifecycle, false, 500.0)
			if not alive:
				break
			for i in 3:
				await get_tree().physics_frame
		var still_alive := false
		for b in fallen_bricks:
			if is_instance_valid(b) and not (b.destructible() and float(b.hp) <= 0.0):
				still_alive = true
		_check(not still_alive, "爆炸把可破坏墙（全部砖块）炸塌了")
	await get_tree().physics_frame

	# ③ 离开战术图：释放场景 → `_exit_tree` 应把状态写回副本
	arena.free()
	await get_tree().process_frame
	var doc := _read(path)
	_check(not doc.is_empty(), "副本已写回")
	var npcs_doc: Array = doc.get("npcs", [])
	_check(npcs_doc.size() == 2, "副本里只剩两台敌人（实际 %d）" % npcs_doc.size())
	var regions1: Array = doc.get("regions", [])
	_check(regions1.size() == regions0.size() - 1,
		"塌掉的墙从地形快照里删掉了（%d → %d）" % [regions0.size(), regions1.size()])
	var rt: Dictionary = doc.get("_runtime", {})
	_check(int(rt.get("walls_fallen", 0)) == 1, "记录了一次塌墙")
	var saved_hp: Dictionary = doc.get("wall_hp", {})
	_check(not saved_hp.is_empty(), "还活着的可破坏墙耐久被记下来了（%d 面）" % saved_hp.size())

	# ④ 再进一次：敌人少了、墙缺了一块、残墙耐久按存档恢复
	ContentResolver.set_level_file(path)
	StrikePlan.begin_targeting(CELL, StrikePlan.WARHEAD_HE)
	var again = ArenaScene.instantiate()
	add_child(again)
	for i in 6:
		await get_tree().physics_frame
	StrikePlan.clear()
	var res2: Dictionary = _load_rec(again)
	_check((res2.get("npcs", []) as Array).size() == 2, "重进后只剩两台敌人（打掉的不再出现）")
	_check((res2.get("regions", []) as Array).size() == regions1.size(), "重进用地形快照（缺口还在）")
	var hp_ok := true
	var checked := 0
	for key in saved_hp.keys():
		var rec = (res2.get("wall_bodies", {}) as Dictionary).get(int(key), null)
		if rec == null:
			continue
		# 墙砖语义：存档值是砖块血量数组，按序号对位恢复；记 0 的砖已塌，不比
		var list: Array = rec if rec is Array else [rec]
		var vals: Array = saved_hp[key] if saved_hp[key] is Array else [saved_hp[key]]
		for idx in mini(list.size(), vals.size()):
			var b = list[idx]
			var h := float(vals[idx])
			if h <= 0.0 or not is_instance_valid(b):
				continue
			checked += 1
			if absf(float(b.hp) - h) > 0.5:
				hp_ok = false
	_check(checked > 0 and hp_ok, "残墙耐久按存档恢复（验了 %d 面）" % checked)
	again.free()
	await get_tree().process_frame

	# ⑤ 母舰残舰：模块血量也要跨场景保留
	await _hull_phase()

	# ⑥ 玩家正常进关（有玩家载具、走内容脚本）同样要写回
	await _player_phase()

	# ⑦ 敌人受损程度：打掉一半血 → 离开 → 重进，不能"修好"
	await _wound_phase()

	# ⑧ 丢在关卡里的载具（无主载具）：快照要存它，且不能跟着回舰队账本
	await _loose_phase()

	_cleanup(path)
	ContentResolver.set_level_file("")
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## 船坞模板（一格一舰）：把母舰打到半血 → 离开 → 重进，血量应还是半血。
func _hull_phase() -> void:
	var cell := Vector2i(98, 98)
	var path := LevelState.StrategyLevelForge.level_path(cell)
	_cleanup(path)
	_make_copy_from("res://game/data/strategy/templates/yard.json", path, cell)
	ContentResolver.set_level_file(path)
	StrikePlan.begin_targeting(cell, StrikePlan.WARHEAD_HE)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 6:
		await get_tree().physics_frame
	StrikePlan.clear()
	var hulls: Array = _load_rec(arena).get("hulls", [])
	_check(hulls.size() == 1, "船坞格有一艘母舰")
	var asm = hulls[0]["asm"] if hulls.size() > 0 else null
	var wounded := 0.0
	if is_instance_valid(asm) and not asm.modules.is_empty():
		wounded = asm.modules[0].def.hp * 0.5
		asm.modules[0].hp = wounded
	arena.free()
	await get_tree().process_frame
	var doc := _read(path)
	var hulls_doc: Array = doc.get("hulls", [])
	_check(hulls_doc.size() == 1, "副本里记下了母舰")
	if hulls_doc.size() == 1:
		var dmg: Array = hulls_doc[0].get("damage", [])
		var got := -1.0
		for e in dmg:
			if int(e.get("i", -1)) == 0:
				got = float(e.get("hp", -1.0))
		_check(got > 0.0 and absf(got - wounded) < 0.5,
			"母舰损伤记录写进副本（%.1f）" % got)
	ContentResolver.set_level_file(path)
	StrikePlan.begin_targeting(cell, StrikePlan.WARHEAD_HE)
	var again = ArenaScene.instantiate()
	add_child(again)
	for i in 6:
		await get_tree().physics_frame
	StrikePlan.clear()
	var hulls2: Array = _load_rec(again).get("hulls", [])
	var asm2 = hulls2[0]["asm"] if hulls2.size() > 0 else null
	_check(is_instance_valid(asm2) and absf(asm2.modules[0].hp - wounded) < 0.5,
		"重进后母舰仍是残舰（%.1f）" % (asm2.modules[0].hp if is_instance_valid(asm2) else -1.0))
	again.free()
	await get_tree().process_frame
	_cleanup(path)


## 敌人受损：把一台敌车打到 40% 血 → 离开 → 重进，血量应还是 40%。
func _wound_phase() -> void:
	var cell := Vector2i(96, 96)
	var path := LevelState.StrategyLevelForge.level_path(cell)
	_cleanup(path)
	_make_copy_from(TEMPLATE, path, cell)
	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 30:
		await get_tree().physics_frame
	var npcs: Array = _load_rec(arena).get("npcs", [])
	var asm = npcs[0]["asm"] if npcs.size() > 0 else null
	var before: Array = _hps(asm)
	var n0: int = asm.modules.size() if is_instance_valid(asm) else 0
	# 走真实伤害入口（和武器同一条 lifecycle.damage），保证一定掉血
	if is_instance_valid(asm) and not asm.modules.is_empty():
		arena.sim.lifecycle.damage(asm, asm.modules[0], 7.0, Types.DMG_AREA)
		# 再造一块残骸：功能血归零的模块必须连"状态"一起存回来，
		# 否则下次进关它会变成"1 点血的正常模块"——看上去就是修好了。
		if asm.modules.size() > 1:
			asm.modules[1].hp = 0.0
			asm.modules[1].state = Types.State.WRECK
		# 真析构一块（走 lifecycle.break_module：模块会从 modules 里被摘掉）
		if asm.modules.size() > 2:
			arena.sim.lifecycle.break_module(asm, asm.modules[2])
		await get_tree().physics_frame
	var want: Array = _hps(asm)
	var want_state := _states(asm)
	var expect := {}
	if is_instance_valid(asm):
		for i in asm.modules.size():
			var m = asm.modules[i]
			if int(m.state) == int(Types.State.DESTROYED):
				continue  # 析构的模块进 missing，不进 damage
			if float(m.hp) < float(m.hp_max) - 0.01 or int(m.state) != int(Types.State.ACTIVE):
				expect[i] = [float(m.hp), int(m.state)]
	_check(_sum(want) < _sum(before) - 0.5,
		"真实伤害让敌车掉了血（%.1f → %.1f）" % [_sum(before), _sum(want)])
	arena.free()
	await get_tree().process_frame
	var doc := _read(path)
	var npcs_doc: Array = doc.get("npcs", [])
	var dmg: Array = npcs_doc[0].get("damage", []) if npcs_doc.size() > 0 else []
	var missing: Array = npcs_doc[0].get("missing", []) if npcs_doc.size() > 0 else []
	_check(_damage_matches(dmg, expect), "敌车的损伤记录写进副本（只记受损模块）")
	_check(missing.size() == 1, "析构掉的模块记进 missing（%s）" % str(missing))
	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	var again = ArenaScene.instantiate()
	add_child(again)
	for i in 30:
		await get_tree().physics_frame
	var npcs2: Array = _load_rec(again).get("npcs", [])
	var asm2 = npcs2[0]["asm"] if npcs2.size() > 0 else null
	_check(is_instance_valid(asm2) and _same_hp(_hps(asm2), want)
		and _same_state(_states(asm2), want_state),
		"重进后敌车仍是受损状态（%.1f / 期望 %.1f，状态也要一致）" % [
			_sum(_hps(asm2)) if is_instance_valid(asm2) else -1.0, _sum(want)])
	_check(is_instance_valid(asm2) and asm2.modules.size() == n0 - 1,
		"析构掉的模块没有被装回来（%d → %d）" % [
			n0, asm2.modules.size() if is_instance_valid(asm2) else -1])
	again.free()
	await get_tree().process_frame
	_cleanup(path)


## 玩家正常进关（有玩家、走内容脚本）：打掉的敌人同样要写回。
func _player_phase() -> void:
	var cell := Vector2i(97, 97)
	var path := LevelState.StrategyLevelForge.level_path(cell)
	_cleanup(path)
	_make_copy_from(TEMPLATE, path, cell)
	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	CampaignPlan.clear()
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 30:
		await get_tree().physics_frame
	_check(is_instance_valid(arena.sim.player_assembly), "正常进关有玩家载具")
	var npcs: Array = _load_rec(arena).get("npcs", [])
	_check(npcs.size() == 3, "正常进关也摆了 3 台敌人（实际 %d）" % npcs.size())
	if npcs.size() > 0 and is_instance_valid(npcs[0]["asm"]):
		arena.sim.lifecycle.destroy(npcs[0]["asm"])
	await get_tree().physics_frame
	arena.free()
	await get_tree().process_frame
	var doc := _read(path)
	_check((doc.get("npcs", []) as Array).size() == 2,
		"玩家通关路径也写回了副本（敌人 3 → %d）" % (doc.get("npcs", []) as Array).size())
	_cleanup(path)


## 丢在关卡里的载具（无主载具，§25.15 / §26.12）：
## 用户口径是"**只要不是玩家控制的 Artifact，都不会从地图消失，最后移动到哪，快照就保存哪**"。
## 走的是同一条真实路径：账本里一台车 → `FleetSpawn` 摊成装配体 → 登记进
## `level_load.loose`（0.0.6 由 `arena._register_loose` 做，这里手动做同一件事）→ 离开。
func _loose_phase() -> void:
	var cell := Vector2i(95, 95)
	var path := LevelState.StrategyLevelForge.level_path(cell)
	_cleanup(path)
	# 没有 NPC 的空场（只有四边边界墙）：这一段验的是"丢下的载具会不会留下来"
	_make_copy_from("res://game/data/strategy/templates/open.json", path, cell, true)
	# 这一段会动真实存档：先备份，测完原样写回
	var fleet_backup := _read_text(PlayerFleet.PATH)
	var main_id := "npc:player_demo@95,95"
	var drop_id := "npc:player_demo@95,95#dropped"
	PlayerFleet.clear()
	PlayerFleet.import_ship({"id": main_id, "kind": "npc", "npc": "player_demo", "cell": [95, 95]})
	PlayerFleet.import_ship({"id": drop_id, "kind": "npc", "npc": "player_demo", "cell": [95, 95]})
	CampaignPlan.clear()

	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 6:
		await get_tree().physics_frame
	var sim = arena.sim
	# ① 按"编队随队载具"的同一口径摊一台出来，并登记成这一格的无主载具
	var drop_rec: Dictionary = PlayerFleet.find(drop_id)
	var spawned: Dictionary = FleetSpawn.spawn(sim.bake, drop_rec)
	var drop_asm = spawned.get("asm", null)
	_check(is_instance_valid(drop_asm), "账本里的车能摊成真装配体")
	if not is_instance_valid(drop_asm):
		arena.free()
		await get_tree().process_frame
		PlayerFleet.clear()
		_cleanup(path)
		_restore_text(PlayerFleet.PATH, fleet_backup)
		return
	sim.assemblies.append(drop_asm)
	var rows0: Array = PlayerFleet.snapshot_modules(drop_asm, true)
	_check((rows0[0] as Dictionary).has("hp"), "模块行带损伤列（重进不会'修好'）")
	var load: Dictionary = sim.get_meta(&"level_load")
	(load["loose"] as Array).append({
		"fleet_id": drop_id,
		"kind": String(drop_rec.get("kind", "npc")),
		"base": String(drop_rec.get("base", "")),
		"npc": String(drop_rec.get("npc", "")),
		"blueprint": String(drop_rec.get("blueprint", "")),
		"faction": int(Types.Faction.PLAYER),
		"asm": drop_asm,
	})
	# 玩家把车丢在原地就走：挪一下 + 打掉一块血
	var dropped_pos := Vector2(420.0, -160.0)
	drop_asm.global_position = dropped_pos
	drop_asm.modules[0].hp = drop_asm.modules[0].def.hp * 0.4
	var want_hp := float(drop_asm.modules[0].hp)
	arena.free()  # = 撤离：`_exit_tree` 里 release_left + dump
	await get_tree().process_frame

	# ② 路径结算：丢下的车留在关卡（账本删掉），玩家自己那台还在
	_check(PlayerFleet.find(drop_id).is_empty(), "没带回来的车不再跟着回舰队（账本已删）")
	_check(not PlayerFleet.find(main_id).is_empty(), "玩家自己那台仍然在账本里")
	var doc := _read(path)
	var loose_doc: Array = doc.get("loose", [])
	_check(loose_doc.size() == 1, "副本里记下了无主载具（%d）" % loose_doc.size())
	if loose_doc.size() == 1:
		var p: Dictionary = loose_doc[0]
		var pos: Array = p.get("pos", [])
		_check(pos.size() >= 2 and Vector2(float(pos[0]), float(pos[1])).distance_to(dropped_pos) < 2.0,
			"快照存的是最后位置（%s）" % str(pos))
		_check((p.get("modules", []) as Array).size() == rows0.size(),
			"整份模块行都进快照（%d vs %d）" % [
				(p.get("modules", []) as Array).size(), rows0.size()])
		var first_hp := -1.0
		if not (p.get("modules", []) as Array).is_empty():
			first_hp = float((p["modules"] as Array)[0].get("hp", -1.0))
		_check(first_hp > 0.0 and absf(first_hp - want_hp) < 1.0, "快照存下了损伤（%.1f）" % first_hp)

	# ③ 再进这一格：它还留在丢下的位置（无主、可再配对开走）
	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	var again = ArenaScene.instantiate()
	add_child(again)
	for i in 30:
		await get_tree().physics_frame
	var loose1: Array = _load_rec(again).get("loose", [])
	_check(loose1.size() == 1, "重进后关卡里还有那台车（%d）" % loose1.size())
	var back = (loose1[0] as Dictionary).get("asm", null) if loose1.size() == 1 else null
	_check(is_instance_valid(back) and back.global_position.distance_to(dropped_pos) < 2.0,
		"重生的车就在丢下的位置（%s）" % (str(back.global_position) if is_instance_valid(back) else "无"))
	_check(is_instance_valid(back) and back.modules.size() == rows0.size(),
		"重进的车模块数一致（%d vs %d）" % [
			back.modules.size() if is_instance_valid(back) else -1, rows0.size()])
	again.free()
	await get_tree().process_frame

	PlayerFleet.clear()
	_cleanup(path)
	_restore_text(PlayerFleet.PATH, fleet_backup)


# ---------------------------------------------------------------- 工装

## 这一局 ArenaSim 的加载记录（`level_loader` 在关卡摆完后挂上去的那一份）。
func _load_rec(arena) -> Dictionary:
	var sim = arena.get("sim")
	if sim == null:
		return {}
	var res = sim.get_meta(&"level_load", {})
	return res if res is Dictionary else {}


func _hps(asm) -> Array:
	var out: Array = []
	if not is_instance_valid(asm):
		return out
	for m in asm.modules:
		out.append(float(m.hp))
	return out


func _sum(arr: Array) -> float:
	var s := 0.0
	for v in arr:
		s += float(v)
	return s


func _states(asm) -> Array:
	var out: Array = []
	if not is_instance_valid(asm):
		return out
	for m in asm.modules:
		out.append(int(m.state))
	return out


func _same_state(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if int(a[i]) != int(b[i]):
			return false
	return true


## 副本里的损伤记录是否与"应该记下来的模块"一一对应（数值 + 状态）。
func _damage_matches(dmg: Array, expect: Dictionary) -> bool:
	if dmg.size() != expect.size():
		return false
	for e in dmg:
		if not (e is Dictionary):
			return false
		var i := int(e.get("i", -1))
		if not expect.has(i):
			return false
		var want: Array = expect[i]
		if absf(float(e.get("hp", -1.0)) - float(want[0])) > 0.5:
			return false
		if int(e.get("st", -1)) != int(want[1]):
			return false
	return dmg.size() > 0


func _same_hp(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		if absf(float(a[i]) - float(b[i])) > 0.5:
			return false
	return true


func _make_copy(path: String) -> void:
	_make_copy_from(TEMPLATE, path, CELL)


func _make_copy_from(template: String, path: String, cell: Vector2i, strip_npcs := false) -> void:
	var f := FileAccess.open(template, FileAccess.READ)
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	doc["id"] = "strategy_%d_%d" % [cell.x, cell.y]
	doc["_strategy"] = {"cell": [cell.x, cell.y], "tag": "test", "template": template}
	if strip_npcs:
		doc["npcs"] = []
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(LevelState.StrategyLevelForge.OUT_DIR))
	var w := FileAccess.open(path, FileAccess.WRITE)
	w.store_string(JSON.stringify(doc, "\t", false) + "\n")
	w.close()


func _read(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	return parsed if parsed is Dictionary else {}


func _cleanup(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


## 原样写回（空 = 原来没有这个文件，删掉）
func _restore_text(path: String, text: String) -> void:
	if text.is_empty():
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
