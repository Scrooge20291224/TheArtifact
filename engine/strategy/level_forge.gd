class_name StrategyLevelForge
extends RefCounted

## 战略格 → 战术关（DESIGN §25.12）：每格**第一次真正进关**时按地形标签选模板，生成一份关卡 JSON。
##
## 三条约定：
##   * 产物落在 `user://strategy/levels/<x>_<y>.json`，**一格一文件**：
##     文件名只由格坐标决定，"回到老格子"不需要任何额外索引。
##   * **已有文件绝不重写**：玩家改过的、上一局生成的都原样复用。
##   * 生成出来就是 `LevelLoader` 认的那一份（`id / map / mode / npcs / hulls`），
##     只多一个 `_strategy` 小节记录来源（哪一格、什么标签、用哪个模板、什么时候生成）——
##     关卡加载器不读它，但排查"这关是从哪来的"时它是唯一的记录。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
## 地图定义（读 / 校验 / 取地形）归它；这里只负责"按地形造一份关卡副本"。
const StrategyMapDef = preload("res://engine/strategy/map_def.gd")

## 生成产物目录（相对 `user://`）。与关卡文件本身解耦：`--level` 仍可指向任意路径。
const OUT_DIR := "user://strategy/levels"


## 这一格对应的关卡文件路径（`user://` 绝对路径，可直接交给 ContentResolver）。
static func level_path(cell: Vector2i) -> String:
	return OUT_DIR.path_join("%d_%d.json" % [cell.x, cell.y])


## 已经生成过的格（扫产物目录）：`Vector2i → 文件路径`。
## 文件名就是格坐标，所以不需要额外的索引文件；地图上色与"已探索 n / N"靠它。
static func existing_cells() -> Dictionary:
	var out := {}
	var d := DirAccess.open(OUT_DIR)
	if d == null:
		return out
	d.list_dir_begin()
	var name := d.get_next()
	while not name.is_empty():
		if not d.current_is_dir() and name.ends_with(".json"):
			var parts := name.get_basename().split("_")
			if parts.size() == 2 and parts[0].is_valid_int() and parts[1].is_valid_int():
				out[Vector2i(int(parts[0]), int(parts[1]))] = OUT_DIR.path_join(name)
		name = d.get_next()
	d.list_dir_end()
	return out


## 重置战役进度：删掉**所有已生成的格**（副本文件）。
## 模板在 `game/data/strategy/templates/` 里，不在这个目录，永远不会被动到。
## 目录本身保留（下次访问还要往里写）。返回删掉的文件数。
static func clear_all() -> int:
	var d := DirAccess.open(OUT_DIR)
	if d == null:
		return 0
	var n := 0
	d.list_dir_begin()
	var name := d.get_next()
	while not name.is_empty():
		if not d.current_is_dir() and name.ends_with(".json"):
			if d.remove(name) == OK:
				n += 1
			else:
				push_warning("[strategy] 删不掉 %s" % OUT_DIR.path_join(name))
		name = d.get_next()
	d.list_dir_end()
	return n


## 确保这一格有关卡文件。
## 返回 `{ok, path, created, tag, template, error}`：
##   `created=true`  = 本次新生成（第一次进这一格）；
##   `created=false` = 文件早就有了，直接复用（**没有写盘**）。
static func ensure_level(map: StrategyMapDef, cell: Vector2i) -> Dictionary:
	var tag := map.tag_at(cell)
	var tpl := map.template_path(tag)
	var out := {
		"ok": false, "path": level_path(cell), "created": false,
		"tag": tag, "template": tpl, "error": "",
	}
	if tpl.is_empty():
		out["error"] = "标签 %s 没有配模板" % tag
		return out
	if FileAccess.file_exists(String(out["path"])):
		out["ok"] = true
		return out
	var text := ContentResolver.read_text(tpl)
	if text.is_empty():
		out["error"] = "读不到模板 %s" % tpl
		return out
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		out["error"] = "模板 %s 不是合法 JSON 对象" % tpl
		return out
	var doc: Dictionary = parsed.duplicate(true)
	doc["id"] = "strategy_%d_%d" % [cell.x, cell.y]
	doc["label"] = "%s · 格 %d,%d" % [String(doc.get("label", "战略格")), cell.x, cell.y]
	doc["_strategy"] = {
		"cell": [cell.x, cell.y],
		"tag": tag,
		"template": tpl,
		"generated_at": Time.get_datetime_string_from_system(true),
	}
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	var f := FileAccess.open(String(out["path"]), FileAccess.WRITE)
	if f == null:
		out["error"] = "写不了 %s（错误码 %d）" % [String(out["path"]), FileAccess.get_open_error()]
		return out
	f.store_string(JSON.stringify(doc, "\t", false) + "\n")
	f.close()
	out["ok"] = true
	out["created"] = true
	return out
