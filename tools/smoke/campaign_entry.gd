extends Node2D

## 【测试工装 · 不属于引擎】战役进/出场冒烟（DESIGN §25.16）。
##
## 验证用户口径：
##   * 战役关卡在四条边上自动生成进出口 Nature（同一种，不分进出）；
##   * 玩家按 Enter 进格：从**最近那条边**进场，**沿边位置与战略格等比例**；
##   * 战略武器进场也是"对应边 + 等比例"（不是随机、不是射线打到角上）。
##
## 用法：godot --headless --path . res://tools/smoke/campaign_entry.tscn

const ArenaScene = preload("res://game/scenes/arena.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const StrategyGrid = preload("res://engine/strategy/grid.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")

const TEMPLATE := "res://game/data/strategy/templates/dock.json"
const CELL := Vector2i(94, 94)

var _fail := 0


func _ready() -> void:
	# ① 纯函数：最近边 / 等比例 / 回图位置
	_check(StrategyGrid.nearest_edge(Vector2(2.1, 3.5), Vector2i(2, 3)) == &"west",
		"贴左边 → 西边")
	_check(StrategyGrid.nearest_edge(Vector2(2.9, 3.5), Vector2i(2, 3)) == &"east",
		"贴右边 → 东边")
	_check(StrategyGrid.nearest_edge(Vector2(2.5, 3.1), Vector2i(2, 3)) == &"north",
		"贴上边 → 北边")
	_check(StrategyGrid.nearest_edge(Vector2(2.5, 3.95), Vector2i(2, 3)) == &"south",
		"贴下边 → 南边")
	_check(is_equal_approx(StrategyGrid.edge_ratio(Vector2(2.1, 3.75), Vector2i(2, 3), &"west"), 0.75),
		"西/东边的沿边比例看 y")
	_check(is_equal_approx(StrategyGrid.edge_ratio(Vector2(2.2, 3.9), Vector2i(2, 3), &"south"), 0.2),
		"南/北边的沿边比例看 x")
	var back := StrategyGrid.edge_position(Vector2i(2, 3), &"east", 0.25)
	_check(back.x > 2.95 and back.x < 3.0 and is_equal_approx(back.y, 3.25),
		"离场回图：东边 0.25 处、缩在格内（%s）" % str(back))

	# ② 战役进关：四边进出口 + 玩家按最近边等比例出生
	var path := StrategyLevelForge.level_path(CELL)
	_make_copy(path)
	ContentResolver.set_level_file(path)
	CampaignPlan.begin_player(CELL, &"west", 0.75)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for i in 30:
		await get_tree().physics_frame
	var res: Dictionary = arena.get_meta(&"level_load", {})
	var zones: Dictionary = res.get("entry_zones", {})
	_check(zones.size() == 4, "战役关卡生成了 4 个进出口（实际 %d）" % zones.size())
	_check(int(res.get("events", -1)) == 0,
		"战役模式不处理撤离点（事件区 %d 块，应为 0）" % int(res.get("events", -1)))
	var bounds: Rect2 = res.get("arena_bounds", Rect2())
	_check(bounds.size.x > 100.0 and bounds.size.y > 100.0, "场地内沿 %s" % str(bounds))
	var asm = arena.get("player_assembly")
	_check(is_instance_valid(asm), "战役进关生成了玩家载具")
	var west = zones.get(CampaignPlan.EDGE_WEST, null)
	if is_instance_valid(asm) and is_instance_valid(west):
		var zr: Rect2 = west.rect
		var expect_y := bounds.position.y + 0.75 * bounds.size.y
		_check(absf(asm.global_position.y - expect_y) < 2.0,
			"玩家沿边位置与战略格等比例（y %.1f ≈ %.1f）" % [asm.global_position.y, expect_y])
		_check(absf(asm.global_position.x - (zr.end.x - 24.0)) < 2.0,
			"玩家出生在西边进出口区内侧（x %.1f ≈ %.1f）" % [
				asm.global_position.x, zr.end.x - 24.0])
	# 离场触发：把玩家挪到"左边 0.3"的位置，进出口应该记下"边 + 比例"（不切场景）
	if is_instance_valid(asm):
		asm.global_position = Vector2(0.0, bounds.position.y + 0.3 * bounds.size.y)
		var recorded: bool = west.record_exit(asm) if is_instance_valid(west) else false
		_check(recorded, "进出口认到了玩家离场")
		var exit_rec := CampaignPlan.take_exit()
		_check(not exit_rec.is_empty() and exit_rec["edge"] == &"west"
			and absf(float(exit_rec["ratio"]) - 0.3) < 0.02,
			"离场记录为 西边 0.30（实际 %s）" % str(exit_rec))
	arena.free()
	await get_tree().process_frame

	# ③ 战略武器：对应边 + 等比例（不是射线打到哪算哪）
	var b := StrikePlan.ARENA_BOUNDS
	var inner := b.grow(-StrikePlan.ENTRY_INSET)
	var target := b.position + Vector2(0.3, 0.62) * b.size
	for dir in [Vector2(1, 0.4), Vector2(-1, -0.2), Vector2(0.2, 1), Vector2(-0.1, -1)]:
		var entry := StrikePlan.entry_point(target, dir.normalized())
		var on_edge := (absf(entry.x - inner.position.x) < 1.0 or absf(entry.x - inner.end.x) < 1.0
			or absf(entry.y - inner.position.y) < 1.0 or absf(entry.y - inner.end.y) < 1.0)
		var proportional := absf(entry.x - target.x) < 1.0 or absf(entry.y - target.y) < 1.0
		_check(on_edge and proportional,
			"导弹等比例进场 dir=%s → %s" % [str(dir), str(entry)])

	# ④ 离场记录：战略图取走"边 + 比例"
	CampaignPlan.begin_player(CELL, &"south", 0.4)
	CampaignPlan.finish_exit(CELL, &"east", 0.25)
	var pending := CampaignPlan.take_exit()
	_check(not pending.is_empty() and pending["edge"] == &"east"
		and is_equal_approx(float(pending["ratio"]), 0.25), "离场记录（边 + 比例）可被战略图取走")
	_check(CampaignPlan.take_exit().is_empty(), "离场记录只消费一次")

	_cleanup(path)
	ContentResolver.set_level_file("")
	print("[smoke] 失败 %d" % _fail)
	await get_tree().process_frame
	get_tree().quit(_fail)


func _make_copy(path: String) -> void:
	var f := FileAccess.open(TEMPLATE, FileAccess.READ)
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	doc["id"] = "strategy_94_94"
	doc["_strategy"] = {"cell": [CELL.x, CELL.y], "tag": "smoke", "template": TEMPLATE}
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(StrategyLevelForge.OUT_DIR))
	var w := FileAccess.open(path, FileAccess.WRITE)
	w.store_string(JSON.stringify(doc, "\t", false) + "\n")
	w.close()


func _cleanup(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _check(cond: bool, what: String) -> void:
	if cond:
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
