extends Node2D

## 【测试工装 · 不属于引擎】出击编队界面（DESIGN §26.12 P4）。
##
## 测的是"选人 + 编队检查"这一层，判据仍全在 `player_fleet.deploy_plan()`：
##   * 战略图上的进关入口指的是这个场景（不是直接进 ARENA）；
##   * 列表分队长（★ 单选，有活核的车才能点）/ 僚机（勾选，必须有活无线模块）；
##   * 默认：第一台带核的当队长 + 所有能当僚机的勾上；"只能当队长"的第二台默认不勾、勾不上；
##   * 队长的车排第一（`deploy_ids[0]` = 玩家主控车）。
##
## 用法：godot --headless --path . --quit-after 1200 res://tools/tests/deploy_select_unit.tscn
## 退出码 = 失败条数（0 = 全过）。会动真实存档：先备份、测完写回。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const StrategyMapScript = preload("res://game/scenes/strategy_map.gd")
const DeploySelectScene = preload("res://game/scenes/deploy_select.tscn")

const ID_SOLO := "npc:带核@3,3"
const ID_PAIRED := "npc:随队@3,4"
const ID_BARE := "npc:裸块@3,5"
const ID_CORE2 := "npc:二核@3,6"

var _pass := 0
var _fail := 0
var _backup := {}


func _ready() -> void:
	_backup[PlayerFleet.PATH] = _read_text(PlayerFleet.PATH)
	_backup[PlayerFleet.LEGACY_PATH] = _read_text(PlayerFleet.LEGACY_PATH)
	PlayerFleet.clear()
	CampaignPlan.clear()
	CampaignPlan.begin_player(Vector2i(2, 3), &"east", 0.5)

	_t_entry()
	PlayerFleet.import_ship({"kind": "npc", "npc": "带核", "cell": [3, 3],
		"modules": [_row({"core": true, "wireless": true})]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "随队", "cell": [3, 4],
		"modules": [_row({"wireless": true})]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "裸块", "cell": [3, 5],
		"modules": [_row({})]})
	PlayerFleet.import_ship({"kind": "npc", "npc": "二核", "cell": [3, 6],
		"modules": [_row({"core": true})]})

	await _t_scene()
	await _t_toggle()
	await _t_fuel()

	PlayerFleet.clear()
	CampaignPlan.clear()
	_restore()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _t_entry() -> void:
	_check(StrategyMapScript.DEPLOY_SELECT == "res://game/scenes/deploy_select.tscn",
		"战略图的进关入口是出击编队（%s）" % StrategyMapScript.DEPLOY_SELECT)
	_check(StrategyMapScript.DEPLOY_SELECT == DeploySelectScene.resource_path,
		"常量与场景文件一致")


func _t_scene() -> void:
	var sv = DeploySelectScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame
	_check(String(sv._title.text).contains("2,3"), "标题写明目标格（%s）" % sv._title.text)
	var rows: Array = sv._list.get_children()
	_check(rows.size() == 4, "四台载具都列出来（%d）" % rows.size())
	var toggles: Array = []
	for r in rows:
		for c in (r as Node).get_children():
			if c is Button and (c as Button).toggle_mode:
				toggles.append(c)
	_check(toggles.size() == 4, "每台一个勾选框（%d）" % toggles.size())
	var disabled := 0
	for b in toggles:
		if (b as Button).disabled:
			disabled += 1
	_check(disabled == 3, "只有带无线的随队车能勾（队长 / 二核 / 裸块都禁用，%d）" % disabled)
	_check(not sv._go.disabled, "默认编队（队长 + 随队）可以出击")
	_check(String(sv._summary.text).contains("可以出击"), "摘要写明可以出击（%s）"
		% sv._summary.text)
	_check(String(sv._summary.text).contains("队长"), "摘要标出队长（%s）"
		% sv._summary.text)
	_check(String(sv._summary.text).contains("僚机：1 台"), "摘要分出僚机台数（%s）"
		% sv._summary.text)
	# 默认队长 = 第一台带核的；它排第一（进场当玩家主控车）
	_check(String(sv._leader) == ID_SOLO, "默认队长是第一台带核的（%s）" % sv._leader)
	var ids: Array = sv._selected()
	_check(ids == [ID_SOLO, ID_PAIRED], "默认编队 = 队长 + 随队（%s）" % str(ids))
	sv.queue_free()
	await get_tree().process_frame


