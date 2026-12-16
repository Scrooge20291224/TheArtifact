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
## 位置是落盘的战役进度（`user://strategy/avatar.json`）：④ 会故意把人挪走，
## 所以先把玩家那份备份下来、测完原样写回。
const StrategyMapScript = preload("res://game/scenes/strategy_map.gd")

const MAP_PATH := "data/strategy/map.json"

var _fail := 0
var _avatar_backup := ""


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

	# 备份必须在**实例化之前**：地图一 `_ready` 就会把位置写回盘上。
	_avatar_backup = _read_text(StrategyMapScript.AVATAR_PATH)
	# 打开前先按同一套口径算出"会站在哪一格"（读盘位置 → 钳制 → floor），
	# 并把那份副本的 mtime 记下来。**不能用"5 秒内写过就算刚写"**：别的工装
	# （campaign_reset 还原存档）会把文件重写一遍、把 mtime 刷新成现在，
	# 于是连跑两个工装时这条会假红。比 mtime 才是"有没有被这次打开重写"的直接证据。
	var start_pos := _expected_start(map, cols, rows)
	var start_cell := StrategyGrid.cell_of(start_pos)
	var start_path := StrategyLevelForge.level_path(start_cell)
	var start_mtime := _mtime(start_path)
	var smap = StrategyMapScene.instantiate()
	add_child(smap)
	await get_tree().process_frame

	# ① 打开战略图：起点格（含"出生格"）不得被生成
	# "已生成"只跟磁盘对齐：存过就登记，没存就不登记——打开地图本身不写任何文件。
	var start_exists := FileAccess.file_exists(start_path)
	_check(smap.get("_generated").has(start_cell) == start_exists,
		"起点格 %d,%d 的已生成标记与磁盘一致（文件存在=%s）"
		% [start_cell.x, start_cell.y, str(start_exists)])
	_check(_mtime(start_path) == start_mtime, "打开战略图没有新写/重写起点格的副本")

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

	# ④ 位置落盘：战术关的状态存了、人却每次回到起点，等于打下来的地还得重新走过去。
	# 走真链路——跨格的那一下（`_enter_cell` → `_remember`）就是存档点。
	var spot := Vector2(float(fresh.x) + 0.25, float(fresh.y) + 0.75)
	smap.set("_pos", spot)
	smap.call("_enter_cell", fresh)
	var on_disk := _read_pos()
	_check(on_disk.distance_to(spot) < 0.001,
		"跨格时把位置写进 avatar.json（%s → %s）" % [str(spot), str(on_disk)])
	# 等价于"关掉游戏再打开"：内存那份清空，新开一张图必须还站在刚才那儿
	StrategyMapScript._saved_pos = Vector2.INF
	var smap2 = StrategyMapScene.instantiate()
	add_child(smap2)
	await get_tree().process_frame
	var p2: Vector2 = smap2.get("_pos")
	_check(p2.distance_to(spot) < 0.001,
		"重开之后再进战略图，人还在 %s（不是回起点）" % str(p2.round()))
	smap2.queue_free()

	_restore_avatar()
	_finish()


func _read_pos() -> Vector2:
	var text := _read_text(StrategyMapScript.AVATAR_PATH)
	var doc = JSON.parse_string(text) if not text.is_empty() else null
	if not (doc is Dictionary):
		return Vector2.INF
	var p = (doc as Dictionary).get("pos", [])
	if not (p is Array) or (p as Array).size() < 2:
		return Vector2.INF
	return Vector2(float(p[0]), float(p[1]))


func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


## 把玩家原来那份位置写回去（测前没有就删掉，别留一份"测试留下的"存档）。
func _restore_avatar() -> void:
	if _avatar_backup.is_empty():
		if FileAccess.file_exists(StrategyMapScript.AVATAR_PATH):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(StrategyMapScript.AVATAR_PATH))
		return
	var f := FileAccess.open(StrategyMapScript.AVATAR_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(_avatar_backup)
		f.close()


## 打开战略图时会站在哪一格：顺序与 `strategy_map._ready` 完全一致
## （盘上的位置 → 出生点 → 钳进地图 → floor）。这里只需要"格"，不需要精确坐标。
func _expected_start(map: Dictionary, cols: int, rows: int) -> Vector2:
	var p := _read_pos()
	if not p.is_finite():
		var start: Array = map.get("player_start", [0.5, 0.5])
		p = Vector2(float(start[0]), float(start[1]))
	return StrategyGrid.clamp_pos(p, cols, rows)


func _mtime(path: String) -> int:
	return FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else -1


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
