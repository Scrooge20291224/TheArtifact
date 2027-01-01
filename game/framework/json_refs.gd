extends RefCounted

## 通用 JSON 引用体检（所有层级嵌套引用的统一收口）。
##
## 以前 ContentManifest 为每一条业务链手写一个 `_walk_map` / `_walk_npcs` /
## `_walk_vehicle` / `_walk_module` …… 每加一层引用就得补一段遍历，漏一层就
## 静默带着半份数据进关。这里改成**声明式引用规则 + 任意深度递归扫描**：
##
##   * 从任意 JSON 文档 / 文件 / 路径列表出发，递归遍历 Dictionary / Array 的每一层；
##   * 遇到 RULES 登记过的引用键（module / npc / vehicle / map / blueprint /
##     material / build / bullet* / base …），按规则定位目标文件与目标条目；
##   * 遇到值本身就是 `.json` 路径的字符串（如 strategy/map.json 的 templates），
##     直接当作文件引用；
##   * 目标文件不存在 → 记入 `missing`（「找不到资源 xxx」）；纯 id 在候选表里
##     查不到对应条目 → 记入 `broken` 并标 `kind=invalid_id`（「无效的id:xxxx」）；
##   * 加载到的目标条目 / 整份文件继续递归扫，**不限制嵌套层数**，环由
##     `ctx.json` / `ctx.entries` 防重。
##
## 纯"读 + 对 id"，不构造 ModuleDef、不建节点。新增引用形态只需在 RULES 加一条，
## 不必再逐层补遍历函数。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ForgeFile = preload("res://game/prefabs/forge_file.gd")
const F_NPCS := "data/units/npcs.json"
const F_VEHICLES := "data/units/vehicles.json"
const F_MAP := "data/world/maps.json"
const F_MOTHERSHIP := "data/units/hulls.json"
const F_ARTIFACT_MAT := "data/units/artifact_materials.json"
const F_NATURE_MAT := "data/world/nature_materials.json"
const FORGED_PREFIX := "forged:"
const BUILD_DIR := "data/builds"
## 测试工装表（2026-12-30 分家）：与主表并列为候选，正式内容不要引用里面的 id。
const F_NPCS_TEST := "data/test/npcs_test.json"
const F_VEHICLES_TEST := "data/test/vehicles_test.json"
const BUILD_TEST_DIR := "data/test/builds"

## 纯说明文本里的键：里面的路径 / id 不是真引用，跳过，避免误报。
## 这些键的值一律当人看的文字，不参与引用扫描（其它键名里出现 `data/xxx.json`
## 仍按路径引用处理，见 `_scan_path_string`）。
const SKIP_KEYS := ["comment", "desc", "description", "note", "label",
	"title", "hint", "message", "text", "tooltip",
	# wiring 里的 module/source 是逻辑树槽别名（"hull"），不是模块 id
	"wiring"]
## 逻辑树槽别名：出现在 `module` 等键里时不是模块 id，不查表也不报断引用。
const SLOT_ALIASES := ["hull", "turret"]
const MAX_DEPTH := 64

## 引用键 → 声明式规则：
##   tables  : 候选表（id 在 list_key 数组里找；所有表都登记进清单）
##   list_key: 候选表里的 id 数组键名
##   forged    : 接受 `forged:<名字>` → `data/modules/<名字>.json` 单文件
##   module_file: id → 统一模块目录单文件（`core:xxx` → `core_xxx.json`）
##   dir     : 值就是该目录下的文件名（不含扩展名），如 `build` → `data/builds/<名>.json`
##   optional: 文件不存在按既有回落语义不报 missing（手测关常点名还没导出的 build）
const RULES := {
	"module": {"module_file": true, "forged": true},
	"base": {"module_file": true, "forged": true},
	"bullet": {"module_file": true, "forged": true},
	"bullet_def": {"module_file": true, "forged": true},
	"payload": {"module_file": true, "forged": true},
	# 2026-12-31"一门炮一种弹"：bullet_aa / bullet_air / bullet_direct 退役，
	# 表型引用条目删除（§29.7）。
	"npc": {"tables": [F_NPCS], "fallback_tables": [F_NPCS_TEST], "list_key": "npcs"},
	"vehicle": {"tables": [F_VEHICLES], "fallback_tables": [F_VEHICLES_TEST],
		"list_key": "vehicles"},
	"map": {"tables": [F_MAP], "list_key": "maps"},
	"blueprint": {"tables": [F_MOTHERSHIP], "list_key": "hulls"},
	"material": {"tables": [F_ARTIFACT_MAT, F_NATURE_MAT], "list_key": "materials"},
	"build": {"dir": [BUILD_DIR, BUILD_TEST_DIR], "optional": true},
}