func _t_toggle() -> void:
	var sv = DeploySelectScene.instantiate()
	add_child(sv)
	for i in 3:
		await get_tree().process_frame
	# 队长只能是有活核的车
	sv._pick_leader(ID_PAIRED)
	_check(String(sv._leader) == ID_SOLO, "没核的随队车点不成队长（%s）" % sv._leader)
	# 换成"带核但没无线"的队长 → 遥控链路没了，僚机一台都带不了
	sv._pick_leader(ID_CORE2)
	_check(String(sv._leader) == ID_CORE2, "点 ☆ 换队长（%s）" % sv._leader)
	_check(sv._selected() == [ID_CORE2], "队长没无线时僚机自动掉队（%s）" % str(sv._selected()))
	_check(not sv._go.disabled, "队长单飞仍然可以出击")
	_check(String(sv._summary.text).contains("队长没有无线模块"), "摘要写明队长没链路（%s）"
		% sv._summary.text)
	# 换回带链路的队长 → 随队车又能带
	sv._pick_leader(ID_SOLO)
	_check(sv._selected() == [ID_SOLO, ID_PAIRED], "换回带链路的队长后僚机回来（%s）"
		% str(sv._selected()))
	# 取消随队 → 只剩队长单飞，仍然合法
	sv._toggle(false, ID_PAIRED)
	_check(not sv._go.disabled, "只有队长一台也能出击")
	_check(sv._selected() == [ID_SOLO], "取消僚机后只剩队长（%s）" % str(sv._selected()))
	# 没核当不了队长；带核的车当不了僚机；队长没链路带不了僚机
	var plan: Dictionary = PlayerFleet.deploy_plan(ID_PAIRED, [])
	_check(not bool(plan["ok"]), "没有核心的车当不了队长")
	var plan_two_cores: Dictionary = PlayerFleet.deploy_plan(ID_SOLO, [ID_CORE2])
	_check(not bool(plan_two_cores["ok"]), "带核的车不能当僚机")
	_check(String(plan_two_cores["reason"]).contains("当不了僚机"),
		"原因写明当不了僚机（%s）" % String(plan_two_cores["reason"]))
	var plan_linkless: Dictionary = PlayerFleet.deploy_plan(ID_CORE2, [ID_PAIRED])
	_check(not bool(plan_linkless["ok"]), "队长没无线模块时带不了僚机")
	_check(String(plan_linkless["reason"]).contains("队长没有无线模块"),
		"原因写明队长没链路（%s）" % String(plan_linkless["reason"]))
	# 主控车用的 prefab：带核那块必须排第一（arena 用 modules[0] 当控制器）
	var pref: Dictionary = PlayerFleet.as_prefab(ID_SOLO)
	_check(not pref.is_empty(), "带核的载具能摊成 prefab")
	if not pref.is_empty():
		var specs: Array = pref["specs"]
		_check(specs.size() == 1, "prefab 块数与记录一致（%d）" % specs.size())
		_check((specs[0]["def"] as ModuleDef).is_core, "第一块就是核心")
		_check(int(pref["hull_index"]) == 0, "hull_index 指向第一块（%d）" % int(pref["hull_index"]))
	_check(PlayerFleet.as_prefab(ID_PAIRED).is_empty(), "无核的载具摊不成主控 prefab")
	# 但**随队**要能摊：无核的载具（航母/无线机）照样有自己的块
	_check(PlayerFleet.to_specs(PlayerFleet.find(ID_PAIRED)).size() == 1,
		"无核的载具仍能摊成随队 specs")
	# 占地半径（外接圆）：进关排开靠它判"会不会压在一起"
	var r1: float = PlayerFleet.footprint_radius(PlayerFleet.find(ID_SOLO))
	_check(absf(r1 - sqrt(100.0 / PI)) < 0.5, "没有多边形列时按面积当圆（%.2f）" % r1)
	var poly_rec := {"id": "npc:方块@0,0", "modules": [{
		"area": 5000.0, "alive": true, "pos": [0.0, 0.0], "rot": 0.0,
		"polygon": [[0.0, 0.0], [100.0, 0.0], [100.0, 100.0]]}]}
	_check(absf(PlayerFleet.footprint_radius(poly_rec) - 141.42) < 0.5,
		"有多边形列时取顶点最远距离（%.2f）" % PlayerFleet.footprint_radius(poly_rec))

	# 进关排布：母舰 1800×1800 先落中心，小车照样能落在场内且不压上去
	var hull_box: Rect2 = PlayerFleet.footprint_box(poly_rec)
	_check(absf(hull_box.size.x - 100.0) < 1.0, "包围盒按多边形顶点算（%.1f）" % hull_box.size.x)
	var big := Rect2(Vector2(-900.0, -900.0), Vector2(1800.0, 1800.0))
	var small := Rect2(Vector2(-100.0, -60.0), Vector2(200.0, 120.0))
	var bounds := Rect2(-1500.0, -1500.0, 3000.0, 3000.0).grow(-80.0)
	var centres: Array = PlayerFleet.layout_boxes(bounds, [small, big])
	_check(centres.size() == 2, "两台都排到了位置")
	var big_centre: Vector2 = centres[1]
	_check(big_centre.length() < 100.0, "大件先落中心（%.0f,%.0f）"
		% [big_centre.x, big_centre.y])
	var placed_big := Rect2(big_centre - big.size * 0.5, big.size)
	var placed_small := Rect2((centres[0] as Vector2) - small.size * 0.5, small.size)
	_check(bounds.encloses(placed_big) and bounds.encloses(placed_small),
		"两台都留在场界内（大件 %s / 小车 %s）" % [str(placed_big), str(placed_small)])
	_check(not placed_small.intersects(placed_big), "小车没有压在大件上")
	# 从码头左侧进场：**超大件（母舰）回场心**，小件才跟着进场点
	# （母舰 1800 在 2840 的可排区里无处可躲，跟着起点只会紧贴玩家 = "盖在载具上"）
	var hull_at_centre: Array = PlayerFleet.layout_boxes(bounds, [big], Vector2(-1300.0, 0.0), [])
	_check(absf((hull_at_centre[0] as Vector2).x) < 300.0,
		"超大件回场心（%.0f）" % (hull_at_centre[0] as Vector2).x)
	var small_follow: Array = PlayerFleet.layout_boxes(bounds, [small], Vector2(-1300.0, 0.0), [])
	_check((small_follow[0] as Vector2).x < -1000.0,
		"小件跟着进场点（%.0f）" % (small_follow[0] as Vector2).x)
	# 进场点附近的槽位被主控车占住时，母舰要避开它
	var reserved_box := Rect2(Vector2(-1400.0, -60.0), Vector2(200.0, 120.0))
	var avoided: Array = PlayerFleet.layout_boxes(bounds, [big], Vector2(-1300.0, 0.0),
		[reserved_box])
	var avoided_rect := Rect2((avoided[0] as Vector2) - big.size * 0.5, big.size)
	_check(not avoided_rect.intersects(reserved_box), "母舰不与主控车重叠")

	# 甲板是**共享活动面**：运输舰的甲板上跑着别的载具（含敌人的），
	# 所以它的 AABB 不能拿来排斥小车，否则队友全被推到船外。`ghosts` 里的盒子不占位。
	var deck := Rect2(Vector2(-800.0, -800.0), Vector2(1600.0, 1600.0))
	var tiny := Rect2(Vector2(-100.0, -60.0), Vector2(200.0, 120.0))
	var blocked: Array = PlayerFleet.layout_boxes(bounds, [deck, tiny], Vector2.ZERO, [], [])
	var blocked_rect := Rect2((blocked[1] as Vector2) - tiny.size * 0.5, tiny.size)
	_check(not blocked_rect.intersects(deck), "不标 ghost 时，大件把小车挤出去（%.0f,%.0f）"
		% [(blocked[1] as Vector2).x, (blocked[1] as Vector2).y])
	var shared: Array = PlayerFleet.layout_boxes(bounds, [deck, tiny], Vector2.ZERO, [], [deck])
	_check((shared[1] as Vector2).is_equal_approx(Vector2.ZERO),
		"甲板（ghost）不排斥小车：小车就落在甲板上（%.0f,%.0f）"
		% [(shared[1] as Vector2).x, (shared[1] as Vector2).y])
	# ghost 只是"不挡别人"，它自己仍要避开已占位的主控车
	var main_slot := Rect2(Vector2(400.0, -60.0), Vector2(200.0, 120.0))
	var ghost_away: Array = PlayerFleet.layout_boxes(bounds, [deck], Vector2.ZERO, [main_slot])
	var ghost_rect := Rect2((ghost_away[0] as Vector2) - deck.size * 0.5, deck.size)
	_check(not ghost_rect.intersects(main_slot), "ghost 自己照样躲开主控车（%.0f,%.0f）"
		% [(ghost_away[0] as Vector2).x, (ghost_away[0] as Vector2).y])
	sv.queue_free()
	await get_tree().process_frame


