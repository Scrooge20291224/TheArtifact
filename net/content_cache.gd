extends RefCounted

## 内容缓存（NETPLAY 第 4 步）：`user://cache/<服务器内容指纹>/`。
##
## 三条约束：
##   * **不在加载路径上**：这里只负责写盘，挂到 ContentResolver 是会话层的事
##     （`ContentResolver.set_session_root(缓存目录)`，且只挂本次会话）。
##   * **能原样再发出去**：目录里存的是完整的一份内容（本机本来就一样的文件直接拷过来），
##     加 `manifest.json` 说明"这是哪份内容"——第 5 步客户端拿它开服时不再问原房主。
##   * **断点续传**：分块写到指定 offset，不重写整个文件；半截文件留在盘上，
##     下次连同一个服务器（指纹相同）就从半截处接着要。

const ROOT := "user://cache"
const MANIFEST := "manifest.json"

const ContentResolver = preload("res://content/content_resolver.gd")


## 一份内容一个目录，目录名 = 指纹。换内容 = 换目录，互不污染。
static func dir_for(fingerprint: String) -> String:
	return ROOT.path_join(fingerprint)


## 文件字节数（-1 = 不存在）。
static func file_size(path: String) -> int:
	if not FileAccess.file_exists(path):
		return -1
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var n := f.get_length()
	f.close()
	return n


## 从 offset 写一段。文件不存在才新建；已存在一律用 READ_WRITE（**不截断**）——
## `WRITE_READ` 会先截断，续传时前一段会被清零，体积还对得上，坏得很隐蔽。
static func write_at(path: String, offset: int, data: PackedByteArray) -> bool:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var mode := FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE
	var f := FileAccess.open(path, mode)
	if f == null:
		push_error("[cache] 打不开 %s（%s）" % [path, error_string(FileAccess.get_open_error())])
		return false
	f.seek(offset)
	f.store_buffer(data)
	f.close()
	return true


## 删掉一个坏/旧的缓存文件（大小对不上时从头来）。
static func discard(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


## 本机内容和服务器一样（大小相同）时，直接把本机那份拷进缓存，不占带宽。
static func copy_local(rel: String, dst: String) -> bool:
	var bytes := ContentResolver.read_bytes(rel)
	if bytes.is_empty():
		return false
	DirAccess.make_dir_recursive_absolute(dst.get_base_dir())
	var f := FileAccess.open(dst, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(bytes)
	f.close()
	return true


## 写完一份内容才写 manifest：它既是"缓存可用"的标记，也是第 5 步开服的依据。
static func write_manifest(dir: String, fingerprint: String, entries: Array) -> bool:
	DirAccess.make_dir_recursive_absolute(dir)
	var doc := {
		"fingerprint": fingerprint,
		"created": Time.get_datetime_string_from_system(),
		"entries": entries,
	}
	var f := FileAccess.open(dir.path_join(MANIFEST), FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify(doc, "\t"))
	f.close()
	return true


static func read_manifest(dir: String) -> Dictionary:
	var f := FileAccess.open(dir.path_join(MANIFEST), FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text)
	return parsed if parsed is Dictionary else {}


## 这份缓存是不是齐的：manifest 在，且每个条目的实际大小都对得上。
static func is_complete(dir: String) -> bool:
	var doc := read_manifest(dir)
	if doc.is_empty():
		return false
	for e in doc.get("entries", []):
		if file_size(dir.path_join(String(e["name"]))) != int(e["size"]):
			return false
	return true