## 新建一份扫描上下文；ContentManifest 也共用这个结构，免得两套账。
static func new_ctx() -> Dictionary:
	return {
		"files": {},     # 文件 → 条目
		"json": {},      # 文件 → 解析结果（null = 读不出来 / 不存在）
		"missing": [],   # 文件本身找不到
		"broken": [],    # 文件在，但里面的 id 没登记
		"entries": {},   # "文件#id" → true，防同一条目重复递归
		"kinds": {},     # 文件 → 客户端角色（由调用方给，默认 draw）
	}


## 从任意根出发做一次通用体检。
## `roots` 可以是：内容相对路径（`data/...json`）、绝对关卡文件路径、
## 已解析的 Dictionary / Array，或上述任意组合的数组。
## `kinds` 是「文件 → draw/sim/level」的角色表（沿用 ContentManifest.KINDS）。
## 返回 {entries, missing, broken}。
static func scan(roots: Variant, kinds: Dictionary = {}) -> Dictionary:
	var ctx := new_ctx()
	ctx["kinds"] = kinds.duplicate()
	_scan_root(ctx, roots, PackedStringArray())
	return result(ctx)


## 扫描一个根（不新建 ctx，供 ContentManifest 串起来用）。
static func _scan_root(ctx: Dictionary, root: Variant, chain: PackedStringArray) -> void:
	if root is Dictionary or root is Array:
		scan_node(ctx, root, chain)
		return
	if not (root is String) and not (root is StringName):
		return
	var s := String(root).strip_edges()
	if s.is_empty():
		return
	# 绝对路径的真实文件（用户从任意文件夹挑的关卡 json）
	if s.is_absolute_path() and FileAccess.file_exists(s):
		var parsed = _parse_file(s)
		if parsed is Dictionary:
			scan_node(ctx, parsed, chain)
		else:
			broken(ctx, "关卡文件 %s" % s, chain)
		return
	# 内容相对路径：直接当文件引用处理，整份递归扫
	var rel := normalize_rel(s)
	if not rel.is_empty():
		var doc = load_file(ctx, rel, chain)
		if doc is Dictionary:
			scan_node(ctx, doc, _child(chain, rel))
		return
	# 其它非空字符串不是文档也不是路径，忽略


## 递归扫描任意层级的 JSON 节点。
static func scan_node(ctx: Dictionary, node: Variant,
		chain: PackedStringArray, depth: int = 0) -> void:
	if depth > MAX_DEPTH:
		return
	if node is Dictionary:
		var d := node as Dictionary
		# 与 level_loader._build_map 同口径：关卡自带 regions 地形快照时以它为准，
		# 不再去 maps.json 查 `map` 同名条目（手测关常这么写）。
		var inline_regions := d.get("regions", null) is Array
		for k in d.keys():
			var key := String(k)
			if SKIP_KEYS.has(key) or key.begins_with("_"):
				continue
			var v = d[k]
			if RULES.has(key) and not (inline_regions and key == "map"):
				_resolve(ctx, key, v, chain)
			scan_node(ctx, v, chain, depth + 1)
	elif node is Array:
		for it in (node as Array):
			scan_node(ctx, it, chain, depth + 1)
	elif node is String:
		_scan_path_string(ctx, node as String, chain)


