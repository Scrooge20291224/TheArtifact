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
const StrategyMapDef = preload("res://engine/strategy/map_def.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const LevelLoader = preload("res://game/prefabs/level_loader.gd")
const ArenaSpace = preload("res://engine/sim/world/arena_space.gd")
const StrikePlan = preload("res://engine/strategy/strike_plan.gd")
const LevelPhase = preload("res://engine/view/level_phase.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const Travel = preload("res://engine/strategy/travel.gd")
const CampaignSave = preload("res://engine/strategy/campaign_save.gd")
const NatureMaterials = preload("res://game/prefabs/nature_materials.gd")

const MAP_PATH := "data/strategy/map.json"
## 单测专用格：远离 10×8 的地图，不会和玩家真用到的产物撞名。
const TEST_CELL := Vector2i(997, 997)

var _pass := 0
var _fail := 0
var _map: StrategyMapDef = null


func _ready() -> void:
	print("[test] 战略地图 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_map = StrategyMapDef.new()
	if not _map.read(MAP_PATH):
		push_error("[test] %s" % _map.error)
		await get_tree().process_frame
		get_tree().quit(99)
		return

	_t_coords()
	_t_range()
	_t_tags()
	_t_forge()
	_t_generated_level_loads()
	_t_space()
	_t_travel()
	_t_campaign_avatar()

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


## ③ 标签 → 模板（地图定义对象 `StrategyMapDef`：读 / 校验 / 取地形只有这一处）
func _t_tags() -> void:
	_ok(_map.cols == 10 and _map.rows == 8, "map.json 读出 10×8（校验通过）")
	_ok(_map.tag_at(Vector2i(0, 4)) == "open", "默认地形是 open")
	_ok(_map.tag_at(Vector2i(3, 2)) == "dock", "dock 区左上是 dock")
	_ok(_map.tag_at(Vector2i(4, 3)) == "dock", "dock 区右下仍是 dock（右/下开区间）")
	_ok(_map.tag_at(Vector2i(5, 3)) == "open", "dock 区右边一格外回 open")
	_ok(_map.tag_at(Vector2i(7, 5)) == "yard", "yard 区单独一格是 yard")
	_ok(_map.template_path("dock") == "data/strategy/templates/dock.json",
		"标签 dock → 码头模板")
	_ok(_map.template_path("unknown") == "data/strategy/templates/open.json",
		"没配模板的标签回落默认标签的模板")
	_ok(_map.tag_label("dock") == "码头", "标签有中文名就显示中文名")
	_ok(_map.tag_label("nope") == "nope", "没配中文名就显示标签本身")
	_ok(_map.cell_count() == _map.cols * _map.rows, "格数 = 列 × 行")

	# 校验：缺 cols/rows 的图**不可用**（以前是静默退化成 1×1 空图继续跑）
	var broken := StrategyMapDef.new()
	broken.parse({"templates": {"open": "x.json"}})
	_ok(not broken.ok and not broken.error.is_empty(), "缺 cols/rows → 判定不可用并报错")
	# 默认地形没配模板也不行：那种图每一格都要等玩家站上去才报错
	var no_tpl := StrategyMapDef.new()
	no_tpl.parse({"cols": 4, "rows": 4, "default_tag": "open"})
	_ok(not no_tpl.ok and no_tpl.error.contains("模板"), "默认地形没模板 → 判定不可用")

	# 后写的区间盖住前面的：同一格先 open 再 dock，取 dock
	var layered := StrategyMapDef.new()
	layered.parse({
		"default_tag": "open",
		"zones": [
			{"tag": "open", "rect": [0, 0, 4, 4]},
			{"tag": "dock", "rect": [1, 1, 2, 2]},
		],
	})
	_ok(layered.tag_at(Vector2i(2, 2)) == "dock", "后写的区间覆盖前面的")
	_ok(layered.tag_at(Vector2i(0, 0)) == "open", "区间外仍按前一条")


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
	var empty_map := StrategyMapDef.new()
	empty_map.parse({"default_tag": "open", "templates": {}})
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


## ⑥ 场地尺度只有一个真源：三处常量 + 内容层地图的边界墙必须对得上
## （以前 ±1500 / 3000 px 各写一份，`level_loader` 还按"含边界墙厚度的外接矩形"算场地，
##   于是空投落点内缩 70 px 之后反而压进墙里 10 px——巨型载具落下就卡住。）
func _t_space() -> void:
	var b: Rect2 = ArenaSpace.BOUNDS
	_ok(is_equal_approx(b.size.x, ArenaSpace.CELL) and is_equal_approx(b.size.x, b.size.y),
		"场地是正方形，边长 = 一格（%.0f px）" % b.size.x)
	_ok(StrikePlan.ARENA_BOUNDS == b, "巡航导弹的场地 = arena_space.BOUNDS")
	_ok(LevelPhase.DEFAULT_BOUNDS == b, "关前阶段导演的兜底场地同上")
	_ok(is_equal_approx(PlayerFleet.PX_PER_CELL, ArenaSpace.CELL), "px/格换算用同一个边长")
	var maps = JSON.parse_string(ContentResolver.read_text("data/world/maps.json"))
	for m in (maps as Dictionary).get("maps", []):
		var regions: Array = (m as Dictionary).get("regions", [])
		var boundaries: Array = []
		for r in regions:
			if r is Dictionary and NatureMaterials.is_boundary(
					StringName(String((r as Dictionary).get("material", "")))):
				boundaries.append(r)
		var inner: Rect2 = ArenaSpace.inner_bounds(regions, boundaries)
		_ok(inner == b, "地图 %s 的边界墙内沿 = 标准场地 %s"
			% [String((m as Dictionary).get("id", "")), str(b)])
	# 没有边界墙条目时退回外接矩形（老存档 / 自定义地图的兜底，与被重构前的行为一致）
	var bare := [{"material": "ground", "rect": [-100, -100, 200, 200]}]
	_ok(ArenaSpace.inner_bounds(bare, []) == Rect2(-100, -100, 200, 200),
		"没有边界墙条目时不内收（退回外接矩形）")
	_ok(is_equal_approx(ArenaSpace.world_to_cells(ArenaSpace.CELL), 1.0), "一格 = CELL px")


## ⑤ 走一步（`engine/strategy/travel.gd`，DESIGN §26.2）：位置 / 燃料 / 存档点收在一处。
## 口径：燃料按轨迹长度扣、油不够整步不动、只有跨格才落盘。
## 燃料闸依赖舰队（`fleet_fuel_per_cell` 是整队之和），本单测不造舰队：
## 舰队为空时只锁几何与存档点口径，并打一行说明（不假绿）。
func _t_travel() -> void:
	var cols := 10
	var rows := 8
	var start := Vector2(2.5, 3.5)  # 格 (2,3) 的中心
	var out: Dictionary = Travel.step(start, Vector2(1, 0), 1.0, 0.25, cols, rows)
	_ok(bool(out["ok"]) and (out["pos"] as Vector2).x > start.x,
		"走一步：位置前进（%s → %s）" % [str(start), str(out["pos"])])
	_ok(absf(float(out["moved"]) - 0.25) < 1e-4,
		"走一步：moved = 0.25 格（实际 %.4f）" % float(out["moved"]))
	_ok(not bool(out["crossed"]), "走一步：没跨格 → crossed=false（不落盘）")
	# 斜走按实际路程算（归一化），不是按轴分量的最大值
	var diag: Dictionary = Travel.step(start, Vector2(1, 1), 1.0, 0.1, cols, rows)
	_ok(absf(float(diag["moved"]) - 0.1) < 1e-4,
		"斜走：moved 按实际路程 0.1（实际 %.4f）" % float(diag["moved"]))
	# 跨格：从格心走 0.6 格 → 落在 (3,3)
	var cross: Dictionary = Travel.step(start, Vector2(1, 0), 1.0, 0.6, cols, rows)
	_ok(bool(cross["crossed"]) and StrategyGrid.cell_of(cross["pos"]) == Vector2i(3, 3),
		"跨格：格 (2,3) → (3,3)，crossed=true")
	# 边界：从最右格往外走，位置被 clamp 在地图矩形内（0..cols），不会飞出去
	var edge_pos := Vector2(float(cols) - 0.5, 1.5)
	var edge: Dictionary = Travel.step(edge_pos, Vector2(1, 0), 1.0, 5.0, cols, rows)
	var ep: Vector2 = edge["pos"]
	_ok(ep.x <= float(cols) + 1e-4 and ep.x >= 0.0 and StrategyGrid.clamp_pos(ep, cols, rows) == ep,
		"边界：最右格往外走被截在地图矩形边（%s）" % str(ep))
	# 燃料闸：舰队非空时才有效
	var rate := Travel.fuel_per_cell()
	if rate > 0.0:
		var keep := Travel.fuel_left()
		PlayerFleet.add_resource(&"fuel", -keep, false)  # 桶清空
		var broke: Dictionary = Travel.step(start, Vector2(1, 0), 1.0, 0.25, cols, rows)
		_ok(not bool(broke["ok"]) and (broke["pos"] as Vector2) == start,
			"油不够：整步不动、位置原样、reason 说明去处")
		_ok(float(broke["burnt"]) == 0.0 and is_equal_approx(Travel.fuel_left(), 0.0),
			"油不够：一滴油都不扣")
		PlayerFleet.add_resource(&"fuel", keep, false)  # 还回去
		# 油够：扣掉 rate × 路程
		var before := Travel.fuel_left()
		var run: Dictionary = Travel.step(start, Vector2(1, 0), 1.0, 0.25, cols, rows)
		_ok(absf(float(run["burnt"]) - rate * 0.25) < 1e-4
			and absf(Travel.fuel_left() - (before - rate * 0.25)) < 1e-4,
			"油够：扣 %.4f（= 每格 %.4f × 0.25 格）" % [float(run["burnt"]), rate])
	else:
		print("[test] SKIP  燃料闸（舰队为空，fleet_fuel_per_cell = 0）")


## ⑥ 战役存档（`engine/strategy/campaign_save.gd`，DESIGN §25.12）：站位读写要能原样回到原处。
## 只测 avatar 这一个面：`clear()` 会连格副本和舰队一起删，单测里调它就是拿真存档做实验，
## 所以留一个"读不到 → INF"的兜底断言，不碰 `clear()`。
## 写盘前后把真实 avatar 内容备份/还原，跑完不改变玩家存档。
func _t_campaign_avatar() -> void:
	var path := CampaignSave.AVATAR_PATH
	var backup := ""
	var had := FileAccess.file_exists(path)
	if had:
		var f := FileAccess.open(path, FileAccess.READ)
		if f != null:
			backup = f.get_as_text()
			f.close()
	var p := Vector2(3.5, 4.25)
	_ok(CampaignSave.write_avatar(p), "写站位成功")
	var got := CampaignSave.read_avatar()
	_ok(got.is_finite() and got.distance_to(p) < 1e-4,
		"读回来还是原处（%s → %s）" % [str(p), str(got)])
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	_ok(CampaignSave.read_avatar() == Vector2.INF, "没存过 → Vector2.INF（当没存过）")
	# 结构不对的档也不许把地图算废（用合法 JSON、坏结构，避免 parse 噪音）
	var bad := FileAccess.open(path, FileAccess.WRITE)
	if bad != null:
		bad.store_string("{\"schema\": 1, \"pos\": \"x\"}")
		bad.close()
	_ok(CampaignSave.read_avatar() == Vector2.INF, "存档结构不对 → Vector2.INF（不返回 NaN）")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	if had:
		var back := FileAccess.open(path, FileAccess.WRITE)
		if back != null:
			back.store_string(backup)
			back.close()


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
