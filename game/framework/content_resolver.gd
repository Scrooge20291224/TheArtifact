extends RefCounted

## 内容解析器：**所有内容 JSON 的唯一读取入口**。
##
## 解析顺序（同名文件先命中者胜，所以越靠前优先级越高）：
##   1. `--content-root <path>`  开发用：命令行给的外部目录，临时顶掉一切
##   2. 关卡目录                 这一局从哪个文件夹挑的关卡 json（见 `set_level_file`）
##   3. 会话缓存                  运行期可设（默认空；客户端拿到服务器内容后挂这里）
##   4. `<exe 目录>/content`      发行版外置内容：和 exe 放一起的松散文件
##   5. `user://content`          玩家自己的目录（mod 靠它传播）
##   6. `res://game`              pck 内置内容，永远兜底
##
## 关卡是例外里的例外：它是一个**单独的文件**，可以从任意文件夹加载，但**名字保留**
## （`D:/mods/x.json` 对外就是 `data/levels/x.json`，见 `level_name()`）——
## 服务端照这个名字发、客户端照这个名字落到默认内容目录，两边不必知道对方的绝对路径，
## 不同关卡各占一个文件名、下载下来也不会互相覆盖。
##
## 三条规矩：
##   * **外部同名优先**：把改过的 modules.json 放进 `<exe>/content/data/` 就立刻生效，
##     不用重新导出；没有外置文件时行为与"直接读 pck"完全一致。
##   * **路径一律相对内容根 `game/`**：`read_text("data/units/modules.json")`，loader 不写死根。
##   * **命中记账**：每个文件来自哪个根只打印一次，启动时 `report()` 汇总一次（不刷屏）。
##
## 这里只读文本。图片之类需要外部加载的资产以后从这里加 `load_image()`，
## 不走 `load()`——`load()` 只认 res:// 和 pck，看不见 exe 旁边的松散文件。

## pck 内置内容根：`game/`（数据在 `game/data/`，预制代码在 `game/prefabs/`）
const PCK_ROOT := "res://game"
## exe 旁边 / user:// 下的内容目录名
const REL_ROOT := "content"
## 关卡文件落到内容根里的目录（**保留原名**：`D:/mods/x.json` → `data/levels/x.json`）。
## 不同关卡各占一个文件名，所以下载下来不会互相覆盖。
const LEVEL_DIR := "data/levels"

static var _roots: PackedStringArray = PackedStringArray()
static var _session := ""
## 关卡文件（绝对路径，任意文件夹）、它所在目录、以及它对外用的名字
static var _level_file := ""
static var _level_root := ""
static var _level_name := ""
## 相对路径 → 命中的根（首次命中记下，不覆盖）
static var _hits: Dictionary = {}
## 根 → 命中文件数
static var _hit_count: Dictionary = {}
static var _reported := false


## 挂会话缓存根（空 = 不挂）。必须在第一次读内容之前调用；
## 之后调用会重算根列表，已经记下的命中不会变。
static func set_session_root(path: String) -> void:
	_session = "" if path.is_empty() else _abs(path)
	_roots = PackedStringArray()


## 这一局从哪个文件夹挑关卡（空 = 用内置表里的关卡）。
## 关卡 json 所在目录会成为**最高优先级的内容根**（在 `--content-root` 之后）：
## 关卡引用的子 json 先找这儿，找不到再回 exe 根 / pck —— 也就是"关卡自带一套就用自带的"。
static func set_level_file(path: String) -> void:
	_apply_level("" if path.strip_edges().is_empty() else _resolve(path))
	_roots = PackedStringArray()


## 当前选中的关卡文件（绝对路径；"" = 用内置关卡）。
static func level_file() -> String:
	return _level_file


## 这一关对外用的名字（相对内容根，原名保留；"" = 用内置关卡）。
## 服务端照它发、客户端照它落盘，所以两边不需要协商绝对路径。
static func level_name() -> String:
	return _level_name


