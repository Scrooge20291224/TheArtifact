extends RefCounted

## 进化形态表（`content/data/evolutions.json`）：养成型无人机的**进化树**。
##
## 一张表两段（构想见 `docs/IDEAS.md` §4.9~§4.14）：
##   forms → 一种形态 = 一份「模块 id + 相对位姿」清单（原生体，坐标系 = 装配体局部系）；
##   trees → 从某个形态出发的分支表，每条分支只写「长成谁 + 吃哪些素材」。
##
## 分工与 `vehicles.gd` 一致：本文件只**读表 + 把清单变成 `BakeService.evolve` 能吃的行**，
## 不改血量、不建节点、不判断玩家够不够素材——那些是 `PlayerFleet` 与 `EvolutionRules` 的事。
##
## 形态 id 与载具 prefab id **同名**（初型 = `drone_v1`）：账本记录里的 `base` 就是当前形态，
## 于是"这台车现在长成什么样"不需要第二张对照表（`PlayerFleet.current_form_of`）。
##
## 单条不合法只跳过那一条并报错，不牵连整份文件（与模块表/载具表同一套容错）。

## 相对内容根（`content/`）的路径：外部同名文件优先，由 ContentResolver 决定从哪读。
const DATA_PATH := "data/units/evolutions.json"

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

## 形态 id → 原始条目（Dictionary 保持文件顺序，所以 ids() 稳定）
static var _forms: Dictionary = {}
## 出发形态 id → 分支数组
static var _trees: Dictionary = {}
static var _loaded := false


static func ids() -> Array:
	_ensure()
	var out: Array = []
	for k in _forms:
		out.append(StringName(k))
	return out


static func has(id: StringName) -> bool:
	_ensure()
	return _forms.has(String(id))


static func label(id: StringName) -> String:
	_ensure()
	var e: Dictionary = _forms.get(String(id), {})
	return String(e.get("label", String(id)))


## 一种形态的专精属性（随机加成的"必选项"，§4.14）。空数组 = 没有专精（如初型）。
static func specialty_of(id: StringName) -> Array:
	_ensure()
	var e: Dictionary = _forms.get(String(id), {})
	var out: Array = []
	var raw = e.get("specialty", [])
	if raw is Array:
		for s in raw:
			out.append(StringName(String(s)))
	return out


## 从 `from_id` 出发的分支：`[{id, form, label, specialty, requires}]`。
## `id` 与 `form` 同值（分支 = 长出哪种形态），留两个键只为读起来清楚。
## 形态不存在 / 目标形态没登记的分支直接跳过（数据错，不许拿它去进化）。
static func branches_of(from_id: StringName) -> Array:
	_ensure()
	var raw = _trees.get(String(from_id), [])
	var out: Array = []
	if not (raw is Array):
		return out
	for b in raw:
		var form := String((b as Dictionary).get("form", ""))
		if not _forms.has(form):
			push_error("[evolve] %s 的分支指向未登记的形态 %s（已跳过）" % [String(from_id), form])
			continue
		var need := {}
		var req = (b as Dictionary).get("requires", {})
		if req is Dictionary:
			for k in req:
				need[StringName(String(k))] = int(req[k])
		out.append({
			"id": form,
			"form": form,
			"label": label(StringName(form)),
			"specialty": specialty_of(StringName(form)),
			"requires": need,
		})
	return out


## 一种形态的原生体行（`BakeService.evolve` 的 `form` 参数）：`[{def, xform}]`。
## 位姿用表里的，**不**在这里做任何吸附/兼容性检查——那是 `EvolutionRules` + `evolve()` 的事。
static func rows(form_id: StringName, faction: int = Types.Faction.PLAYER) -> Array:
	_ensure()
	var e: Dictionary = _forms.get(String(form_id), {})
	var out: Array = []
	var mods = e.get("modules", [])
	if not (mods is Array):
		return out
	for m in mods:
		if not (m is Dictionary):
			continue
		var mid := StringName(String((m as Dictionary).get("module", "")))
		if not ModuleDefsScript.has(mid):
			push_error("[evolve] 形态 %s 引用了未登记的模块 %s（跳过这块）"
				% [String(form_id), String(mid)])
			continue
		var def: ModuleDef = ModuleDefsScript.get_module(mid, {}, faction)
		if def == null:
			continue
		out.append({"def": def, "xform": _xform_of(m)})
	return out


# ---------------------------------------------------------------- 加载与校验

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	var text := ContentResolver.read_text(DATA_PATH)
	if text.is_empty():
		push_error("[evolve] 所有内容根里都没有 %s" % DATA_PATH)
		return
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("[evolve] %s 不是合法 JSON 对象" % DATA_PATH)
		return
	var forms = parsed.get("forms", [])
	if forms is Array:
		for i in forms.size():
			var e = forms[i]
			if not (e is Dictionary):
				push_error("[evolve] forms 第 %d 条不是对象，跳过" % i)
				continue
			var id := String(e.get("id", ""))
			if id.is_empty():
				push_error("[evolve] forms 第 %d 条缺 id，跳过" % i)
				continue
			if _forms.has(id):
				push_error("[evolve] 形态 id=%s 重复，跳过后一条" % id)
				continue
			var err := _validate_form(e)
			if not err.is_empty():
				push_error("[evolve] 形态 %s 不合法：%s（已跳过）" % [id, err])
				continue
			_forms[id] = e
	var trees = parsed.get("trees", [])
	if trees is Array:
		for t in trees:
			if not (t is Dictionary):
				continue
			var from := String((t as Dictionary).get("from", ""))
			if from.is_empty() or not _forms.has(from):
				push_error("[evolve] 分支表的 from=%s 没有登记形态（跳过）" % from)
				continue
			var arr = (t as Dictionary).get("branches", [])
			_trees[from] = arr if arr is Array else []
	if _forms.is_empty():
		push_error("[evolve] %s 里一条合法形态都没有" % DATA_PATH)


static func _validate_form(e: Dictionary) -> String:
	var mods = e.get("modules", [])
	if not (mods is Array) or mods.is_empty():
		return "modules 必须是非空数组"
	for m in mods:
		if not (m is Dictionary):
			return "modules 里有不是对象的条目"
		var mid := StringName(String((m as Dictionary).get("module", "")))
		if not ModuleDefsScript.has(mid):
			return "引用了未登记的模块 %s" % String(mid)
	return ""


## `{pos: [x, y], rot: 度}` → 装配体局部系的 Transform2D（与载具表同一套写法）。
static func _xform_of(m: Dictionary) -> Transform2D:
	var raw = m.get("pos", [])
	var pos := Vector2.ZERO
	if raw is Array and (raw as Array).size() >= 2:
		pos = Vector2(float((raw as Array)[0]), float((raw as Array)[1]))
	return Transform2D(deg_to_rad(float(m.get("rot", 0.0))), pos)
