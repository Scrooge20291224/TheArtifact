extends RefCounted

## 战役进度（DESIGN §25.12 / §25.15 / §25.17 / §26）：**一份存档是一个整体**。
##
## 三个面必须一起存、一起清，缺一个就会变成半新半旧的存档：
##   * **格副本**：`user://strategy/levels/<x>_<y>.json` —— 生成过哪些格、每格现在长什么样；
##   * **人站在哪**：`user://strategy/avatar.json` —— 关掉游戏再打开还站在原处；
##   * **舰队**：`player_fleet.json`（账本：载具 + 资源桶；`fleet.json` 是旧档，只读迁移）。
##
## 为什么收在这里：这两件事原来写在战略图场景里（`reset_campaign()` 与两个静态读写函数），
## 于是"什么算战役进度"只能从场景代码里猜，而且"清了一半"的版本已经真出过一次
## （格清了、船还在）。场景现在只负责画面：记住内存里的位置、把位置交给这里落盘。

const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")

const AVATAR_PATH := "user://strategy/avatar.json"


## 清空整个战役进度（主菜单的"重置"）。模板不动：它们在 `game/data/` 里，是只读样板。
## 返回 `{ok, cells}`，`cells` = 删掉的格文件数（给菜单显示）。
static func clear() -> Dictionary:
	_remove(AVATAR_PATH)
	# 舰队只有一个真源（账本）；旧档 `fleet.json` 已不再被写，留着也不会被清——
	# 它只在账本为空时被 `PlayerFleet` 只读迁移一次，重置后账本是空的，迁移就会"复活"旧船。
	# 所以这里把它一起删掉。
	_remove(PlayerFleet.LEGACY_PATH)
	PlayerFleet.clear()
	return {"ok": true, "cells": StrategyLevelForge.clear_all()}


## 人在地图上站的位置（格单位，连续坐标）。没存过 / 存档被改坏 → `Vector2.INF`
## （宁可当作没存过，也不要拿一个 NaN 把整张地图算废）。
static func read_avatar() -> Vector2:
	if not FileAccess.file_exists(AVATAR_PATH):
		return Vector2.INF
	var f := FileAccess.open(AVATAR_PATH, FileAccess.READ)
	if f == null:
		return Vector2.INF
	var text := f.get_as_text()
	f.close()
	var doc = JSON.parse_string(text)
	if not (doc is Dictionary):
		push_error("[campaign] %s 不是合法 JSON 对象（当作没存过）" % AVATAR_PATH)
		return Vector2.INF
	var pos = doc.get("pos", [])
	if not (pos is Array) or (pos as Array).size() < 2:
		return Vector2.INF
	var p := Vector2(float(pos[0]), float(pos[1]))
	return p if p.is_finite() else Vector2.INF


static func write_avatar(p: Vector2) -> bool:
	if not p.is_finite():
		return false
	var dir := AVATAR_PATH.get_base_dir()
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir)):
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(AVATAR_PATH, FileAccess.WRITE)
	if f == null:
		push_error("[campaign] 写不了 %s（错误码 %d）" % [AVATAR_PATH, FileAccess.get_open_error()])
		return false
	f.store_string(JSON.stringify({
		"schema": 1,
		"pos": [p.x, p.y],
		"saved_at": Time.get_datetime_string_from_system(true),
	}, "\t", false) + "\n")
	f.close()
	return true


static func _remove(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
