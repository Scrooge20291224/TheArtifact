extends RefCounted

## 内容清单（第 3 步）：从**一关**出发，顺着真实引用走一遍，产出两样东西。
##
##   1. `entries`：这一关需要哪些内容文件，条目 = `{name, kind, size}`
##      ——`name` 是相对 `content/` 的路径（与 ContentResolver 同一套写法），
##        `size` 是实际读到那份文件的字节数（以后两端比对指纹就用它），
##        `kind` 是**客户端要不要这份文件**：`draw` = 缺了画不出来，`sim` = 只有跑逻辑的一端要。
##        当前 7 个文件全部是 `draw`（客户端跑同一个关卡场景），`sim` 留给以后的平衡/参数表。
##
##   2. `missing` / `broken`：哪条引用断了，以及它是**从哪儿引用过来的**（祖先链）。
##      链是"根 → 直接父"，打印时反过来写成 `缺 X ← Y ← Z`（贴着你看到的那一行报错读）。
##
## 引用链（也就是这棵树）：
##   level.json → map.json → nature_materials.json
##              → npcs.json → vehicles.json → modules.json → artifact_materials.json
##   modules.json 内部还会引用自己（`base` 继承、`bullet` 弹药），只做 id 解析，不产生新文件。
##
## 只做"读 + 对 id"，**不构造 ModuleDef、不建节点**：清单是给同步和报错用的，
## 不能因为它跑一遍就改变引擎状态。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const BuildFile = preload("res://game/prefabs/build_file.gd")
const ForgeFile = preload("res://game/prefabs/forge_file.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

const F_LEVEL := "data/levels.json"
## 单关文件：`data/levels/<id>.json`（整个文件就是一关）。与 level_loader 同一套约定；
## 这里不能 preload level_loader（它反过来 preload 本文件），所以路径规矩写两遍。
const LEVEL_DIR := "data/levels"
const F_MAP := "data/world/maps.json"
const F_NPCS := "data/units/npcs.json"
const F_VEHICLES := "data/units/vehicles.json"
const F_MODULES := "data/units/modules.json"
## 进化形态表（`evolutions.json`）：养成型无人机的形态与分支。谁引用它不由关卡决定
## （是 `PlayerFleet` 在装配间里读的），所以像玩家车一样**永远算进清单**——
## 客户端少了这份文件，"进化"按钮按下去就没反应。
const F_EVOLUTIONS := "data/units/evolutions.json"
## 船体蓝图表（母舰/大型载具）：关卡里的 `hulls` 引它（§25.11）。
const F_MOTHERSHIP := "data/units/hulls.json"
const F_ARTIFACT_MAT := "data/units/artifact_materials.json"
const F_NATURE_MAT := "data/world/nature_materials.json"

## 阶段 25 的玩家车住在 vehicles.json 里，但引用它的是引擎（`game.gd` 写死 `player_demo`），
## 不在 level.json 里。清单这里跟着写一份，等关卡表加上 `player` 字段再统一。
const PLAYER_VEHICLE := "player_demo"

## 文件 → 客户端角色。没登记的一律按 `draw` 算（宁可多同步一份，也别让客户端画不出来）。
const KINDS := {
	F_LEVEL: "draw",
	F_MAP: "draw",
	F_NPCS: "draw",
	F_VEHICLES: "draw",
	F_MODULES: "draw",
	F_EVOLUTIONS: "draw",
	F_ARTIFACT_MAT: "draw",
	F_NATURE_MAT: "draw",
}

## 弹药类字段：值都是 modules.json 里的模块 id，要跟着递归查（空手会漏掉没登记的弹种）。
const BULLET_KEYS := ["bullet", "bullet_def", "payload", "bullet_aa", "bullet_air"]
## 锻造件 id 前缀（`forged:<名字>` → `data/forged/<名字>.json`）。
const FORGED_PREFIX := "forged:"


## 单关文件的位置（相对 `content/`）。
static func level_file(level_id: StringName) -> String:
	return "%s/%s.json" % [LEVEL_DIR, String(level_id)]


## 清单里哪一条是"这一局的关卡文件"（`data/levels/<原名>.json`）。
## 一局最多一条：带 0 条 = 用内置关卡。客户端拿到服务器清单后靠它决定加载哪个文件
## （WELCOME 只传 name/size，所以这里按目录认，不依赖 `kind`）。
static func level_entry(entries: Array) -> String:
	for e in entries:
		if String(e["name"]).begins_with(LEVEL_DIR + "/"):
			return String(e["name"])
	return ""


## 走一关，返回清单：
##   level    → 关卡 id
##   entries  → [{name, kind, size}, …]（按读取顺序，稳定）
##   missing  → [{name, chain}, …]
##   broken   → [{what, chain}, …]
static func build(level_id: StringName) -> Dictionary:
	var ctx := {
		"files": {},    # 文件 → 条目
		"json": {},     # 文件 → 解析结果（null = 读不出来）
		"missing": [],  # 文件根本不存在
		"broken": [],   # 文件在，但里面的引用断了
		"modules": {},  # 已展开的模块 id（防 base/弹药互相引用绕圈）
	}
	# 表本身永远算进清单：loader 起来先读它（关卡 id 表 / 其它关卡），
	# 客户端和服务端看到的内容必须是同一份。
	var lv = _json(ctx, F_LEVEL, PackedStringArray())
	var active := ContentResolver.level_file()
	var lname := ContentResolver.level_name()
	var lf := level_file(level_id)
	var root := PackedStringArray([F_LEVEL])
	var lid := String(level_id)
	var e = null
	if not active.is_empty():
		# 这一局点了名要用某个关卡文件（任意文件夹）。**原名发出去**（`data/levels/<原名>`），
		# 不同关卡各占一个文件名，客户端下载下来不会互相覆盖；
		# 再打上 `kind=level`，客户端只凭清单就知道这一局该加载哪个文件。
		root = PackedStringArray([lname])
		var doc = _json(ctx, lname, PackedStringArray())
		if doc is Dictionary:
			e = doc
			lid = String(doc.get("id", lid))
			if ctx.files.has(lname):
				ctx.files[lname]["kind"] = "level"
		else:
			_broken(ctx, "关卡文件 %s" % active, root)
	elif not ContentResolver.source_of(lf).is_empty():
		root = PackedStringArray([lf])
		var doc = _json(ctx, lf, PackedStringArray())
		if doc is Dictionary:
			if String(doc.get("id", "")) != String(level_id):
				_broken(ctx, "关卡 %s（%s 的 id 对不上）" % [String(level_id), lf], root)
			else:
				e = doc
	elif lv is Dictionary:
		e = _find(lv, "levels", String(level_id))
		if e == null:
			_broken(ctx, "关卡 %s" % String(level_id), root)
	if e != null:
		var map = _json(ctx, F_MAP, root)
		if map is Dictionary:
			var m = _find(map, "maps", String(e.get("map", "")))
			if m == null:
				_broken(ctx, "地图 %s" % String(e.get("map", "")), _child(root, F_MAP))
			else:
				_walk_map(ctx, m, _child(root, F_MAP))
		_walk_npcs(ctx, e.get("npcs", []), root)
		_walk_hulls(ctx, e.get("hulls", []), root)
		_walk_vehicle(ctx, PLAYER_VEHICLE, root)
		# 玩家点名的载具（关卡 `player.build` / 入口下拉选的车）：同样顺着
		# build JSON → modules.json → artifact_materials.json 走，删了哪一层都能报出来。
		var pl = e.get("player", null)
		if pl is Dictionary:
			_walk_build(ctx, String((pl as Dictionary).get("build", "")), root)
		_walk_build(ctx, BuildFile.selected, root)
	# 形态表与关卡无关（装配间里才会读），但它决定"进化"能不能用，所以永远带上
	_json(ctx, F_EVOLUTIONS, root)
	return _result(ctx, StringName(lid))


## 把清单打成人看的两行式：一行汇总，断掉的一条一行（带祖先链）。
## 没问题时只打汇总，不刷屏。
static func report(m: Dictionary) -> void:
	var entries: Array = m.get("entries", [])
	var total := 0
	for e in entries:
		total += int(e["size"])
	print("[manifest] 关卡 %s · %d 个文件 · %.1f KB" % [
		String(m.get("level", "")), entries.size(), float(total) / 1024.0])
	for x in m.get("missing", []):
		print("[manifest] %s" % _missing_line(x))
	for x in m.get("broken", []):
		print("[manifest] 断引用：%s" % _chain_line(String(x["what"]), x["chain"]))


## 清单里所有文件名的集合（客户端做差集用）。
static func names(m: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	for e in m.get("entries", []):
		out.append(String(e["name"]))
	return out


## 内容指纹：`name:size` 逐行拼起来取 md5 前 16 位。
## 两端按同一份清单算，得到的串相同 → 可以直接拿来当缓存目录名（第 4 步）。
static func fingerprint(m: Dictionary) -> String:
	var parts := PackedStringArray()
	for e in m.get("entries", []):
		parts.append("%s:%d" % [String(e["name"]), int(e["size"])])
	return "\n".join(parts).md5_text().substr(0, 16)


## 有没有问题（缺文件 / 断引用）。联机前"内容齐不齐"看这一条。
static func is_clean(m: Dictionary) -> bool:
	var miss: Array = m.get("missing", [])
	var broken: Array = m.get("broken", [])
	return miss.is_empty() and broken.is_empty()


## 进关前的资源体检：返回给人看的「找不到资源 xxx」列表。
## 只拦**JSON 文件本身找不到**（missing）：关卡表、载具表、模块表、材质表、
## 锻造件单文件……少哪一份都报路径并退回；文件还在只是某个 id 没登记（broken）
## 属于既有回落语义（手测关常由脚本补造 id），不拦在门外。
static func missing_resources(level_id: StringName) -> PackedStringArray:
	var m := build(level_id)
	var out := PackedStringArray()
	for x in m.get("missing", []):
		var line := "找不到资源 %s" % String(x["name"])
		if not out.has(line):
			out.append(line)
	return out


# ---------------------------------------------------------------- 遍历

static func _walk_map(ctx: Dictionary, m: Dictionary, chain: PackedStringArray) -> void:
	var db = _json(ctx, F_NATURE_MAT, chain)
	if not (db is Dictionary):
		return
	for r in m.get("regions", []):
		if not (r is Dictionary):
			continue
		var mat := String(r.get("material", ""))
		if _find(db, "materials", mat) == null:
			_broken(ctx, "地图材质 %s" % mat, chain)


static func _walk_npcs(ctx: Dictionary, refs, chain: PackedStringArray) -> void:
	var db = _json(ctx, F_NPCS, chain)
	if not (db is Dictionary):
		return
	for r in refs:
		if not (r is Dictionary):
			continue
		var nid := String(r.get("npc", ""))
		var n = _find(db, "npcs", nid)
		if n == null:
			_broken(ctx, "NPC %s" % nid, _child(chain, F_NPCS))
			continue
		var veh := String(n.get("vehicle", ""))
		if not veh.is_empty():
			_walk_vehicle(ctx, veh, _child(chain, F_NPCS))
		else:
			# 单模块 NPC（炮台 / 摆件 / 静止靶车）：模块 id 直接写在 NPC 表里，
			# 没有载具可走——直接校模块，别再报"载具断引用"。
			_walk_module(ctx, String(n.get("module", "")), _child(chain, F_NPCS))


## 关卡里的船（`hulls`）：确认蓝图登记过，并把蓝图里的炮件拉进模块依赖。
static func _walk_hulls(ctx: Dictionary, refs, chain: PackedStringArray) -> void:
	if not (refs is Array) or refs.is_empty():
		return
	var db = _json(ctx, F_MOTHERSHIP, chain)
	if not (db is Dictionary):
		return
	for r in refs:
		if not (r is Dictionary):
			continue
		var hid := String(r.get("blueprint", ""))
		var h = _find(db, "hulls", hid)
		if h == null:
			_broken(ctx, "船体 %s" % hid, _child(chain, F_MOTHERSHIP))
			continue
		var guns = h.get("guns", null)
		if guns is Dictionary:
			_walk_module(ctx, String(guns.get("module", "")), _child(chain, F_MOTHERSHIP))


static func _walk_vehicle(ctx: Dictionary, vid: String, chain: PackedStringArray) -> void:
	var db = _json(ctx, F_VEHICLES, chain)
	if not (db is Dictionary):
		return
	var v = _find(db, "vehicles", vid)
	if v == null:
		_broken(ctx, "载具 %s" % vid, chain)
		return
	for m in v.get("modules", []):
		if not (m is Dictionary):
			continue
		_walk_module(ctx, String(m.get("module", "")), _child(chain, F_VEHICLES))


## 玩家点名的 build JSON（入口下拉 / 关卡 player.build）：
## 顺着它的 modules 再走模块表与材质表。build 文件不存在按既有语义静默回落
## （手测关卡里 `player.build` 常指向"手测者自己导出"的车），不拦；
## 但文件存在时它引用的模块/材质 **JSON 文件**缺失（如锻造件被删）就是真缺资源。
static func _walk_build(ctx: Dictionary, build_name: String, chain: PackedStringArray) -> void:
	if build_name.strip_edges().is_empty():
		return
	var rel := BuildFile.rel_path(build_name)
	if ContentResolver.source_of(rel).is_empty():
		return
	var doc = _json(ctx, rel, chain)
	if not (doc is Dictionary):
		return
	var deeper := _child(chain, rel)
	var mods = doc.get("modules", [])
	if not (mods is Array):
		_broken(ctx, "%s 缺 modules 数组" % rel, deeper)
		return
	for m in mods:
		if m is Dictionary:
			_walk_module(ctx, String(m.get("module", "")), deeper)


## 锻造件 id（`forged:<名字>`）→ 它那份单文件 JSON。"" = 不是锻造件。
static func _forged_rel(mid: String) -> String:
	if not mid.begins_with(FORGED_PREFIX):
		return ""
	return ForgeFile.DIR.path_join("%s.json" % mid.substr(FORGED_PREFIX.length()))


static func _walk_module(ctx: Dictionary, mid: String, chain: PackedStringArray) -> void:
	if mid.is_empty() or ctx.modules.has(mid):
		return
	ctx.modules[mid] = true
	var db = _json(ctx, F_MODULES, chain)
	if not (db is Dictionary):
		return
	var e = _find(db, "modules", mid)
	if e == null:
		# 锻造件**不在 modules.json 里**：一个文件一条，按 id 同名去找。
		var frel := _forged_rel(mid)
		if not frel.is_empty() and not ContentResolver.source_of(frel).is_empty():
			var fdoc = _json(ctx, frel, chain)
			if fdoc is Dictionary:
				var raw = fdoc
				if fdoc.has("modules") and fdoc["modules"] is Array \
						and not (fdoc["modules"] as Array).is_empty():
					raw = (fdoc["modules"] as Array)[0]
				if raw is Dictionary:
					e = ModuleDefs.flatten(raw)
		if e == null:
			if not frel.is_empty() and ContentResolver.source_of(frel).is_empty():
				# 锻造件是"一个文件一条模块"：文件被删了就是资源缺失，不只是 id 断引用
				_add_missing(ctx, frel, chain)
			_broken(ctx, "模块 %s" % mid, chain)
			return
	var deeper := _child(chain, F_MODULES)
	# 材质：同一条模块的"多沉/什么颜色"全在材质表里
	var mat := String(e.get("material", ""))
	if not mat.is_empty():
		var mdb = _json(ctx, F_ARTIFACT_MAT, deeper)
		if mdb is Dictionary and _find(mdb, "materials", mat) == null:
			_broken(ctx, "材质 %s（模块 %s）" % [mat, mid], deeper)
	# base 继承与弹药：都在 modules.json 里，id 解析不出新文件，但断了要能定位
	var base := String(e.get("base", ""))
	if not base.is_empty():
		_walk_module(ctx, base, deeper)
	_walk_bullets(ctx, e.get("abilities", []), deeper)
	_walk_bullets(ctx, e.get("ability", {}), deeper)


static func _walk_bullets(ctx: Dictionary, node, chain: PackedStringArray) -> void:
	var items := []
	if node is Array:
		items = node
	elif node is Dictionary:
		items = [node]
	for it in items:
		if not (it is Dictionary):
			continue
		for k in BULLET_KEYS:
			if not it.has(k):
				continue
			var raw = it[k]
			# 弹药可以写成 id 也可以写成对象（对象里取 id），两种都认
			var bid := String(raw.get("id", "")) if raw is Dictionary else String(raw)
			_walk_module(ctx, bid, chain)


# ---------------------------------------------------------------- 内部

## 读+解析一个文件，顺手登记条目。chain = 引用它的那条链（根 → 直接父），不含自己。
## 同一个文件只读一次：后面再引用它直接拿缓存（环也靠这个断开）。
static func _json(ctx: Dictionary, rel: String, chain: PackedStringArray) -> Variant:
	if ctx.json.has(rel):
		return ctx.json[rel]
	if ContentResolver.source_of(rel).is_empty():
		_add_missing(ctx, rel, chain)
		ctx.json[rel] = null
		return null
	var text := ContentResolver.read_text(rel)
	var parsed = null
	if not text.is_empty():
		parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		_broken(ctx, "%s 不是合法 JSON 对象" % rel, chain)
		ctx.json[rel] = null
		return null
	ctx.json[rel] = parsed
	ctx.files[rel] = {
		"name": rel,
		"kind": String(KINDS.get(rel, "draw")),
		# 文件**字节数**（不是字符串长度）：两端比对指纹就靠它
		"size": maxi(ContentResolver.size_of(rel), 0),
	}
	return parsed


static func _add_missing(ctx: Dictionary, rel: String, chain: PackedStringArray) -> void:
	for x in ctx.missing:
		if String(x["name"]) == rel:
			return
	ctx.missing.append({"name": rel, "chain": chain.duplicate()})


static func _broken(ctx: Dictionary, what: String, chain: PackedStringArray) -> void:
	ctx.broken.append({"what": what, "chain": chain.duplicate()})


## 引用链追加一层；已经是这一层就保持不变（模块引用模块时不重复记 modules.json）。
static func _child(chain: PackedStringArray, rel: String) -> PackedStringArray:
	var out := chain.duplicate()
	if out.is_empty() or String(out[out.size() - 1]) != rel:
		out.append(rel)
	return out


static func _find(parsed: Dictionary, key: String, id: String) -> Variant:
	if id.is_empty():
		return null
	var arr = parsed.get(key, [])
	if not (arr is Array):
		return null
	for e in arr:
		if e is Dictionary and String(e.get("id", "")) == id:
			return e
	return null


static func _result(ctx: Dictionary, level_id: StringName) -> Dictionary:
	return {
		"level": String(level_id),
		"entries": ctx.files.values(),
		"missing": ctx.missing,
		"broken": ctx.broken,
	}


## "缺 data/modules.json ← data/vehicles.json ← data/npcs.json ← data/levels.json"
static func _missing_line(x: Dictionary) -> String:
	return "缺 %s" % _chain_line(String(x["name"]), x["chain"])


## 链是"根 → 直接父"，反过来接在 what 后面（近的在前，读起来就是"它是被谁引用的"）。
static func _chain_line(what: String, chain: PackedStringArray) -> String:
	var parts := PackedStringArray([what])
	for i in range(chain.size() - 1, -1, -1):
		parts.append(String(chain[i]))
	return " ← ".join(parts)