## 读一份内容 JSON 并登记条目；**不**自动扫它的内容（由调用方决定整份扫还是只扫命中的条目）。
## optional = true 时文件缺失按既有回落语义不报 missing。
static func load_file(ctx: Dictionary, rel: String, chain: PackedStringArray,
		optional: bool = false) -> Variant:
	if rel.is_empty():
		return null
	if ctx.json.has(rel):
		return ctx.json[rel]
	if ContentResolver.source_of(rel).is_empty():
		if not optional:
			add_missing(ctx, rel, chain)
		ctx.json[rel] = null
		return null
	var text := ContentResolver.read_text(rel)
	var parsed = _parse_text(text)
	if not (parsed is Dictionary):
		broken(ctx, "%s 不是合法 JSON 对象" % rel, chain)
		ctx.json[rel] = null
		return null
	ctx.json[rel] = parsed
	var kinds: Dictionary = ctx.get("kinds", {})
	ctx.files[rel] = {
		"name": rel,
		"kind": String(kinds.get(rel, "draw")),
		"size": maxi(ContentResolver.size_of(rel), 0),
	}
	return parsed


## 按引用规则解析一个键的值（字符串、{id:...} 或数组都认）。
static func _resolve(ctx: Dictionary, key: String, value: Variant,
		chain: PackedStringArray) -> void:
	var rule: Dictionary = RULES[key]
	var ids := _as_ids(value)
	for id in ids:
		if id.is_empty() or SLOT_ALIASES.has(id):
			continue
		var hit := false
		# forged:<名字> → 单文件 JSON，整份递归扫（锻造件文件里还能再引材质/弹药）
		if bool(rule.get("forged", false)) and id.begins_with(FORGED_PREFIX):
			var frel := ForgeFile.DIR.path_join(
				"%s.json" % id.substr(FORGED_PREFIX.length()))
			var fdoc = load_file(ctx, frel, chain)
			if fdoc is Dictionary:
				hit = true
				scan_node(ctx, fdoc, _child(chain, frel))
			continue
		# 统一模块目录（2027-01-01）：id → `data/modules/` 一文件一条。
		# 出厂件 `core:xxx` → `core_xxx.json`（冒号换下划线）；裸 id 补 `core:`
		# 前缀再映射；玩家件走上面的 forged 分支。条目自带 id，映射只管找文件。
		if bool(rule.get("module_file", false)):
			var sid := String(id)
			if not sid.contains(":"):
				sid = "core:" + sid
			var mrel := ForgeFile.DIR.path_join("%s.json" % sid.replace(":", "_"))
			var mdoc = load_file(ctx, mrel, chain)
			if mdoc is Dictionary:
				hit = true
				var mekey := "module#%s" % sid
				if not ctx.entries.has(mekey):
					ctx.entries[mekey] = true
					scan_node(ctx, mdoc, _child(chain, mrel))
			if not hit:
				invalid_id(ctx, id, chain)
			continue
		# 目录型引用（build → data/builds/<名字>.json，测试件回退 data/test/builds/），
		# 整份递归扫。`dir` 允许数组：按序试，命中即止。
		if rule.has("dir"):
			var dirs: Array = rule["dir"] if rule["dir"] is Array else [rule["dir"]]
			for d in dirs:
				var drel := String(d).path_join("%s.json" % id)
				var ddoc = load_file(ctx, drel, chain, bool(rule.get("optional", false)))
				if ddoc is Dictionary:
					hit = true
					scan_node(ctx, ddoc, _child(chain, drel))
					break
			continue
		# 表型引用：加载候选表，找到条目后只递归那一条（不把整张表没用到的条目拉进来）。
		# 主表命中即止；全部落空才试 `fallback_tables`（测试工装表，2026-12-30 分家）——
		# 正式链的清单覆盖不因测试表存在而变化。
		var tables: Array = rule.get("tables", [])
		var list_key := String(rule.get("list_key", ""))
		for table in tables:
			var db = load_file(ctx, String(table), chain)
			if not (db is Dictionary):
				continue
			var entry = find_entry(db as Dictionary, list_key, id)
			if entry != null:
				hit = true
				var ekey := "%s#%s" % [String(table), id]
				if not ctx.entries.has(ekey):
					ctx.entries[ekey] = true
					scan_node(ctx, entry, _child(chain, String(table)))
				break
		if not hit:
			for table in rule.get("fallback_tables", []):
				var db2 = load_file(ctx, String(table), chain)
				if not (db2 is Dictionary):
					continue
				var entry2 = find_entry(db2 as Dictionary, list_key, id)
				if entry2 != null:
					hit = true
					var ekey2 := "%s#%s" % [String(table), id]
					if not ctx.entries.has(ekey2):
						ctx.entries[ekey2] = true
						scan_node(ctx, entry2, _child(chain, String(table)))
					break
		if not hit and not (tables.is_empty() and rule.get("fallback_tables", []).is_empty()):
			invalid_id(ctx, id, chain)


