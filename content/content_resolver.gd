extends RefCounted

## 内容解析器：**所有内容 JSON 的唯一读取入口**。
##
## 解析顺序（同名文件先命中者胜，所以越靠前优先级越高）：
##   1. `--content-root <path>`  开发用：命令行给的外部目录，临时顶掉一切
##   2. 会话缓存                  运行期可设（默认空；客户端拿到服务器内容后挂这里）
##   3. `<exe 目录>/content`      发行版外置内容：和 exe 放一起的松散文件
##   4. `user://content`          玩家自己的目录（mod 靠它传播）
##   5. `res://content`           pck 内置内容，永远兜底
##
## 三条规矩：
##   * **外部同名优先**：把改过的 modules.json 放进 `<exe>/content/data/` 就立刻生效，
##     不用重新导出；没有外置文件时行为与"直接读 pck"完全一致。
##   * **路径一律相对 `content/`**：`read_text("data/modules.json")`，loader 不写死根。
##   * **命中记账**：每个文件来自哪个根只打印一次，启动时 `report()` 汇总一次（不刷屏）。
##
## 这里只读文本。图片之类需要外部加载的资产以后从这里加 `load_image()`，
## 不走 `load()`——`load()` 只认 res:// 和 pck，看不见 exe 旁边的松散文件。

const PCK_ROOT := "res://content"
## exe 旁边 / user:// 下的内容目录名
const REL_ROOT := "content"

static var _roots: PackedStringArray = PackedStringArray()
static var _session := ""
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
	var root := _locate(rel)
	if root.is_empty():
		return ""
	var f := FileAccess.open(root.path_join(rel), FileAccess.READ)
	if f == null:
		push_error("[content] 打不开 %s（根 %s，错误码 %d）"
			% [rel, root, FileAccess.get_open_error()])
		return ""
	var text := f.get_as_text()
	f.close()
	_note(rel, root)
	return text


## 每个文件命中的根（相对路径 → 根）。调试面板/日志用。
static func hits() -> Dictionary:
	return _hits.duplicate()


## 读字节：内容同步按**原样**发文件，不经过文本转码（文本长度和文件字节数不是一回事）。
static func read_bytes(rel: String) -> PackedByteArray:
	_build_roots()
	var root := _locate(rel)
	if root.is_empty():
		return PackedByteArray()
	var f := FileAccess.open(root.path_join(rel), FileAccess.READ)
	if f == null:
		push_error("[content] 打不开 %s（根 %s，错误码 %d）"
			% [rel, root, FileAccess.get_open_error()])
		return PackedByteArray()
	var bytes := f.get_buffer(f.get_length())
	f.close()
	_note(rel, root)
	return bytes


## 文件字节数（-1 = 所有根都没有）。清单指纹用它，不用字符串长度（BOM/换行会差）。
static func size_of(rel: String) -> int:
	_build_roots()
	var root := _locate(rel)
	if root.is_empty():
		return -1
	var f := FileAccess.open(root.path_join(rel), FileAccess.READ)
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
	var out := PackedStringArray()
	var cli := _cmdline_root()
	if not cli.is_empty():
		if DirAccess.open(cli) == null:
			push_warning("[content] --content-root 给的目录不存在：%s" % cli)
		_add_root(out, cli)
	if not _session.is_empty():
		_add_root(out, _session)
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
	for r in _roots:
		if FileAccess.file_exists(r.path_join(rel)):
			return r
	return ""


static func _note(rel: String, root: String) -> void:
	_hit_count[root] = int(_hit_count.get(root, 0)) + 1
	if _hits.has(rel):
		return
	_hits[rel] = root
	print("[content] %s ← %s" % [rel, root])
