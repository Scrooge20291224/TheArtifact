extends RefCounted

## 客户端自带载具的**临时缓存**（2026-12-28）。
##
## 定稿口径：客户端把载具（build 全文 + 引用到的锻造件定义）上传给房主，
## **房主放行了才落盘**——落盘位置是内容目录下的 `temporary` 子目录：
##
##   <内容根>/data/builds/temporary/<token>_<车名>.json
##   <内容根>/data/forged/temporary/<token>_<零件名>.json
##
## 放在子目录是刻意的：内容扫描（ContentResolver.list_files / ModuleDefs 的
## 锻造件扫描）都只看**直接子文件**，temporary 里的东西不会混进任何 id 解析，
## 纯粹是给人看、给房主留档的。每次游戏启动把整个 temporary 清空一遍
## （批准生成的车当场已烘进内存，缓存清掉不影响本局）。

const ContentCache = preload("res://engine/net/content/content_cache.gd")

const BUILD_TEMP := "data/builds/temporary"
const FORGED_TEMP := "data/forged/temporary"


## 启动清空：删掉两个 temporary 目录里的一切，返回删掉的文件数。
## 目录不存在/根不可写都算"没东西可清"，不报错。
static func clear_all() -> int:
	var n := 0
	n += _clear_dir(ContentCache.root().path_join(BUILD_TEMP))
	n += _clear_dir(ContentCache.root().path_join(FORGED_TEMP))
	if n > 0:
		print("[join] 已清空临时缓存：%d 个文件" % n)
	return n


## 放行落盘：build 存一份，锻造件逐个存。名字带上 token（每份请求一个）
## 避免两个客户端上传同名的车/零件互相覆盖。
## "" = 成功，否则是给人看的原因。失败不影响游戏——车已经在内存里烘出来了。
static func save_approved(token: String, vehicle_name: String,
		build: Variant, forged: Dictionary) -> String:
	var errs := PackedStringArray()
	if build is Dictionary and not (build as Dictionary).is_empty():
		var err := _write_json(BUILD_TEMP.path_join(
			"%s_%s.json" % [token, _safe(vehicle_name)]), build)
		if not err.is_empty():
			errs.append(err)
	for fname in forged:
		var err := _write_json(FORGED_TEMP.path_join(
			"%s_%s.json" % [token, _safe(String(fname))]), forged[fname])
		if not err.is_empty():
			errs.append(err)
	return "；".join(errs)


# ---------------------------------------------------------------- 内部

## 名字里的路径分隔符与非法字符一律换掉：这是别人机器上敲的字符串，
## 不能让它把文件写到 temporary 外面去（与 BuildFile.rel_path 同一套规矩）。
static func _safe(name: String) -> String:
	var n := name.strip_edges()
	if n.is_empty():
		n = "unnamed"
	for bad in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|", "..", " "]:
		n = n.replace(bad, "_")
	return n


static func _write_json(rel: String, data: Dictionary) -> String:
	var abs := ContentCache.root().path_join(rel)
	DirAccess.make_dir_recursive_absolute(abs.get_base_dir())
	var f := FileAccess.open(abs, FileAccess.WRITE)
	if f == null:
		return "%s 写不进去（%s）" % [rel, error_string(FileAccess.get_open_error())]
	f.store_string(JSON.stringify(data, "\t"))
	f.close()
	return ""


## 递归删目录里的所有文件与子目录（Godot 的 DirAccess 没有现成的递归删）。
static func _clear_dir(abs: String) -> int:
	var d := DirAccess.open(abs)
	if d == null:
		return 0
	var n := 0
	d.list_dir_begin()
	var name := d.get_next()
	while not name.is_empty():
		var path := abs.path_join(name)
		if d.current_is_dir():
			n += _clear_dir(path)
			DirAccess.remove_absolute(path)
		else:
			if DirAccess.remove_absolute(path) == OK:
				n += 1
		name = d.get_next()
	d.list_dir_end()
	return n