## 当前生效的根列表（按优先级）。第一次调用时组装。
static func roots() -> PackedStringArray:
	_build_roots()
	return _roots


## 文件是否存在（算上所有根，不看优先级）。
static func exists(rel: String) -> bool:
	_build_roots()
	return not _locate(rel).is_empty()


## 这个文件实际会从哪个根读（"" = 哪儿都没有）。不记账、不打印。
static func source_of(rel: String) -> String:
	_build_roots()
	return _locate(rel)


## 读文本。所有根都没有这个文件时返回 ""（调用方负责报错，因为只有它知道这是什么文件）。
static func read_text(rel: String) -> String:
	_build_roots()
	var path := _path_of(rel)
	if path.is_empty():
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("[content] 打不开 %s（%s，错误码 %d）"
			% [rel, path, FileAccess.get_open_error()])
		return ""
	var text := f.get_as_text()
	f.close()
	_note(rel, _locate(rel))
	return text


## 每个文件命中的根（相对路径 → 根）。调试面板/日志用。
static func hits() -> Dictionary:
	return _hits.duplicate()


## 读字节：内容同步按**原样**发文件，不经过文本转码（文本长度和文件字节数不是一回事）。
static func read_bytes(rel: String) -> PackedByteArray:
	_build_roots()
	var path := _path_of(rel)
	if path.is_empty():
		return PackedByteArray()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("[content] 打不开 %s（%s，错误码 %d）"
			% [rel, path, FileAccess.get_open_error()])
		return PackedByteArray()
	var bytes := f.get_buffer(f.get_length())
	f.close()
	_note(rel, _locate(rel))
	return bytes


## 列一个目录里的文件：返回**相对 `content/` 的路径**（`data/forged/x.json`），已排序。
## 只列直接子文件，不递归；目录不存在就跳过那一个根。
## 同名文件按根优先级合并（高优先的赢）——所以外置一份就能"顶掉" pck 里的同名件，
## 与 `read_text()` 的"外部同名优先"是同一条规矩，不能在这里换一套。
## 用途：扫玩家锻造出来的 `data/forged/*.json`（DESIGN §24.4），这类"目录里的东西"
## 没法在代码里写死文件名。
static func list_files(rel: String) -> PackedStringArray:
	_build_roots()
	var dir := _abs(rel)
	var out := PackedStringArray()
	var seen := {}
	for r in _roots:
		var d := DirAccess.open(r.path_join(dir))
		if d == null:
			continue
		d.list_dir_begin()
		var name := d.get_next()
		while not name.is_empty():
			if not d.current_is_dir() and not name.begins_with(".") and not seen.has(name):
				seen[name] = true
				out.append(dir.path_join(name))
			name = d.get_next()
		d.list_dir_end()
	out.sort()
	return out


## 文件字节数（-1 = 所有根都没有）。清单指纹用它，不用字符串长度（BOM/换行会差）。
static func size_of(rel: String) -> int:
	_build_roots()
	var path := _path_of(rel)
	if path.is_empty():
		return -1
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var n := f.get_length()
	f.close()
	return n


## 启动汇总：打一遍根列表与各自命中数。只打一次，重复调用无副作用。
static func report() -> void:
	if _reported:
		return
	_reported = true
	_build_roots()
	var parts := PackedStringArray()
	for r in _roots:
		parts.append("%s(%d)" % [r, int(_hit_count.get(r, 0))])
	print("[content] 根 = %s" % " → ".join(parts))
	print("[content] 命中 %d 个文件" % _hits.size())


# ---------------------------------------------------------------- 内部

