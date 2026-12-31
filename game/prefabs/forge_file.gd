extends RefCounted

## 锻造间产物：`data/forged/<名字>.json`（DESIGN §24.4）。**一个文件一条模块定义**。
##
## 与 `build_file.gd` 同一套纪律，只是落在另一个目录：
##   * **读走 ContentResolver**：`data/forged/` 是内容目录，可能来自 exe 同级 / `user://content` / pck；
##   * **写走 ContentCache**：先 `.part` 再改名，半截 JSON 会被 `ModuleDefs` 当成坏件读走；
##   * **写完当场回读**：新件没进 `ModuleDefs` 就是"玩家以为造出来了，装配间却找不到"。
##
## 文件名就是 id（`forged:<名字>`），所以名字里的路径分隔符必须去掉——
## 那是玩家自己敲的字符串，不能让它把文件写到 `data/forged/` 外面去。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

const DIR := "data/forged"
const DEFAULT_NAME := "新零件"


## 名字 → 相对内容根的路径。与 `ModuleDefs` 的 id 同源，去掉非法字符后为空就用默认名。
static func rel_path(name: String) -> String:
	var n := name.strip_edges()
	for bad in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", ".."]:
		n = n.replace(bad, "_")
	if n.is_empty() or n == "_":
		n = DEFAULT_NAME
	return DIR.path_join("%s.json" % n)


static func file_name(name: String) -> String:
	return rel_path(name).get_file().get_basename()


## 名字 → 真实可写的绝对路径（与内容落盘目录同一棵树）。
static func abs_path(name: String) -> String:
	return ContentCache.root().path_join(rel_path(name))


static func exists(name: String) -> bool:
	return ContentResolver.exists(rel_path(name))


## 回读一件锻造件的完整落盘 JSON（锻造间「编辑」用，2026-12-31 用户需求）。
## 读不到 / 不是合法 JSON 对象返回 {}，调用方给玩家一句看得懂的话。
static func load_entry(name: String) -> Dictionary:
	var text := ContentResolver.read_text(rel_path(name))
	if text.is_empty():
		return {}
	var parsed = JSON.parse_string(text)
	return parsed if parsed is Dictionary else {}


## 写盘："" = 成功，否则是给人看的原因。
static func save(name: String, entry: Dictionary) -> String:
	var abs := abs_path(name)
	DirAccess.make_dir_recursive_absolute(abs.get_base_dir())
	var part := ContentCache.part_of(abs)
	var f := FileAccess.open(part, FileAccess.WRITE)
	if f == null:
		return "写不进去 %s（%s）" % [part, error_string(FileAccess.get_open_error())]
	f.store_string(JSON.stringify(entry, "\t"))
	f.close()
	if not ContentCache.commit(part, abs):
		return "改名失败：%s → %s" % [part, abs]
	return ""


## 回读自检：写完让 `ModuleDefs` 重新扫一遍，确认这个 id **真能造出模块**。
## "" = 成功；否则说明为什么（这是玩家按下「锻造成型」后唯一值得信的一句话）。
static func verify(name: String) -> String:
	ModuleDefs.reload()
	var id := StringName(ModuleDefs.FORGED_PREFIX + file_name(name))
	if not ModuleDefs.has(id):
		return "写好的文件没被识别成模块（%s），检查一下内容目录" % rel_path(name)
	if ModuleDefs.get_module(id) == null:
		return "模块 %s 造不出来：形状/端口有一项不合法" % String(id)
	return ""


## 删掉一件锻造件（锻造间界面上的「删除」按钮用它）。"" = 删掉了，否则是给人看的原因。
## 只删**可写内容目录**里那份：锻造间就写在那里，玩家的零件都在那儿。
static func discard(name: String) -> String:
	var abs := abs_path(name)
	if not FileAccess.file_exists(abs):
		return "没有 %s（可能本来就不在可写内容目录里）" % rel_path(name)
	if DirAccess.remove_absolute(abs) != OK:
		return "删不掉 %s（文件可能被占用）" % abs
	return ""
