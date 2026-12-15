extends Node2D

## 【测试工装 · 不属于引擎】战略地图单测（DESIGN §25.12）。
##
## 测的是"战略地图这一层"的四条规则，不是某一关的摆场：
##   1) 坐标 ↔ 格：位置是连续坐标（格单位），格索引 = floor；格中心 = 格 + 0.5。
##   2) 射程：坐标直线距离（圆）；落点够不着时截在射程边上；**判定格 = 落点所在格**。
##   3) 标签 → 模板：后写的区间盖住前面的，没配的标签回落默认标签。
##   4) 首次访问生成：一格一文件、已存在不重写、生成出来的 JSON 能被
##      `ContentResolver.set_level_file` + `LevelLoader.level_def` 直接读出，内容清单干净。
##
## 用法：godot --headless --path . res://tools/tests/strategy_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const StrategyGrid = preload("res://engine/strategy/grid.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const LevelLoader = preload("res://game/prefabs/level_loader.gd")

const MAP_PATH := "data/strategy/map.json"
## 单测专用格：远离 10×8 的地图，不会和玩家真用到的产物撞名。
const TEST_CELL := Vector2i(997, 997)

var _pass := 0
var _fail := 0
var _map: Dictionary = {}


func _ready() -> void:
	print("[test] 战略地图 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var text := ContentResolver.read_text(MAP_PATH)
	var parsed = JSON.parse_string(text) if not text.is_empty() else null
	if not (parsed is Dictionary):
		push_error("[test] 读不到战略地图 %s" % MAP_PATH)
		await get_tree().process_frame
		get_tree().quit(99)
		return
	_map = parsed

	_t_coords()
	_t_range()
	_t_tags()
	_t_forge()
	_t_generated_level_loads()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## ① 坐标 ↔ 格
func _t_coords() -> void:
	_ok(StrategyGrid.cell_of(Vector2(2.35, 3.71)) == Vector2i(2, 3),
		"连续坐标 (2.35, 3.71) 落在格 (2,3)")
	_ok(StrategyGrid.cell_of(Vector2(0.0, 0.0)) == Vector2i(0, 0), "原点属于格 (0,0)")
	_ok(StrategyGrid.cell_of(Vector2(-0.1, -0.1)) == Vector2i(-1, -1),
		"负坐标向下取整（-0.1 → -1）")
	_ok(StrategyGrid.cell_center(Vector2i(2, 3)) == Vector2(2.5, 3.5), "格中心 = 格 + 0.5")
	_ok(StrategyGrid.clamp_pos(Vector2(-2.0, 99.0), 10, 8) == Vector2(0.0, 8.0),
		"位置钳在地图 [0,cols]×[0,rows]（贴边合法）")
	_ok(StrategyGrid.in_bounds(Vector2i(9, 7), 10, 8) and not StrategyGrid.in_bounds(Vector2i(10, 7), 10, 8),
		"格边界：col 9 在内、col 10 在外")
	# 斜走归一化：0.5 秒 × 2 格/秒 = 正好 1 格距离
	var from := Vector2(1.0, 1.0)
	var to := StrategyGrid.move(from, Vector2(1.0, 1.0), 2.0, 0.5, 10, 8)
	_ok(is_equal_approx(from.distance_to(to), 1.0), "斜走不比直走快（位移 = 1.000 格）")
	_ok(StrategyGrid.move(Vector2.ZERO, Vector2(-1.0, -1.0), 2.0, 0.5, 10, 8) == Vector2.ZERO,
		"地图左上角原地不动（钳制生效）")
	# 像素 ↔ 坐标往返
	var origin := Vector2(100.0, 60.0)
	var pos := Vector2(3.25, 5.5)
	var px := StrategyGrid.to_px(pos, 56.0, origin)
	_ok(StrategyGrid.to_pos(px, 56.0, origin).is_equal_approx(pos), "像素 ↔ 连续坐标往返一致")


## ② 射程与落点
func _t_range() -> void:
	var origin := Vector2.ZERO
	_ok(StrategyGrid.in_range(origin, Vector2(3.0, 4.0), 5.0), "距离正好 5.0 → 够得着（含边界）")
	_ok(not StrategyGrid.in_range(origin, Vector2(3.0, 4.0), 4.999), "距离 5.0 > 射程 4.999 → 够不着")
	_ok(StrategyGrid.landing_point(origin, Vector2(1.0, 1.0), 5.0) == Vector2(1.0, 1.0),
		"射程内：落点就是瞄准点")
	_ok(StrategyGrid.landing_point(origin, Vector2(10.0, 0.0), 5.0) == Vector2(5.0, 0.0),
		"超射程：落点截在射程边上（10 → 5）")
	# 判定看落点所在格，不看瞄准点：瞄准 (9.5, 0.5) 但射程 3 → 落在 (3.5, 0.5) = 格 (3,0)
	var cell := StrategyGrid.landing_cell(Vector2(0.5, 0.5), Vector2(9.5, 0.5), 3.0, 10, 8)
	_ok(cell == Vector2i(3, 0), "判定格 = 落点所在格（(0.5,0.5) 朝右打 3 格 → 格 (3,0)）")
	# 打到地图外：落点先钳进地图，不会算出不存在的格
	var clipped := StrategyGrid.landing_cell(Vector2(0.5, 0.5), Vector2(-10.0, 0.5), 3.0, 10, 8)
	_ok(clipped == Vector2i(0, 0), "落点越出地图时钳到边上（→ 格 (0,0)）")


## ③ 标签 → 模板
func _t_tags() -> void:
	_ok(StrategyLevelForge.tag_at(_map, Vector2i(0, 4)) == "open", "默认地形是 open")
	_ok(StrategyLevelForge.tag_at(_map, Vector2i(3, 2)) == "dock", "dock 区左上是 dock")
	_ok(StrategyLevelForge.tag_at(_map, Vector2i(4, 3)) == "dock", "dock 区右下仍是 dock（右/下开区间）")
	_ok(StrategyLevelForge.tag_at(_map, Vector2i(5, 3)) == "open", "dock 区右边一格外回 open")
	_ok(StrategyLevelForge.tag_at(_map, Vector2i(7, 5)) == "yard", "yard 区单独一格是 yard")
	_ok(StrategyLevelForge.template_path(_map, "dock") == "data/strategy/templates/dock.json",
		"标签 dock → 码头模板")
	_ok(StrategyLevelForge.template_path(_map, "unknown") == "data/strategy/templates/open.json",
		"没配模板的标签回落默认标签的模板")

	# 后写的区间盖住前面的：同一格先 open 再 dock，取 dock
	var layered := {
		"default_tag": "open",
		"zones": [
			{"tag": "open", "rect": [0, 0, 4, 4]},
			{"tag": "dock", "rect": [1, 1, 2, 2]},
		],
	}
	_ok(StrategyLevelForge.tag_at(layered, Vector2i(2, 2)) == "dock", "后写的区间覆盖前面的")
	_ok(StrategyLevelForge.tag_at(layered, Vector2i(0, 0)) == "open", "区间外仍按前一条")


## ④ 首次访问生成：一格一文件、已有不重写
func _t_forge() -> void:
	var path := StrategyLevelForge.level_path(TEST_CELL)
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))

	var first := StrategyLevelForge.ensure_level(_map, TEST_CELL)
	_ok(bool(first["ok"]) and bool(first["created"]), "首次访问：生成成功且标记 created")
	_ok(FileAccess.file_exists(path), "产物落盘（%s）" % path)
	_ok(String(first["tag"]) == "open", "地图外的格用默认标签 open")

	var doc = JSON.parse_string(FileAccess.open(path, FileAccess.READ).get_as_text())
	_ok(doc is Dictionary, "生成的关卡是合法 JSON 对象")
	_ok(String(doc.get("id", "")) == "strategy_997_997", "关卡 id 由格坐标派生")
	_ok(String(doc.get("map", "")) == "shipyard", "模板字段原样保留（map = 模板里的 shipyard）")
	var strat: Dictionary = doc.get("_strategy", {})
	var recorded: Array = strat.get("cell", [])
	_ok(strat.has("generated_at") and recorded.size() == 2
			and int(recorded[0]) == TEST_CELL.x and int(recorded[1]) == TEST_CELL.y,
		"_strategy 记录了格坐标与生成时间")
	_ok(StrategyLevelForge.existing_cells().has(TEST_CELL), "existing_cells() 扫得到刚生成的那一格")

	# 已有文件不重写：手动加一个标记，再 ensure 一次，标记必须还在
	var kept: Dictionary = doc.duplicate(true)
	kept["_marker"] = "kept"
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(JSON.stringify(kept, "\t", false) + "\n")
	f.close()
	var second := StrategyLevelForge.ensure_level(_map, TEST_CELL)
	_ok(bool(second["ok"]) and not bool(second["created"]), "同格再访问：复用，不标记 created")
	var again = JSON.parse_string(FileAccess.open(path, FileAccess.READ).get_as_text())
	_ok(again is Dictionary and String(again.get("_marker", "")) == "kept",
		"已有文件没有被重写（人工标记仍在）")

	# 没配模板：明确失败，不写半份文件
	var empty_map := {"default_tag": "open", "templates": {}}
	var bad := StrategyLevelForge.ensure_level(empty_map, Vector2i(998, 998))
	_ok(not bool(bad["ok"]) and not String(bad["error"]).is_empty(), "没有模板 → 报错且不生成")


## ⑤ 生成的关卡能被关卡加载器读出、内容清单干净
func _t_generated_level_loads() -> void:
	var path := StrategyLevelForge.level_path(TEST_CELL)
	ContentResolver.set_level_file(path)
	var lv: Dictionary = LevelLoader.level_def(&"strategy_997_997")
	_ok(String(lv.get("id", "")) == "strategy_997_997", "LevelLoader 读到了生成出来的关卡")
	_ok(String(lv.get("map", "")) == "shipyard", "地图引用正确")
	_ok(ContentResolver.level_file() == path, "ContentResolver 记住的就是这一份文件")

	var manifest := ContentManifest.build(&"strategy_997_997")
	_ok(ContentManifest.is_clean(manifest), "生成关卡的内容清单干净（无缺文件 / 无断引用）")

	ContentResolver.set_level_file("")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	_ok(not FileAccess.file_exists(path), "清理单测产物")


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