# ---------------------------------------------------------------- 燃料（§26.2）

## 口径：每格 = 一次 60 s 匀加速的动能 ½mv²（质量参与），按轨迹长度分摊。
## 1 px = 1 cm、1 质量单位 ≈ 1 t；1 单位燃料 = 10 MJ。
func _t_fuel() -> void:
	PlayerFleet.clear()
	_check(absf(float(PlayerFleet.resources().get("fuel", 0.0)) - PlayerFleet.STARTER_FUEL) < 0.01,
		"新档有起步燃料（%.1f）" % float(PlayerFleet.resources().get("fuel", 0.0)))

	# 一行：mass 10、thrust 1000、grip 100 → 巡航 (900/10)*60 = 5400 px/s = 54 m/s
	# E = ½ × 10000 kg × 54² = 14.58 MJ → 1.458 单位/格
	var rec := {"id": "npc:油耗车@1,1", "kind": "npc", "modules": [_row({})]}
	var per_cell: float = PlayerFleet.fuel_per_cell(rec)
	_check(absf(per_cell - 1.458) < 0.01, "每格燃料 = ½mv² 折算（%.3f，期望 1.458）" % per_cell)
	_check(absf(PlayerFleet.fuel_per_px(rec) - per_cell / 3000.0) < 1e-6,
		"按轨迹长度分摊到每 px（%.6f）" % PlayerFleet.fuel_per_px(rec))

	# 质量真的参与：同样的推力、质量翻倍 → 动能减半
	var heavy := {"id": "npc:重车@1,2", "kind": "npc",
		"modules": [_row({"mass": 20.0})]}
	_check(absf(PlayerFleet.fuel_per_cell(heavy) - per_cell * 0.5) < 0.01,
		"质量翻倍 → 每格耗能减半（%.3f vs %.3f）"
		% [PlayerFleet.fuel_per_cell(heavy), per_cell])

	# 搭载状态不烧油
	var carried := {"id": "npc:被载@1,3", "kind": "npc", "carrier": "npc:母舰@1,4",
		"modules": [_row({})]}
	_check(PlayerFleet.fuel_per_cell(carried) == 0.0, "被搭载的载具不烧燃料")

	# 省油系数是**发动机 buff**（记录上的 fuel_scale），不是物理结果：
	# 同等能耗下母舰的发动机只烧 0.01，玩家车是 1.0
	var hull := {"id": "hull:core:mothership_corvette@1,5", "kind": "hull",
		"fuel_scale": 0.01, "modules": [_row({})]}
	_check(absf(PlayerFleet.fuel_per_cell(hull) - per_cell * 0.01) < 0.001,
		"母舰发动机 buff：同等能耗只烧 0.01（%.5f vs %.3f）"
		% [PlayerFleet.fuel_per_cell(hull), per_cell])
	_check(PlayerFleet.fuel_per_cell(rec) == PlayerFleet.fuel_per_cell(
		{"id": "x", "kind": "npc", "fuel_scale": 1.0, "modules": [_row({})]}),
		"普通载具没有折扣（fuel_scale 默认 1）")


	# 走不动的车不烧油
	var stuck := {"id": "npc:死车@1,6", "kind": "npc",
		"modules": [_row({"thrust": 50.0})]}
	_check(PlayerFleet.fuel_per_cell(stuck) == 0.0, "推不动的车不算油耗")
	await get_tree().process_frame


# ---------------------------------------------------------------- 工具

func _row(flags: Dictionary) -> Dictionary:
	return {
		"def": "core:test", "pos": [0.0, 0.0], "rot": 0.0,
		"area": 100.0, "mass": float(flags.get("mass", 10.0)),
		"thrust": float(flags.get("thrust", 1000.0)), "grip": 100.0,
		"fallback": 150.0, "grip_scale": 1.0, "passable": false, "alive": true,
		"core": bool(flags.get("core", false)),
		"wireless": bool(flags.get("wireless", false)),
	}


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)


func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	return f.get_as_text()


func _restore() -> void:
	for path in _backup.keys():
		var text := String(_backup[path])
		if text.is_empty():
			if FileAccess.file_exists(path):
				DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
			continue
		var f := FileAccess.open(path, FileAccess.WRITE)
		if f != null:
			f.store_string(text)
