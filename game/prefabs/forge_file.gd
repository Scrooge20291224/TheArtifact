extends RefCounted

## 模块统一目录（2027-01-01 用户定案）：`data/modules/<名字>.json`，**一个文件一条
## 模块定义**（DESIGN §24.4）。不再区分只读主表与玩家自定义：
##   * 出厂件：文件名 `<id 冒号换下划线>.json`（`core:bullet` → `core_bullet.json`），
##     条目自带 `"id": "core:bullet"`，随包发布；
##   * 玩家件：文件名就是玩家起的名字，保存时把 `"id": "forged:<名字>"` 写进条目；
##   * 编辑出厂件 = 写一份同名覆盖到可写内容根（外部同名优先，改完立刻生效）。
##
## 与 `build_file.gd` 同一套纪律：
##   * **读走 ContentResolver**：`data/modules/` 是内容目录，可能来自 exe 同级 / `user://content` / pck；
##   * **写走 ContentCache**：先 `.part` 再改名，半截 JSON 会被 `ModuleDefs` 当成坏件读走；
##   * **写完当场回读**：新件没进 `ModuleDefs` 就是"玩家以为造出来了，装配间却找不到"。
##
## 玩家件名字里的路径分隔符必须去掉——那是玩家自己敲的字符串，
## 不能让它把文件写到 `data/modules/` 外面去。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

const DIR := ModuleDefs.MODULES_DIR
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


## id → 统一目录里的文件（相对内容根）。出厂件 id 自带冒号，文件名把冒号换下划线；
## 玩家件文件名就是名字本身。
static func rel_path_of_id(id: StringName) -> String:
	var s := String(id)
	if s.begins_with(ModuleDefs.FORGED_PREFIX):
		return rel_path(s.trim_prefix(ModuleDefs.FORGED_PREFIX))
	return DIR.path_join("%s.json" % s.replace(":", "_"))


## 名字 → 真实可写的绝对路径（与内容落盘目录同一棵树）。
static func abs_path(name: String) -> String:
	return ContentCache.root().path_join(rel_path(name))


static func abs_path_of_rel(rel: String) -> String:
	return ContentCache.root().path_join(rel)


static func exists(name: String) -> bool:
	return ContentResolver.exists(rel_path(name))


## 从统一目录读一条模块的完整落盘 JSON（编辑/联机同步用）。支持两种写法：
## 整条一个条目，或包一层 `{"modules": [ … ]}`（取第一条）。读不到 / 不是合法
## JSON 对象返回 {}，调用方给玩家一句看得懂的话。
static func _read_doc(rel: String) -> Dictionary:
	var text := ContentResolver.read_text(rel)
	if text.is_empty():
		return {}
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {}
	if parsed.has("modules") and parsed["modules"] is Array \
			and not (parsed["modules"] as Array).is_empty():
		parsed = (parsed["modules"] as Array)[0]
	return parsed if parsed is Dictionary else {}


static func load_entry(name: String) -> Dictionary:
	return _read_doc(rel_path(name))


static func load_by_id(id: StringName) -> Dictionary:
	return _read_doc(rel_path_of_id(id))


## 落盘（含 `.part` 半截保护）。`entry` 的 `id` 键以传入的为准——统一目录里
## id 一律写在条目里，`ModuleDefs` 只认条目。返回 "" = 成功，否则是给人看的原因。
static func _write_rel(rel: String, entry: Dictionary) -> String:
	var abs := abs_path_of_rel(rel)
	DirAccess.make_dir_recursive_absolute(abs.get_base_dir())
	var part := ContentCache.part_of(abs)
	var f := FileAccess.open(part, FileAccess.WRITE)
	if f == null:
		return "写不进去 %s（%s）" % [abs, error_string(FileAccess.get_open_error())]
	f.store_string(JSON.stringify(entry, "\t"))
	f.close()
	if not ContentCache.commit(part, abs):
		return "改名失败：%s → %s" % [part, abs]
	return ""


## 新件落盘：id = `forged:<名字>`，与文件名同源。
static func save(name: String, entry: Dictionary) -> String:
	var e := entry.duplicate(true)
	e["id"] = ModuleDefs.FORGED_PREFIX + file_name(name)
	return _write_rel(rel_path(name), e)


## 覆盖落盘一条**已有 id** 的模块（编辑出厂件 / 玩家件回存都走这里）。
static func save_id(id: StringName, entry: Dictionary) -> String:
	var e := entry.duplicate(true)
	e["id"] = String(id)
	return _write_rel(rel_path_of_id(id), e)


## 回读自检：写完让 `ModuleDefs` 重新扫一遍，确认这个 id **真能造出模块**。
## "" = 成功；否则说明为什么（这是玩家按下「锻造成型」后唯一值得信的一句话）。
static func _verify_id(id: StringName) -> String:
	ModuleDefs.reload()
	if not ModuleDefs.has(id):
		return "写好的文件没被识别成模块（%s），检查一下内容目录" % rel_path_of_id(id)
	if ModuleDefs.get_module(id) == null:
		return "模块 %s 造不出来：形状/端口有一项不合法" % String(id)
	return ""


static func verify(name: String) -> String:
	return _verify_id(StringName(ModuleDefs.FORGED_PREFIX + file_name(name)))


static func verify_id(id: StringName) -> String:
	return _verify_id(id)


## 删掉一条模块（锻造间界面的「删除」按钮用它）。"" = 删掉了，否则是给人看的原因。
## 只删**命中的那份文件**：玩家件/编辑覆盖在可写目录，出厂件在 pck（发行版删不掉）。
static func _discard_rel(rel: String) -> String:
	var root := ContentResolver.source_of(rel)
	if root.is_empty():
		return "没有 %s（可能本来就不在内容目录里）" % rel
	var abs := root.path_join(rel)
	if DirAccess.remove_absolute(abs) != OK:
		return "删不掉 %s（文件可能被占用，或是随包出厂件）" % abs
	return ""


static func discard(name: String) -> String:
	return _discard_rel(rel_path(name))


static func discard_id(id: StringName) -> String:
	return _discard_rel(rel_path_of_id(id))