## 字符串值本身就是 `.json` 内容路径（strategy/map.json 的 templates 等）：
## 缺文件报「找不到资源」，文件在就整份递归扫下去。
static func _scan_path_string(ctx: Dictionary, s: String,
		chain: PackedStringArray) -> void:
	var rel := normalize_rel(s)
	if rel.is_empty():
		return
	var doc = load_file(ctx, rel, chain)
	if doc is Dictionary:
		scan_node(ctx, doc, _child(chain, rel))


## 把路径字符串规范成相对内容根的路径；不是 `data/...json` 就返回 ""。
static func normalize_rel(s: String) -> String:
	var p := s.strip_edges().replace("\\", "/")
	if p.begins_with("res://game/"):
		p = p.substr("res://game/".length())
	if not p.ends_with(".json"):
		return ""
	if p.begins_with("data/"):
		return p
	return ""


static func _as_ids(value: Variant) -> PackedStringArray:
	var out := PackedStringArray()
	if value is String:
		out.append(value as String)
	elif value is StringName:
		out.append(String(value))
	elif value is Dictionary:
		var id := String((value as Dictionary).get("id", ""))
		if not id.is_empty():
			out.append(id)
	elif value is Array:
		for it in (value as Array):
			out.append_array(_as_ids(it))
	return out


static func find_entry(parsed: Dictionary, key: String, id: String) -> Variant:
	if id.is_empty() or key.is_empty():
		return null
	var arr = parsed.get(key, [])
	if not (arr is Array):
		return null
	for e in (arr as Array):
		if e is Dictionary and String((e as Dictionary).get("id", "")) == id:
			return e
	return null


static func _parse_text(text: String) -> Variant:
	if text.strip_edges().is_empty():
		return null
	return JSON.parse_string(text)


static func _parse_file(abs: String) -> Variant:
	var f := FileAccess.open(abs, FileAccess.READ)
	if f == null:
		return null
	var text := f.get_as_text()
	f.close()
	return _parse_text(text)


static func add_missing(ctx: Dictionary, rel: String, chain: PackedStringArray) -> void:
	var miss: Array = ctx["missing"]
	for x in miss:
		if String(x["name"]) == rel:
			return
	miss.append({"name": rel, "chain": chain.duplicate()})


static func broken(ctx: Dictionary, what: String, chain: PackedStringArray) -> void:
	(ctx["broken"] as Array).append({"what": what, "chain": chain.duplicate()})


## 纯 id 引用在候选表里找不到对应条目：统一提示「无效的id:xxxx」（与缺文件的
## 「找不到资源 xxx.json」分开，便于按两种原因各自修数据）。
static func invalid_id(ctx: Dictionary, id: String, chain: PackedStringArray) -> void:
	(ctx["broken"] as Array).append({
		"what": "无效的id:%s" % id,
		"id": id,
		"kind": "invalid_id",
		"chain": chain.duplicate(),
	})


static func _child(chain: PackedStringArray, rel: String) -> PackedStringArray:
	var out := chain.duplicate()
	if out.is_empty() or String(out[out.size() - 1]) != rel:
		out.append(rel)
	return out


static func result(ctx: Dictionary) -> Dictionary:
	return {
		"entries": (ctx["files"] as Dictionary).values(),
		"missing": ctx["missing"],
		"broken": ctx["broken"],
	}
