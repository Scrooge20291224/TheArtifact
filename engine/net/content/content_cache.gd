extends RefCounted

## 内容落盘（NETPLAY 第 4/5 步）：**exe 同级的 `content/`**，和"发行版外置内容"是同一棵树。
##
## 为什么不再套 `user://cache/<指纹>/`：
##   * 下载这件事本来就是"把服务器那份补到本机"，补完它**就是本机内容**；
##     再套一层缓存目录，每玩一次都得手动挂会话根，凭空多一个"这次用哪份"的选择；
##   * exe 旁边这份在所有读根里排第一（见 ContentResolver），写进去下一次启动直接生效，
##     自己开服发的也是它 —— mod 靠玩过的人传播就是靠这条。
##
## 三条纪律：
##   * **先写 `.part` 再改名**：内容目录是**读根**，半截 JSON 会被 loader 当成坏内容读走；
##     只有整份写完、大小对得上才改名成正式文件。
##   * **同名覆盖**：文件名相同就是"同一份内容"，不再按指纹分目录。
##   * **本机有同尺寸的就不当回事**：既不下载也不复制，内容目录只装"本机原来没有的那几份"。

const DIR_NAME := "content"
## 引擎目录不可写时（开发期用 godot.exe 跑，通常装在 Program Files）退到这里；它本来就是读根。
const FALLBACK := "user://content"
## 半截文件后缀。内容目录里只有它代表"还没写完"，读根不会认这个名字。
const PART := ".part"

const ContentResolver = preload("res://game/framework/content_resolver.gd")

static var _root := ""


## 内容落盘目录：优先 **exe 同级** `content/`（发行版就是游戏目录），
## 引擎目录不可写才退到 `user://content`。
## 编辑器 / 源码运行没有"发行目录"：那时 exe 是引擎本身，往里写内容会污染别的工程，
## 所以直接落到 `user://content`（同样是本机内容目录，同样在优先读根里）。
static func root() -> String:
	if not _root.is_empty():
		return _root
	var exe := OS.get_executable_path()
	var dir := ""
	if not exe.is_empty() and not OS.has_feature("editor"):
		dir = exe.get_base_dir().path_join(DIR_NAME)
	if not dir.is_empty() and _writable(dir):
		_root = dir
	else:
		_root = FALLBACK
		if not dir.is_empty():
			print("[content] exe 同级目录写不进去，内容落盘改到 %s" % _root)
	return _root


## 试着建目录并写一个探针文件：Program Files 下的引擎目录写不进去，不能真往里灌内容。
static func _writable(dir: String) -> bool:
	DirAccess.make_dir_recursive_absolute(dir)
	if DirAccess.open(dir) == null:
		return false
	var probe := dir.path_join(".write_test")
	var f := FileAccess.open(probe, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string("ok")
	f.close()
	DirAccess.remove_absolute(probe)
	return true


## 正式文件对应的半截文件路径。
static func part_of(path: String) -> String:
	return path + PART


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
		push_error("[content] 打不开 %s（%s）" % [path, error_string(FileAccess.get_open_error())])
		return false
	f.seek(offset)
	f.store_buffer(data)
	f.close()
	return true


## 删掉一个坏/旧的文件（大小对不上时从头来）。
static func discard(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)


## 半截 → 正式。整份写完、大小验过之后才调，读根因此永远看不到半截文件。
static func commit(part: String, path: String) -> bool:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(path)
	return DirAccess.rename_absolute(part, path) == OK


## 本机内容和服务器一样（大小相同）时，从读根拷一份进内容目录。
## 当前客户端不这么用（同尺寸直接跳过、不复制），留着给"确实要把外部文件搬进来"的场合。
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
