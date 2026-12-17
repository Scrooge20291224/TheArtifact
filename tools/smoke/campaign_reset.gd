extends Node2D

## 【测试工装 · 不属于引擎】"重置战役进度"冒烟。
##
## 重置 = 删光 `user://strategy/levels/` 里的**副本**（会变化的战役存档），模板不受影响。
## 这个测试会动真实的用户目录，所以先备份现有副本、测完原样写回，绝不吞玩家的战役进度。
##
## 用法：godot --headless --path . res://tools/smoke/campaign_reset.tscn
## 退出码：0 = 全部成立；1 = 有断言失败。

const StrategyMap = preload("res://game/scenes/strategy_map.gd")
const CampaignSave = preload("res://engine/strategy/campaign_save.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
## 旧档 `fleet.json`（只读迁移用）：重置时要连它一起删，否则账本一空就被迁移"复活"。
const LEGACY_FLEET := "user://strategy/fleet.json"
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")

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
	# 位置是落盘的战役进度（`user://strategy/avatar.json`）：重置必须连它一起清，
	# 否则"格全清了、人还站在老地方"。真文件先备份，测完原样写回。
	var avatar_backup := _read_text(CampaignSave.AVATAR_PATH)
	StrategyMap._remember(Vector2(2.5, 7.5))
	_check(FileAccess.file_exists(CampaignSave.AVATAR_PATH), "位置写盘（avatar.json 已生成）")
	# 旧档 `fleet.json` 只是迁移来源：先放一份进去，重置后必须**不再存在**
	# （否则账本一清空，下次开局又把它迁移回来，等于船没清掉）
	var fleet_backup := _read_text(LEGACY_FLEET)
	var wf := FileAccess.open(LEGACY_FLEET, FileAccess.WRITE)
	wf.store_string('{"schema":1,"ships":[{"kind":"npc","npc":"hunter_mbt"}]}')
	wf.close()
	# 舰队账本（§26）是同一份进度的另一个面，重置必须一起清
	var ledger_backup := _read_text(PlayerFleet.PATH)
	PlayerFleet.clear()
	PlayerFleet.import_ship({"kind": "npc", "npc": "hunter_mbt", "cell": [98, 98],
		"modules": [{"def": "t", "pos": [0, 0], "rot": 0, "area": 100.0, "mass": 10.0,
			"thrust": 1000.0, "grip": 100.0, "fallback": 0.0, "grip_scale": 1.0,
			"passable": false, "alive": true}]})
	PlayerFleet.add_resource(&"materials", 55.0)
	_check(PlayerFleet.count() == 1, "账本里先有一台载具（重置前）")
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
	_check(not FileAccess.file_exists(CampaignSave.AVATAR_PATH),
		"落盘的位置（avatar.json）随重置一起清掉")
	_check(not FileAccess.file_exists(LEGACY_FLEET),
		"旧档 fleet.json 随重置一起删掉（不会再被迁移复活）")
	PlayerFleet.reload()
	_check(PlayerFleet.count() == 0, "舰队账本（player_fleet.json）随战役进度一起清空")
	_check(is_zero_approx(float(PlayerFleet.resources().get("materials", -1.0))),
		"账本里的资源桶一起归零")
	# 位置文件同样是玩家存档：测完把原来那份写回去
	if avatar_backup.is_empty():
		if FileAccess.file_exists(CampaignSave.AVATAR_PATH):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(CampaignSave.AVATAR_PATH))
	else:
		var af := FileAccess.open(CampaignSave.AVATAR_PATH, FileAccess.WRITE)
		af.store_string(avatar_backup)
		af.close()
	# 旧档文件测完把玩家原来那份写回去
	if fleet_backup.is_empty():
		if FileAccess.file_exists(LEGACY_FLEET):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(LEGACY_FLEET))
	else:
		var rf := FileAccess.open(LEGACY_FLEET, FileAccess.WRITE)
		rf.store_string(fleet_backup)
		rf.close()
	# 账本同样是玩家存档
	if ledger_backup.is_empty():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PlayerFleet.PATH))
	else:
		var lf := FileAccess.open(PlayerFleet.PATH, FileAccess.WRITE)
		lf.store_string(ledger_backup)
		lf.close()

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


func _read_text(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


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