static func _build_roots() -> void:
	if not _roots.is_empty():
		return
	if _level_file.is_empty():
		var lvl := _cmdline_level()
		if not lvl.is_empty():
			_apply_level(lvl)
	var out := PackedStringArray()
	var cli := _cmdline_root()
	if not cli.is_empty():
		if DirAccess.open(cli) == null:
			push_warning("[content] --content-root 给的目录不存在：%s" % cli)
		_add_root(out, cli)
	if not _session.is_empty():
		_add_root(out, _session)
	if not _level_root.is_empty():
		# 关卡目录排在最前（`--content-root` 之后）：关卡自带一套子文件就用自带的
		_add_root(out, _level_root)
	var exe := OS.get_executable_path()
	if not exe.is_empty():
		_add_root(out, exe.get_base_dir().path_join(REL_ROOT))
	_add_root(out, "user://" + REL_ROOT)
	_add_root(out, PCK_ROOT)
	_roots = out


## `--content-root <path>` 或 `--content-root=<path>`；`--` 后面的用户参数也算。
static func _cmdline_root() -> String:
	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	for i in args.size():
		var a := String(args[i])
		if a == "--content-root":
			if i + 1 < args.size():
				return _abs(String(args[i + 1]))
		elif a.begins_with("--content-root="):
			return _abs(a.substr("--content-root=".length()))
	return ""


## 记下"这一局的关卡文件"：绝对路径 + 所在目录（内容根）+ 对外原名，三样必须一起设，
## 少一样就会出现"清单里有名字、却读不出文件"。
static func _apply_level(path: String) -> void:
	_level_file = path
	_level_root = "" if path.is_empty() else path.get_base_dir()
	_level_name = "" if path.is_empty() else LEVEL_DIR.path_join(path.get_file())


## `--level <path>` / `--level=<path>`：这一局要加载的关卡文件（任意文件夹）。
## 写在 `--` 后面也行；相对路径按 `res://`（发行版就是 exe 目录）解析。
static func _cmdline_level() -> String:
	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	for i in args.size():
		var a := String(args[i])
		if a == "--level":
			if i + 1 < args.size():
				return _resolve(String(args[i + 1]))
		elif a.begins_with("--level="):
			return _resolve(a.substr("--level=".length()))
	return ""


## 相对路径 → 绝对路径：相对的是 `res://`（源码运行 = 工程目录，发行版 = exe 目录）。
static func _resolve(path: String) -> String:
	var p := _abs(path)
	if p.is_empty() or p.is_absolute_path():
		return p
	# 已经带 scheme 的（res:// / user://）原样留着，只有裸相对路径才按 res:// 拼
	if p.contains("://"):
		return p
	return _abs(ProjectSettings.globalize_path("res://").path_join(p))


static func _add_root(into: PackedStringArray, path: String) -> void:
	var p := _abs(path)
	if p.is_empty():
		return
	for r in into:
		if r == p:
			return
	into.append(p)


## 统一成 FileAccess 认的写法：反斜杠换正斜杠、去掉结尾分隔符。
static func _abs(path: String) -> String:
	var p := path.strip_edges().replace("\\", "/")
	while p.length() > 1 and p.ends_with("/"):
		p = p.substr(0, p.length() - 1)
	return p


static func _locate(rel: String) -> String:
	if not _level_name.is_empty() and rel == _level_name:
		return _level_file.get_base_dir()  # 关卡文件是"单个文件"，它的"根"就是所在目录
	for r in _roots:
		if FileAccess.file_exists(r.path_join(rel)):
			return r
	return ""


## 相对路径 → 真实可打开的路径（"" = 没有）。关卡文件是别名，不能拼根，所以单独一条。
static func _path_of(rel: String) -> String:
	if not _level_name.is_empty() and rel == _level_name:
		return _level_file
	var root := _locate(rel)
	return "" if root.is_empty() else root.path_join(rel)


static func _note(rel: String, root: String) -> void:
	_hit_count[root] = int(_hit_count.get(root, 0)) + 1
	if _hits.has(rel):
		return
	_hits[rel] = root
	print("[content] %s ← %s" % [rel, root])
