extends Node2D

## 【测试工装 · 不属于引擎】"重置战役进度"冒烟。
##
## 重置 = 删光 `user://strategy/levels/` 里的**副本**（会变化的战役存档），模板不受影响。
## 这个测试会动真实的用户目录，所以先备份现有副本、测完原样写回，绝不吞玩家的战役进度。
##
## 用法：godot --headless --path . res://tools/smoke/campaign_reset.tscn
## 退出码：0 = 全部成立；1 = 有断言失败。

const StrategyMap = preload("res://game/scenes/strategy_map.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")

const TEMPLATE := "res://game/data/strategy/templates/dock.json"

var _fail := 0
var _backup: Dictionary = {}


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(StrategyLevelForge.OUT_DIR))
	_backup = _read_dir()
	print("[smoke] 重置冒烟 · 现有副本 %d 份（测完原样写回）" % _backup.size())

	_write("99_98.json", "{}")
	_write("99_99.json", "{}")
	# 非 json 的杂项不该被删（重置只认关卡副本）
	_write("keep_me.txt", "keep")

	# 假的位置：重置后应回到"没存过"（Vector2.INF）
	StrategyMap._saved_pos = Vector2(3, 4)
	var existing := 0
	for name in _backup.keys():
		if String(name).ends_with(".json"):
			existing += 1
	var n := StrategyMap.reset_campaign()

	_check(n == existing + 2, "删掉了全部 %d 个副本（原有 %d + 新造 2）" % [existing + 2, existing])
	_check(not FileAccess.file_exists(StrategyLevelForge.level_path(Vector2i(99, 98))),
		"副本 99_98 已删除")
	_check(not FileAccess.file_exists(StrategyLevelForge.level_path(Vector2i(99, 99))),
		"副本 99_99 已删除")
	_check(FileAccess.file_exists(StrategyLevelForge.OUT_DIR.path_join("keep_me.txt")),
		"非 json 文件不会被误删")
	_check(FileAccess.file_exists(TEMPLATE), "模板文件不受影响")
	_check(not StrategyMap._saved_pos.is_finite(), "战略图出生位置被重置")

	DirAccess.remove_absolute(ProjectSettings.globalize_path(
		StrategyLevelForge.OUT_DIR.path_join("keep_me.txt")))
	_restore()

	print("[smoke] 失败 %d" % _fail)
	await get_tree().process_frame
	get_tree().quit(_fail)


func _read_dir() -> Dictionary:
	var out := {}
	var d := DirAccess.open(StrategyLevelForge.OUT_DIR)
	if d == null:
		return out
	d.list_dir_begin()
	var name := d.get_next()
	while not name.is_empty():
		if not d.current_is_dir():
			var f := FileAccess.open(StrategyLevelForge.OUT_DIR.path_join(name), FileAccess.READ)
			if f != null:
				out[name] = f.get_as_text()
				f.close()
		name = d.get_next()
	d.list_dir_end()
	return out


func _restore() -> void:
	for name in _backup.keys():
		_write(String(name), String(_backup[name]))


func _write(name: String, text: String) -> void:
	var f := FileAccess.open(StrategyLevelForge.OUT_DIR.path_join(name), FileAccess.WRITE)
	if f == null:
		_check(false, "写不了 %s" % name)
		return
	f.store_string(text)
	f.close()


func _check(cond: bool, what: String) -> void:
	if cond:
		print("[smoke] PASS  %s" % what)
	else:
		_fail += 1
		print("[smoke] FAIL  %s" % what)
