extends Node2D

## 【测试工装 · 不属于引擎】空投布场（DESIGN §26.12 P4b）。
##
## 验的是"进关卡前先放落点"这一层，判据全在 `deploy_place.gd` 与 `CampaignPlan`：
##   1) 带编队进关 → 先布场：导演在场、物理没开打（敌人不动）、随队载具还没生成；
##   2) 轮廓合法性：踩墙 / 踩已放下的载具 / 出场地，全部放不下；
##   3) Q/E 按编队顺序切换；放下后自动跳到下一台没放的；
##   4) Enter：主控车没放 = 整场取消（判据在 `confirm_action()`）；
##      放下了 = 进关，**没放的从编队剔掉**（等于本次不出击，账本不动）；
##   5) 收尾：主控车被摆回落点（包围盒中心对齐、朝向归零、重新可见可碰撞），
##      随队载具按各自的落点生成并登记成无主载具。
##
## 用法：godot --headless --path . res://tools/tests/deploy_place_unit.tscn
## 退出码 = 失败条数（0 = 全过）。会动真实存档：先备份、测完写回。

const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const LevelState = preload("res://engine/strategy/level_state.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const StrikePlan = preload("res://engine/strategy/strike_plan.gd")

const TEMPLATE := "res://game/data/strategy/templates/dock.json"
const CELL := Vector2i(94, 94)
const ID_MAIN := "npc:player_demo@94,94"
const ID_SCOUT := "npc:player_demo@94,95"

var _pass := 0
var _fail := 0
var _path := ""
var _fleet_backup := ""


func _ready() -> void:
	_fleet_backup = _read_text(PlayerFleet.PATH)
	_path = LevelState.StrategyLevelForge.level_path(CELL)
	_cleanup(_path)
	_make_copy(_path)
	PlayerFleet.clear()

	await _t_placement()

	PlayerFleet.clear()
	CampaignPlan.clear()
	ContentResolver.set_level_file("")
	_cleanup(_path)
	_restore_text(PlayerFleet.PATH, _fleet_backup)
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _t_placement() -> void:
	PlayerFleet.import_ship({"id": ID_MAIN, "kind": "npc", "npc": "player_demo", "cell": [94, 94]})
	PlayerFleet.import_ship({"id": ID_SCOUT, "kind": "npc", "npc": "player_demo", "cell": [94, 95]})
	_check(not PlayerFleet.find(ID_MAIN).is_empty() and not PlayerFleet.find(ID_SCOUT).is_empty(),
		"两台载具都进了账本")
	CampaignPlan.begin_player(CELL, CampaignPlan.EDGE_WEST, 0.5)
	CampaignPlan.deploy_ids = [ID_MAIN, ID_SCOUT]
	_check(CampaignPlan.needs_placement(), "带编队进关要先布场")

	ContentResolver.set_level_file(_path)
	StrikePlan.clear()
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 20:
		await get_tree().physics_frame

	var place = arena.get("_deploy_place")
	_check(place != null, "关卡里生成了布场导演（%s）" % str(place))
	var player = arena.get("player_assembly")
	_check(is_instance_valid(player), "主控车已经生成（它要跟着玩家落地，不能等 Enter 才造）")
	_check(is_instance_valid(player) and not player.visible, "布场期间主控车隐形")
	_check(is_instance_valid(player) and player.collision_layer == 0, "布场期间主控车不参与碰撞")
	var loose0: Array = (arena.get_meta(&"level_load", {}) as Dictionary).get("loose", [])
	_check(loose0.is_empty(), "布场期间随队载具还没生成（%d）" % loose0.size())
	_check(not arena.get("_net_watch"), "单人布场，不在联机观看模式")
	if place == null or not is_instance_valid(player):
		arena.free()
		await get_tree().process_frame
		return

	# ① Q/E 按编队顺序切换
	_check(place.current_id() == ID_MAIN, "一开始选中的是主控车（%s）" % place.current_id())
	place.cycle(1)
	_check(place.current_id() == ID_SCOUT, "E 切到下一台（%s）" % place.current_id())
	place.cycle(1)
	_check(place.current_id() == ID_MAIN, "E 再切一圈回到主控车（%s）" % place.current_id())
	place.cycle(-1)
	_check(place.current_id() == ID_SCOUT, "Q 反向切（%s）" % place.current_id())
	place.cycle(1)

	# ② 合法性：踩墙 / 出场地 / 与已放下的重叠
	var box: Rect2 = place.box_of(ID_MAIN)
	_check(box.size.x > 10.0 and box.size.y > 10.0,
		"主控车的轮廓是从场上那台实测的（%.0f×%.0f）" % [box.size.x, box.size.y])
	var wall_centre := _wall_centre(arena)
	_check(wall_centre.is_finite(), "关卡里有一堵墙可以拿来当反例")
	if wall_centre.is_finite():
		var blocked: Dictionary = place.legal_at(wall_centre, box)
		_check(not bool(blocked["ok"]), "轮廓压墙 → 放不下（%s）" % String(blocked["reason"]))
		_check(String(blocked["reason"]).contains("墙"),
			"拒绝原因说的是踩到墙，不是碰巧出界（%s）" % String(blocked["reason"]))
	var outside: Dictionary = place.legal_at(Vector2(4000.0, 0.0), box)
	_check(not bool(outside["ok"]), "轮廓出场地 → 放不下（%s）" % String(outside["reason"]))

	var main_spot: Vector2 = place.find_legal_centre(ID_MAIN)
	_check(main_spot.is_finite(), "场地里找得到一个合法落点（%s）" % str(main_spot))
	if not main_spot.is_finite():
		arena.free()
		await get_tree().process_frame
		return
	_check(place.place_current(main_spot), "主控车放得下")
	_check(place.main_placed(), "主控车已放下")
	_check(place.current_id() == ID_SCOUT, "放下后自动跳到下一台没放的（%s）" % place.current_id())
	var overlap: Dictionary = place.legal_at(main_spot, place.box_of(ID_SCOUT), ID_SCOUT)
	_check(not bool(overlap["ok"]), "轮廓压在已放下的载具上 → 放不下（%s）"
		% String(overlap["reason"]))
	_check(not place.place_current(main_spot), "非法落点不会登记（还是没放下）")
	_check(not place.spots().has(ID_SCOUT), "非法落点没有写进落点表")

	# ③ 一台都不放就按 Enter = 整场取消；这里只验判据（真取消会换场景）
	_check(place.confirm_action() == "place", "主控车放下后 Enter 是进关（%s）"
		% place.confirm_action())

	# ④ 只放主控车就 Enter：没放的从编队剔掉，账本不动
	var before: int = PlayerFleet.vehicles().size()
	place.confirm()
	for _i in 12:
		await get_tree().physics_frame
	_check(arena.get("_deploy_place") == null, "布场收尾后导演已交班")
	_check(CampaignPlan.deploy_ids == [ID_MAIN],
		"没放下的那台从编队剔掉（%s）" % str(CampaignPlan.deploy_ids))
	_check(PlayerFleet.vehicles().size() == before,
		"账本一台不少（%d → %d）：没放下的只是这一程没出击" % [before, PlayerFleet.vehicles().size()])
	_check(not PlayerFleet.find(ID_SCOUT).is_empty(), "没放下的随队车还在舰队里")

	# 主控车按落点归位：包围盒中心对齐落点、朝向归零、重新可见可碰撞
	_check(is_instance_valid(player) and player.visible, "主控车重新可见")
	_check(is_instance_valid(player) and player.collision_layer != 0, "主控车重新参与碰撞")
	_check(not player.freeze, "主控车解除冻结")
	var local := _body_box(player)
	var got := Rect2(player.global_position + local.position, local.size)
	var want := Rect2(main_spot - box.size * 0.5, box.size)
	_check(got.get_center().distance_to(want.get_center()) < 3.0,
		"主控车的包围盒中心就在落点上（%s vs %s）" % [str(got.get_center().round()), str(main_spot.round())])
	_check(absf(player.rotation) < 0.001, "落点不旋转（%.4f）" % player.rotation)
	var loose1: Array = (arena.get_meta(&"level_load", {}) as Dictionary).get("loose", [])
	_check(loose1.is_empty(), "没放下的随队车没有生成到场上（%d）" % loose1.size())
	arena.free()
	await get_tree().process_frame

	# ⑤ 两台都放：随队车按自己的落点生成，并登记成无主载具
	CampaignPlan.begin_player(CELL, CampaignPlan.EDGE_WEST, 0.5)
	CampaignPlan.deploy_ids = [ID_MAIN, ID_SCOUT]
	ContentResolver.set_level_file(_path)
	var again = ArenaScene.instantiate()
	add_child(again)
	for _i in 20:
		await get_tree().physics_frame
	var p2 = again.get("_deploy_place")
	_check(p2 != null, "第二次进关同样先布场")
	if p2 != null:
		var s1: Vector2 = p2.find_legal_centre(ID_MAIN)
		_check(p2.place_current(s1), "主控车放下（%s）" % str(s1))
		var s2: Vector2 = p2.find_legal_centre(ID_SCOUT)
		_check(s2.is_finite() and p2.place_current(s2), "随队车放下（%s）" % str(s2))
		p2.confirm()
		for _i in 12:
			await get_tree().physics_frame
		_check(CampaignPlan.deploy_ids.size() == 2, "两台都进关（%d）" % CampaignPlan.deploy_ids.size())
		var loose2: Array = (again.get_meta(&"level_load", {}) as Dictionary).get("loose", [])
		_check(loose2.size() == 1, "随队车登记成无主载具（%d）" % loose2.size())
		if loose2.size() == 1:
			var escort = (loose2[0] as Dictionary).get("asm", null)
			_check(is_instance_valid(escort), "随队车生成了真装配体")
			if is_instance_valid(escort):
				var eb: Rect2 = PlayerFleet.spec_box(PlayerFleet.find(ID_SCOUT))
				_check(escort.global_position.distance_to(s2 - eb.get_center()) < 3.0,
					"随队车就在玩家放的位置上（%s vs %s）"
						% [str(escort.global_position.round()), str((s2 - eb.get_center()).round())])
		_check(again.get("_deploy_place") == null, "收尾后布场交班")
	again.free()
	await get_tree().process_frame


# ---------------------------------------------------------------- 工具

## 场上一堵**内部**墙的中心（拿它当"轮廓踩墙"的反例）。
## 边界墙的坐标贴着场地边（±1560），压上去会先被"出场地"拦下，验不到墙这一条。
func _wall_centre(arena) -> Vector2:
	var res: Dictionary = arena.get_meta(&"level_load", {})
	var inner := Rect2(Vector2(-1200.0, -1200.0), Vector2(2400.0, 2400.0))
	var bodies: Dictionary = res.get("wall_bodies", {})
	for key in bodies.keys():
		var b = bodies[key]
		if is_instance_valid(b) and inner.has_point(b.global_position):
			return b.global_position
	return Vector2.INF


## 一台装配体的实测 AABB（与 `deploy_place.gd::_body_box` 同一口径）。
func _body_box(asm) -> Rect2:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	if not is_instance_valid(asm):
		return Rect2()
	for m in asm.modules:
		if m == null or not is_instance_valid(m) or m.def == null:
			continue
		for p in m.def.polygon:
			var q: Vector2 = m.local_xform * p
			lo = lo.min(q)
			hi = hi.max(q)
	if not (lo.is_finite() and hi.is_finite()):
		return Rect2()
	return Rect2(lo, hi - lo)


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


func _restore_text(path: String, text: String) -> void:
	if text.is_empty():
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _make_copy(path: String) -> void:
	var f := FileAccess.open(TEMPLATE, FileAccess.READ)
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	doc["id"] = "strategy_%d_%d" % [CELL.x, CELL.y]
	doc["_strategy"] = {"cell": [CELL.x, CELL.y], "tag": "smoke", "template": TEMPLATE}
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(LevelState.StrategyLevelForge.OUT_DIR))
	var w := FileAccess.open(path, FileAccess.WRITE)
	w.store_string(JSON.stringify(doc, "\t", false) + "\n")
	w.close()


func _cleanup(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
