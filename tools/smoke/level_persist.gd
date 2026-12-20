extends Node2D

## 【测试工装 · 不属于引擎】战役关卡持久化冒烟（DESIGN §25.15）。
##
## 验证"这一格发生过的事会留到下一次"：
##   1. 把开阔地模板拷成一份**战役副本**（user://strategy/levels/99_99.json）；
##   2. 进关（观瞄视角，不生成玩家）→ 打掉一台敌人 + 炸塌一面可破坏墙；
##   3. 释放场景（= 离开战术图）→ 引擎应把副本覆盖成"现在的样子"；
##   4. 再进一次 → 敌人只剩一台、塌掉的墙不在了、残墙耐久按存档恢复。
##
## 用法：godot --headless --path . res://tools/smoke/level_persist.tscn
## 退出码：0 = 全部成立；1 = 有断言失败。

const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const LevelState = preload("res://engine/strategy/level_state.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const DrawLayers = preload("res://engine/view/draw_layers.gd")

const TEMPLATE := "res://game/data/strategy/templates/dock.json"
const CELL := Vector2i(99, 99)

var _fail := 0


func _ready() -> void:
	var path := LevelState.StrategyLevelForge.level_path(CELL)
	_cleanup(path)
	_make_copy(path)
	print("[smoke] 持久化冒烟 · 副本 %s" % path)

	# ① 第一次进关：两台敌人、可破坏墙都在
	ContentResolver.set_level_file(path)
	StrikePlan.begin_targeting(CELL, StrikePlan.WARHEAD_HE)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 6:
		await get_tree().physics_frame
	StrikePlan.clear()  # 观瞄计划只用来选"打击视角"，进关后清掉

	var res: Dictionary = arena.get_meta(&"level_load", {})
	_check(not res.is_empty(), "第一次进关拿到了加载记录")
	var npcs: Array = res.get("npcs", [])
	_check(npcs.size() == 3, "开局三台敌人（实际 %d）" % npcs.size())
	var regions0: Array = res.get("regions", [])
	_check(regions0.size() > 0, "地形区域 %d 块" % regions0.size())

	# ② 制造变化：打掉一台敌人、炸塌一面可破坏墙
	var victim = npcs[0]["asm"] if npcs.size() > 0 else null
	if is_instance_valid(victim):
		arena.lifecycle.destroy(victim)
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
					DamageNature.explosion(arena, b.global_position, 120.0, 900.0, 0.2,
						arena.lifecycle, false, 500.0)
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
	var res2: Dictionary = again.get_meta(&"level_load", {})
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
	print("[smoke] 失败 %d" % _fail)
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
	var hulls: Array = (arena.get_meta(&"level_load", {}) as Dictionary).get("hulls", [])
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
	var hulls2: Array = (again.get_meta(&"level_load", {}) as Dictionary).get("hulls", [])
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
	_make_copy_from("res://game/data/strategy/templates/dock.json", path, cell)
	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 30:
		await get_tree().physics_frame
	var npcs: Array = (arena.get_meta(&"level_load", {}) as Dictionary).get("npcs", [])
	var asm = npcs[0]["asm"] if npcs.size() > 0 else null
	var before: Array = _hps(asm)
	var n0: int = asm.modules.size() if is_instance_valid(asm) else 0
	var destroyed_index := -1
	# 走真实伤害入口（和武器同一条 lifecycle.damage），保证一定掉血
	if is_instance_valid(asm) and not asm.modules.is_empty():
		arena.lifecycle.damage(asm, asm.modules[0], 7.0, Types.DMG_AREA)
		# 再造一块残骸：功能血归零的模块必须连"状态"一起存回来，
		# 否则下次进关它会变成"1 点血的正常模块"——看上去就是修好了。
		if asm.modules.size() > 1:
			asm.modules[1].hp = 0.0
			asm.modules[1].state = Types.State.WRECK
		# 真析构一块（走 lifecycle.break_module：模块会从 modules 里被摘掉）
		if asm.modules.size() > 2:
			arena.lifecycle.break_module(asm, asm.modules[2])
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
	var npcs2: Array = (again.get_meta(&"level_load", {}) as Dictionary).get("npcs", [])
	var asm2 = npcs2[0]["asm"] if npcs2.size() > 0 else null
	# 析构掉的那块不会再装，比较时把它从期望里剔掉
	var want_kept: Array = want.duplicate()
	var state_kept: Array = want_state.duplicate()
	if destroyed_index >= 0 and destroyed_index < want_kept.size():
		want_kept.remove_at(destroyed_index)
		state_kept.remove_at(destroyed_index)
	_check(is_instance_valid(asm2) and _same_hp(_hps(asm2), want_kept)
		and _same_state(_states(asm2), state_kept),
		"重进后敌车仍是受损状态（%.1f / 期望 %.1f，状态也要一致）" % [
			_sum(_hps(asm2)) if is_instance_valid(asm2) else -1.0, _sum(want_kept)])
	_check(is_instance_valid(asm2) and asm2.modules.size() == n0 - 1,
		"析构掉的模块没有被装回来（%d → %d）" % [
			n0, asm2.modules.size() if is_instance_valid(asm2) else -1])
	again.free()
	await get_tree().process_frame
	_cleanup(path)


## 丢在关卡里的载具（无主载具，§25.15 / §26.12）：
## 用户口径是"**只要不是玩家控制的 Artifact，都不会从地图消失，最后移动到哪，快照就保存哪**"。
## 这里走**真实路径**（出击编队带一台母舰进关 → 不带回来 → 撤离），验四件事：
##   1) 编队载具被登记成这一格的 `loose`（不登记就永远写不进副本——这就是消失的根因）；
##   2) 副本能在重进时按原位置把它重生（含 56 块模块行）；
##   3) 挪走 + 打残以后，快照存的是**最后位置与损伤**；
##   4) 没带回来的车**从舰队账本删掉**，而玩家自己那台留着（否则下次还能从舰队带出来）。
func _loose_phase() -> void:
	var cell := Vector2i(95, 95)
	var path := LevelState.StrategyLevelForge.level_path(cell)
	_cleanup(path)
	# 空投布场（§26.12 P4b）之后，母舰的落点由玩家自己挑：这里用**没有 NPC 的船坞**
	# （x/y 各 ±1490 的空场，只有四边边界墙），1800×1800 的船体才放得下去。
	# 这份工装验的是"丢在关卡里的载具会不会留下来"，与关卡里有没有敌人无关。
	_make_copy_from("res://game/data/strategy/templates/open.json", path, cell, true)
	# 这一段会动真实存档 + 战役会话：先备份，测完原样写回
	var fleet_backup := _read_text(PlayerFleet.PATH)
	var main_id := "npc:player_demo@95,95"
	var hull_id := "hull:core:mothership_corvette@95,95"
	PlayerFleet.clear()
	PlayerFleet.import_ship({"id": main_id, "kind": "npc", "npc": "player_demo", "cell": [95, 95]})
	PlayerFleet.import_ship({"id": hull_id, "kind": "hull",
		"blueprint": "core:mothership_corvette", "cell": [95, 95]})
	CampaignPlan.begin_player(cell, CampaignPlan.EDGE_WEST, 0.5)
	CampaignPlan.deploy_ids = [main_id, hull_id]

	# ① 进关：主控车 + 随队母舰都放下来，母舰要登记成 loose
	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	var arena = ArenaScene.instantiate()
	add_child(arena)
	await _auto_place(arena)
	for i in 30:
		await get_tree().physics_frame
	var loose0: Array = (arena.get_meta(&"level_load", {}) as Dictionary).get("loose", [])
	_check(loose0.size() == 1, "编队随队载具登记成无主载具（%d）" % loose0.size())
	var hull_asm = (loose0[0] as Dictionary).get("asm", null) if loose0.size() == 1 else null
	_check(is_instance_valid(hull_asm), "母舰生成了真装配体（%d 块）" % (
		hull_asm.modules.size() if is_instance_valid(hull_asm) else -1))
	if not is_instance_valid(hull_asm):
		arena.free()
		await get_tree().process_frame
		CampaignPlan.clear()
		PlayerFleet.clear()
		_cleanup(path)
		_restore_text(PlayerFleet.PATH, fleet_backup)
		return
	var rows0: Array = PlayerFleet.snapshot_modules(hull_asm, true)
	_check((rows0[0] as Dictionary).has("hp"), "模块行带损伤列（重进不会'修好'）")
	# 绘制层级（`engine/view/draw_layers.gd`）：运输舰永远在载具下面，与生成顺序无关
	_check(hull_asm.z_index == DrawLayers.HULL, "母舰在 HULL 层（%d）" % hull_asm.z_index)
	var player_asm = arena.get("player_assembly")
	_check(is_instance_valid(player_asm) and player_asm.z_index == DrawLayers.ARTIFACT,
		"玩家车在 ARTIFACT 层（%d）" % (player_asm.z_index if is_instance_valid(player_asm) else -99))
	_check(is_instance_valid(player_asm) and player_asm.z_index > hull_asm.z_index,
		"载具画在母舰之上（%d > %d）" % [
			player_asm.z_index if is_instance_valid(player_asm) else -99, hull_asm.z_index])
	# 船级许可（§25.17）：编队/副本里"按模块行摊开"的船也必须带，
	# 否则配不上对、舰桥接管不了
	_check(bool(hull_asm.get_meta(&"drivable", false)), "母舰带 drivable 许可（舰桥能接管）")
	# 视野/缩放是**模块能力**（`Abilities.Sensor` 挂在舰桥模块上），不是刚体元数据
	var hull_vision := _sensor_vision(hull_asm)
	_check(hull_vision > 0.0, "母舰的舰桥带传感能力（视野 %.0f，缩放上限靠它）" % hull_vision)
	# 玩家把母舰丢在原地就走：挪一下 + 打掉一块血
	var dropped_pos := Vector2(420.0, -160.0)
	hull_asm.global_position = dropped_pos
	hull_asm.modules[0].hp = hull_asm.modules[0].def.hp * 0.4
	var want_hp := float(hull_asm.modules[0].hp)
	arena.free()  # = 撤离：`_exit_tree` 里 release_left + dump
	await get_tree().process_frame

	# ② 路径结算：母舰留在关卡（账本删掉），玩家自己那台还在
	_check(PlayerFleet.find(hull_id).is_empty(), "没带回来的母舰不再跟着回舰队（账本已删）")
	_check(not PlayerFleet.find(main_id).is_empty(), "玩家自己那台仍然在账本里")
	var doc := _read(path)
	var loose_doc: Array = doc.get("loose", [])
	_check(loose_doc.size() == 1, "副本里记下了无主母舰（%d）" % loose_doc.size())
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

	# ③ 只带玩家那台再进这一格：母舰还在原地（无主，可再配对开走）
	CampaignPlan.begin_player(cell, CampaignPlan.EDGE_WEST, 0.5)
	CampaignPlan.deploy_ids = [main_id]
	ContentResolver.set_level_file(path)
	var again = ArenaScene.instantiate()
	add_child(again)
	await _auto_place(again)
	for i in 30:
		await get_tree().physics_frame
	var loose1: Array = (again.get_meta(&"level_load", {}) as Dictionary).get("loose", [])
	_check(loose1.size() == 1, "重进后关卡里还有那台母舰（%d）" % loose1.size())
	var back = (loose1[0] as Dictionary).get("asm", null) if loose1.size() == 1 else null
	_check(is_instance_valid(back) and back.global_position.distance_to(dropped_pos) < 2.0,
		"重生的母舰就在丢下的位置（%s）" % (str(back.global_position) if is_instance_valid(back) else "无"))
	_check(is_instance_valid(back) and back.modules.size() == rows0.size(),
		"重进的母舰模块数一致（%d vs %d）" % [
			back.modules.size() if is_instance_valid(back) else -1, rows0.size()])
	_check(is_instance_valid(back) and back.z_index == DrawLayers.HULL,
		"重进的母舰仍在 HULL 层（%d）" % (back.z_index if is_instance_valid(back) else -99))
	_check(is_instance_valid(back) and bool(back.get_meta(&"drivable", false))
		and _sensor_vision(back) > 0.0,
		"重进的母舰仍可配对 / 舰桥仍带传感能力")
	again.free()
	await get_tree().process_frame

	CampaignPlan.clear()
	PlayerFleet.clear()
	_cleanup(path)
	_restore_text(PlayerFleet.PATH, fleet_backup)


## 一辆车身上最强的那块"电子传感"给多少视野（0 = 没有）。
func _sensor_vision(asm) -> float:
	if not is_instance_valid(asm):
		return 0.0
	var best := 0.0
	for m in asm.modules:
		if m == null or m.def == null:
			continue
		for ab in m.def.abilities:
			if ab is Abilities.Sensor:
				best = maxf(best, float(ab.vision_radius))
	return best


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


## 玩家正常进关（有玩家、走 dock_demo 内容脚本）：打掉的敌人同样要写回。
func _player_phase() -> void:
	var cell := Vector2i(97, 97)
	var path := LevelState.StrategyLevelForge.level_path(cell)
	_cleanup(path)
	_make_copy_from("res://game/data/strategy/templates/dock.json", path, cell)
	ContentResolver.set_level_file(path)
	StrikePlan.clear()
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 30:
		await get_tree().physics_frame
	_check(is_instance_valid(arena.get("player_assembly")), "正常进关有玩家载具")
	var npcs: Array = (arena.get_meta(&"level_load", {}) as Dictionary).get("npcs", [])
	_check(npcs.size() == 3, "正常进关也摆了 3 台敌人（实际 %d）" % npcs.size())
	if npcs.size() > 0 and is_instance_valid(npcs[0]["asm"]):
		arena.lifecycle.destroy(npcs[0]["asm"])
	await get_tree().physics_frame
	arena.free()
	await get_tree().process_frame
	var doc := _read(path)
	_check((doc.get("npcs", []) as Array).size() == 2,
		"玩家通关路径也写回了副本（敌人 3 → %d）" % (doc.get("npcs", []) as Array).size())
	_cleanup(path)


## 空投布场（§26.12 P4b）：工装没有鼠标，就用导演自己的环形扫描替玩家找落点。
## **大件先放**：1800×1800 的船体一旦被小车的 AABB 挡住就再没有容身之处；
## 真人也是先把母舰放到空处、再把小车放到船旁边。
## 找不到落点的那台就不放（Enter 时留在舰队）——这正是"放不下就不出击"的口径。
func _auto_place(arena) -> void:
	var place = arena.get("_phase")
	if place == null:
		return
	for i in 3:
		await get_tree().physics_frame
	var order: Array = CampaignPlan.deploy_ids.duplicate()
	order.sort_custom(func(a, b):
		return place.box_of(String(a)).get_area() > place.box_of(String(b)).get_area())
	for id in order:
		if not place.select(String(id)):
			continue
		var c: Vector2 = place.find_legal_centre(String(id))
		if not c.is_finite():
			print("[smoke] 布场：%s 在这张图里放不下（留在舰队）" % String(id))
			continue
		place.place_current(c)
		await get_tree().physics_frame
	if place.main_placed():
		place.confirm()
	else:
		print("[smoke] 布场：主控车没放下，工装不再按 Enter（那会取消整场行动）")
	for i in 3:
		await get_tree().physics_frame


func _make_copy(path: String) -> void:
	_make_copy_from(TEMPLATE, path, CELL)


func _make_copy_from(template: String, path: String, cell: Vector2i, strip_npcs := false) -> void:
	var f := FileAccess.open(template, FileAccess.READ)
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	doc["id"] = "strategy_%d_%d" % [cell.x, cell.y]
	doc["_strategy"] = {"cell": [cell.x, cell.y], "tag": "smoke", "template": template}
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
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
