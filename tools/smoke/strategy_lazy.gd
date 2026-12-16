extends Node2D

## 【测试工装 · 不属于引擎】战略图 **lazy 生成**冒烟（DESIGN §25.12 ④）。
##
## 验证用户口径：
##   * 打开战略图、在上面走动/跨格，**一个关卡文件都不写**；
##   * 只有"真的要进这一格"（Enter / 点格打击 / 导弹抵达）那一刻才 `ensure_level` 落盘。
##
## 不污染玩家存档：只挑一格**当前还没有副本**的格来测，测完把新造的删掉。
##
## 用法：godot --headless --path . res://tools/smoke/strategy_lazy.tscn

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const StrategyGrid = preload("res://engine/strategy/grid.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
const StrategyMapScene = preload("res://game/scenes/strategy_map.tscn")

const MAP_PATH := "data/strategy/map.json"

var _fail := 0


func _ready() -> void:
	var text := ContentResolver.read_text(MAP_PATH)
	var parsed = JSON.parse_string(text) if not text.is_empty() else null
	if not (parsed is Dictionary):
		_check(false, "读不到战略地图 %s" % MAP_PATH)
		_finish()
		return
	var map: Dictionary = parsed
	var cols := maxi(int(map.get("cols", 0)), 1)
	var rows := maxi(int(map.get("rows", 0)), 1)

	# 挑一格还没有副本的：测"不生成"必须选一块干净的地方，否则玩家存档会干扰结论。
	var fresh := Vector2i(-1, -1)
	for y in rows:
		for x in cols:
			var c := Vector2i(x, y)
			if not FileAccess.file_exists(StrategyLevelForge.level_path(c)):
				fresh = c
				break
		if fresh.x >= 0:
			break
	if fresh.x < 0:
		print("[smoke] SKIP  所有格都已生成过副本，无法验证 lazy（不动玩家存档）")
		_finish()
		return

	var smap = StrategyMapScene.instantiate()
	add_child(smap)
	await get_tree().process_frame

	# ① 打开战略图：起点格（含"出生格"）不得被生成
	var start_cell: Vector2i = StrategyGrid.cell_of(smap.get("_pos"))
	var start_path := StrategyLevelForge.level_path(start_cell)
	# "已生成"只跟磁盘对齐：存过就登记，没存就不登记——打开地图本身不写任何文件。
	var start_exists := FileAccess.file_exists(start_path)
	_check(smap.get("_generated").has(start_cell) == start_exists,
		"起点格 %d,%d 的已生成标记与磁盘一致（文件存在=%s）"
		% [start_cell.x, start_cell.y, str(start_exists)])
	_check(not _created_now(start_path), "打开战略图没有新写起点格的副本")

	# ② 走过/跨到另一格：仍然不生成
	smap.call("_enter_cell", fresh)
	_check(not FileAccess.file_exists(StrategyLevelForge.level_path(fresh)),
		"路过格 %d,%d 不生成副本" % [fresh.x, fresh.y])
	_check(not smap.get("_generated").has(fresh), "路过不登记为已生成")

	# ③ 真进关那一刻才生成（进关/点格/导弹抵达走的都是这一条）
	var res: Dictionary = StrategyLevelForge.ensure_level(map, fresh)
	_check(bool(res.get("ok", false)) and bool(res.get("created", false)),
		"进关那一刻才生成副本（created=%s）" % str(res.get("created", false)))
	_check(FileAccess.file_exists(StrategyLevelForge.level_path(fresh)), "生成后副本存在")

	# 清理：只删本次新造的那一份
	DirAccess.remove_absolute(ProjectSettings.globalize_path(String(res.get("path", ""))))
	_check(not FileAccess.file_exists(StrategyLevelForge.level_path(fresh)), "清理本次新造的副本")

	_finish()


## 文件是不是"这一次刚写出来的"：按修改时间与当前时刻比（只要不是本次就不算）。
func _created_now(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	return FileAccess.get_modified_time(path) >= int(Time.get_unix_time_from_system()) - 5


func _finish() -> void:
	print("[smoke] 失败 %d" % _fail)
	await get_tree().process_frame
	get_tree().quit(_fail)


func _check(cond: bool, what: String) -> void:
	if cond:
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
