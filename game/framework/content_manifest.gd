extends RefCounted

## 内容清单：从**一关**出发，顺着真实引用走一遍，产出两样东西。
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
## 遍历引擎统一在 `JsonRefs`（声明式规则 + 任意深度递归扫描）：
## 关卡 → 地图 / NPC / 船体 / 玩家 build → 载具 / 模块 / 材质 / 锻造件 / 弹药……
## 任何层级的嵌套引用都自动展开，新增引用形态只需在 `JsonRefs.RULES` 加一条规则。
##
## 只做"读 + 对 id"，**不构造 ModuleDef、不建节点**：清单是给同步和报错用的，
## 不能因为它跑一遍就改变引擎状态。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const BuildFile = preload("res://game/prefabs/build_file.gd")
const JsonRefs = preload("res://game/framework/json_refs.gd")
const ForgeFile = preload("res://game/prefabs/forge_file.gd")

const F_LEVEL := "data/levels.json"
## 单关文件：`data/levels/<id>.json`（整个文件就是一关）。与 level_loader 同一套约定；
## 这里不能 preload level_loader（它反过来 preload 本文件），所以路径规矩写两遍。
const LEVEL_DIR := "data/levels"
const F_MAP := "data/world/maps.json"
const F_NPCS := "data/units/npcs.json"
const F_VEHICLES := "data/units/vehicles.json"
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
	F_EVOLUTIONS: "draw",
	F_ARTIFACT_MAT: "draw",
	F_NATURE_MAT: "draw",
}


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
	var ctx := JsonRefs.new_ctx()
	ctx["kinds"] = KINDS.duplicate()
	# 表本身永远算进清单：loader 起来先读它（关卡 id 表 / 其它关卡），
	# 客户端和服务端看到的内容必须是同一份。
	var lv = JsonRefs.load_file(ctx, F_LEVEL, PackedStringArray())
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
		var doc = JsonRefs.load_file(ctx, lname, PackedStringArray())
		if doc is Dictionary:
			e = doc
			lid = String(doc.get("id", lid))
			if ctx.files.has(lname):
				ctx.files[lname]["kind"] = "level"
		else:
			JsonRefs.broken(ctx, "关卡文件 %s" % active, root)
	elif not ContentResolver.source_of(lf).is_empty():
		root = PackedStringArray([lf])
		var doc = JsonRefs.load_file(ctx, lf, PackedStringArray())
		if doc is Dictionary:
			if String(doc.get("id", "")) != String(level_id):
				JsonRefs.broken(ctx, "关卡 %s（%s 的 id 对不上）" % [String(level_id), lf], root)
			else:
				e = doc
	elif lv is Dictionary:
		e = JsonRefs.find_entry(lv as Dictionary, "levels", String(level_id))
		if e == null:
			JsonRefs.broken(ctx, "关卡 %s" % String(level_id), root)
	if e != null:
		# 关卡定义里任何层级的引用（地图 / NPC / 船体 / player.build / 更深的嵌套）
		# 全部交给通用递归扫描，不再逐层手写 _walk_*。
		JsonRefs.scan_node(ctx, e, root)
		# 玩家点名的 build（入口下拉）：同上，顺着它递归到模块 / 锻造件 / 材质 / 弹药。
		JsonRefs._resolve(ctx, "build", BuildFile.selected, root)
		# 引擎写死的出厂玩家车——**只在玩家没点名 build 时**才要（arena_view
		# 优先用选中的 build，出厂车根本不进场）：无条件解析会让选了自己车的
		# 玩家被出厂车引用的缺件拦在门外（2027-01-01 用户实测踩坑）。
		if String(BuildFile.selected).strip_edges().is_empty():
			JsonRefs._resolve(ctx, "vehicle", PLAYER_VEHICLE, root)
	# 形态表与关卡无关（装配间里才会读），但它决定"进化"能不能用，所以永远带上
	JsonRefs.load_file(ctx, F_EVOLUTIONS, root)
	# 统一模块目录（2027-01-01）：模块一文件一条，**整目录**都算进清单——
	# 客户端少一个模块文件，引用它的车就烘不出来（与旧主表整份同步同一语义）。
	for rel in ContentResolver.list_files(ForgeFile.DIR):
		if ctx.files.has(rel):
			continue
		ctx.files[rel] = {
			"name": rel,
			"kind": "draw",
			"size": maxi(ContentResolver.size_of(rel), 0),
		}
	return _result(ctx, StringName(lid))


## 通用体检入口：从**任意** JSON 文档 / 文件路径 / 路径列表出发，递归扫任意层级的
## 嵌套引用，返回中文提示行（去重）：
##   * 引用到的 JSON 文件不存在 → 「找不到资源 xxx」；
##   * 纯 id 在候选表里查不到 → 「无效的id:xxxx」。
## 与 `missing_resources` 共用同一套规则与文案，任何场景的 JSON 加载都能直接调用。
static func missing_of(roots: Variant) -> PackedStringArray:
	return _lines_all(JsonRefs.scan(roots, KINDS))


## 把体检结果拼成给人看的弹窗文案：缺文件行「找不到资源 xxx，无法加载！」，
## 无效 id 行「无效的id:xxxx」。
static func message(lines: PackedStringArray) -> String:
	if lines.is_empty():
		return ""
	var out := PackedStringArray()
	for line in lines:
		if line.begins_with("无效的id:"):
			out.append(line)
		else:
			out.append("%s，无法加载！" % line)
	return "\n".join(out)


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


## 进关前的资源体检：返回给人看的提示行（去重）。
##   * 任何层级的嵌套引用缺 JSON 文件 → 「找不到资源 xxx」；
##   * 纯 id 在候选表里查不到 → 「无效的id:xxxx」。
## 两类都弹窗退回，不带着半份数据进关。
static func missing_resources(level_id: StringName) -> PackedStringArray:
	return _lines_all(build(level_id))


# ---------------------------------------------------------------- 内部

## 只把「文件缺失」和「无效 id」两类送进玩家提示；其它 broken（如关卡 id 对不上）
## 仍只在清单 report / is_clean 里体现，沿用既有联机契约。
static func _lines_all(res: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	for x in res.get("missing", []):
		var line := "找不到资源 %s" % String(x["name"])
		if not out.has(line):
			out.append(line)
	for x in res.get("broken", []):
		if String(x.get("kind", "")) != "invalid_id":
			continue
		var line := "无效的id:%s" % String(x.get("id", ""))
		if not out.has(line):
			out.append(line)
	return out


static func _result(ctx: Dictionary, level_id: StringName) -> Dictionary:
	var m := JsonRefs.result(ctx)
	m["level"] = String(level_id)
	return m


## "缺 data/modules/core_xxx.json ← data/vehicles.json ← data/levels.json"
static func _missing_line(x: Dictionary) -> String:
	return "缺 %s" % _chain_line(String(x["name"]), x["chain"])


## 链是"根 → 直接父"，反过来接在 what 后面（近的在前，读起来就是"它是被谁引用的"）。
static func _chain_line(what: String, chain: PackedStringArray) -> String:
	var parts := PackedStringArray([what])
	for i in range(chain.size() - 1, -1, -1):
		parts.append(String(chain[i]))
	return " ← ".join(parts)
