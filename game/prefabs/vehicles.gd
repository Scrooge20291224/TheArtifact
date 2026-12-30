class_name VehiclePrefabs
extends RefCounted

## 敌方载具 Prefab（模板库）。
##
## 一份 prefab = **一张『模块 id + 接在谁的哪个口上』清单**：
##   车体（核心）+ 左右侧裙 + 首上装甲 + 尾部引擎舱 + 炮塔底座
## 模块本体（形状、材料、推进器、能力）写在 `content/data/modules.json`；
## 这里只决定"谁接谁的口、朝哪、这台车自己的涂装与炮塔参数"（`content/data/vehicles.json`）。
##
## **位姿不写坐标**：每条只写 `mate`（`to` / `self` / `other`），位置与旋转由
## `ModuleDef.mated_xform` 现算（端口点重合、法线相反）。出厂构建与装配间、与游戏内对接
## 走的是同一套端口判据（DESIGN §26.14.8）——手写 `pos` 那种"两块叠一点点也算装上"的
## 写法在格式上就不成立了；`overrides.polygon` 换壳之后端口跟着轮廓走，位姿自动跟上。
##
## 炮塔模块**只有底座一个 Artifact**：模块本身不转、不算碰撞；
## 视觉上的炮管旋转只是 `module.turret_vis` 驱动的一条动画（`AssemblyBody._draw`），
## 子弹从模块中心朝目标点射出，射击是全向的（车头视野决定"看不看得见"）。
##
## 用法：
##   var p := VehiclePrefabs.get_prefab(&"mbt")
##   var asm := bake.spawn_component(p["specs"])
##   var ai := VisionAI.new(); ai.setup(asm, player, rects)
##   ai.add_turret(VehiclePrefabs.turret_of(asm, p["turret_index"]))  # 传模块

## 相对内容根（`content/`）的路径：外部同名文件优先，由 ContentResolver 决定从哪读。
const DATA_PATH := "data/units/vehicles.json"
## 测试靶车表（2026-12-30 分家）：可选合并，正式内容不要引用这里的 id。
const TEST_PATH := "data/test/vehicles_test.json"

## 模块表（形状/材料/能力）。用 preload 而不是 class_name：headless 不扫全局类。
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

## id → 原始 JSON 条目（Dictionary 保持文件顺序，所以 ids() 稳定）
static var _db: Dictionary = {}
static var _loaded := false


static func ids() -> Array:
	_ensure()
	var out: Array = []
	for k in _db:
		out.append(StringName(k))
	return out


static func label(id: StringName) -> String:
	_ensure()
	var e: Dictionary = _db.get(String(id), {})
	return String(e.get("label", String(id)))


## 取一套载具模板。返回：
##   specs        → 直接喂给 `bake.spawn_component`
##   hull_index   → 车体模块下标（核心，控制器挂它）
##   turret_index → 炮塔模块下标；-1 = 没有炮塔
##   ai           → VisionAI 参数：vision / stop / brake
## 模块表里查不到的条目会让整辆车不可用：宁可少一台车，也不要半辆车。
static func get_prefab(id: StringName, faction: int = Types.Faction.HOSTILE) -> Dictionary:
	_ensure()
	var key := String(id)
	if not _db.has(key):
		if _db.is_empty():
			push_error("[prefab] 没有任何可用载具（%s 读不出来）" % DATA_PATH)
			return {}
		var fallback: String = _db.keys()[0]
		push_error("[prefab] 未知载具 id=%s，回退到 %s" % [key, fallback])
		key = fallback
	return _build(_db[key], faction)


## 从已烘焙的装配体里取出炮塔**模块**（喂给 VisionAI.add_turret）。
## 传模块不传能力：能力实例是 def 级共享的，逐实体目标必须落在模块状态里，
## 否则两座同 def 炮塔会被一个共享字段绑成"永远打同一个目标"。
static func turret_of(asm, turret_index: int):
	if not is_instance_valid(asm) or turret_index < 0 or turret_index >= asm.modules.size():
		return null
	var m = asm.modules[turret_index]
	if ModuleAbility.has(m, Abilities.TurretAI):
		return m
	return null


# ---------------------------------------------------------------- 加载与校验

## 读一次就缓存。单条不合法只跳过那一条并报错，不牵连整份文件。
## 主表读完后可选合并 `data/test/vehicles_test.json`（测试靶车，文件缺失不报错）。
static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	_absorb(DATA_PATH, true)
	_absorb(TEST_PATH, false)


## 读一份载具表并灌进 _db。`required` = 文件读不到要不要报错。
static func _absorb(path: String, required: bool) -> void:
	var text := ContentResolver.read_text(path)
	if text.is_empty():
		if required:
			push_error("[prefab] 所有内容根里都没有 %s" % path)
		return
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("[prefab] %s 不是合法 JSON 对象" % path)
		return
	var arr = parsed.get("vehicles", [])
	if not (arr is Array):
		push_error("[prefab] %s 缺 vehicles 数组" % path)
		return
	for i in arr.size():
		var e = arr[i]
		if not (e is Dictionary):
			push_error("[prefab] 第 %d 条不是对象，跳过" % i)
			continue
		var id := String(e.get("id", ""))
		if id.is_empty():
			push_error("[prefab] 第 %d 条缺 id，跳过" % i)
			continue
		if _db.has(id):
			push_error("[prefab] id=%s 重复，跳过后一条" % id)
			continue
		var err := _validate(e)
		if not err.is_empty():
			push_error("[prefab] %s 不合法：%s（已跳过）" % [id, err])
			continue
		_db[id] = e
	if required and _db.is_empty():
		push_error("[prefab] %s 里一条合法载具都没有" % path)


static func _validate(e: Dictionary) -> String:
	var mods = e.get("modules", [])
	if not (mods is Array) or mods.is_empty():
		return "modules 必须是非空数组"
	var hulls := 0
	for m in mods:
		if not (m is Dictionary):
			return "modules 里有不是对象的条目"
		var mid := StringName(String(m.get("module", "")))
		if not ModuleDefsScript.has(mid):
			return "引用了未登记的模块 %s" % String(mid)
		var role := String(m.get("role", ""))
		if role == "hull":
			hulls += 1
		elif not role.is_empty() and role != "turret":
			return "role=%s 只支持 hull / turret" % role
	if hulls != 1:
		return "必须正好有一个 role=hull 的模块（现在是 %d 个）" % hulls
	return _validate_mates(e, mods)


## 出厂模板的连接判据只有一条：**端口对端口**（与装配间加装、与游戏内对接同一套口，
## 见 DESIGN §26.14.8）。所以每条（车体自己除外）都必须写 `mate`，一个口只能接一次。
## 没有口、口写错、口被接两次，都在这里当场报——**不静默降级成"贴上了就算装上"**。
static func _validate_mates(e: Dictionary, mods: Array) -> String:
	var vid := String(e.get("id", ""))
	var defs := _defs(mods, vid, -1)
	if defs.is_empty():
		return "有模块造不出来"
	var used: Dictionary = {}
	for i in mods.size():
		var m: Dictionary = mods[i]
		var mate = m.get("mate", null)
		var is_hull := String(m.get("role", "")) == "hull"
		if not (mate is Dictionary) or int(mate.get("to", -1)) < 0:
			if is_hull:
				continue
			return "第 %d 条（%s）没写 mate：出厂模板必须端口对端口" \
				% [i, String(m.get("module", ""))]
		var to := int(mate.get("to", -1))
		if to < 0 or to >= mods.size() or to == i:
			return "第 %d 条的 mate.to=%d 越界（共 %d 条）" % [i, to, mods.size()]
		var mine := StringName(String(mate.get("self", "")))
		var other := StringName(String(mate.get("other", "")))
		if (defs[i] as ModuleDef).port(mine) == null:
			return "第 %d 条（%s）没有 %s 口" % [i, String(m.get("module", "")), String(mine)]
		if (defs[to] as ModuleDef).port(other) == null:
			return "第 %d 条（%s）没有 %s 口" \
				% [to, String((mods[to] as Dictionary).get("module", "")), String(other)]
		for key in ["%d:%s" % [i, String(mine)], "%d:%s" % [to, String(other)]]:
			if used.has(key):
				return "端口 %s 被接了两次（端口 1:1）" % key
			used[key] = true
	return ""


## 逐条造 ModuleDef（含 overrides）。任何一条造不出来，整台车作废：
## 宁可少一台车，也不要半辆车。faction = -1 时不改炮塔开火归属（校验用）。
static func _defs(mods: Array, vid: String, faction: int) -> Array:
	var out: Array = []
	for m in mods:
		var entry: Dictionary = m
		var ov = entry.get("overrides", {})
		if not (ov is Dictionary):
			ov = {}
		var def: ModuleDef = ModuleDefsScript.get_module(
			StringName(String(entry.get("module", ""))), ov, faction)
		if def == null:
			push_error("[prefab] %s 的模块 %s 造不出来，整车跳过"
				% [vid, String(entry.get("module", ""))])
			return []
		out.append(def)
	return out


## 把 `mate` 拓扑解成每条模块在装配体里的位姿。车体（根）摆在原点，其余全部榫接出来。
## 顺序不要求：反复扫，直到没有新进展（父件可能排在子件后面，例如玩家车的炮在首上前）。
## 任何一条解不出来 = 这台车的清单坏了，返回 [] 让调用方整台跳过。
static func _layout(entries: Array, defs: Array, vid: String) -> Array:
	var xforms: Array = []
	xforms.resize(defs.size())
	for i in defs.size():
		xforms[i] = null
		if String((entries[i] as Dictionary).get("role", "")) == "hull":
			xforms[i] = Transform2D.IDENTITY
	for _pass in defs.size():
		var progress := false
		for i in defs.size():
			if xforms[i] != null:
				continue
			var mate = (entries[i] as Dictionary).get("mate", {})
			if not (mate is Dictionary):
				continue
			var to := int(mate.get("to", -1))
			if to < 0 or to >= defs.size() or xforms[to] == null:
				continue
			var self_port = (defs[i] as ModuleDef).port(StringName(String(mate.get("self", ""))))
			var other_port = (defs[to] as ModuleDef).port(StringName(String(mate.get("other", ""))))
			if self_port == null or other_port == null:
				continue
			var parent: Transform2D = xforms[to]
			xforms[i] = ModuleDef.mated_xform(self_port,
				parent * other_port.pos, other_port.normal.rotated(parent.get_rotation()))
			progress = true
		if not progress:
			break
	for i in defs.size():
		if xforms[i] == null:
			push_error("[prefab] %s 的第 %d 条（%s）接不上：mate 缺失或父件不存在"
				% [vid, i, String((entries[i] as Dictionary).get("module", ""))])
			return []
	return xforms


static func _build(e: Dictionary, faction: int) -> Dictionary:
	var vid := String(e.get("id", ""))
	var entries: Array = e.get("modules", [])
	var defs := _defs(entries, vid, faction)
	if defs.is_empty():
		return {}
	var xforms := _layout(entries, defs, vid)
	if xforms.is_empty():
		return {}
	var specs: Array = []
	var roles: Array = []
	var hull_index := -1
	var turret_index := -1
	for i in defs.size():
		var role := String((entries[i] as Dictionary).get("role", ""))
		if role == "hull":
			hull_index = specs.size()
		elif role == "turret":
			turret_index = specs.size()
		roles.append(role)
		specs.append({"def": defs[i], "xform": xforms[i], "faction": faction,
			"mate": (entries[i] as Dictionary).get("mate", null)})
	var ai: Dictionary = (e.get("ai", {}) as Dictionary).duplicate()
	ai["vision"] = float(ai.get("vision", 1300.0))
	ai["stop"] = float(ai.get("stop", 320.0))
	ai["brake"] = float(ai.get("brake", 160.0))
	var wiring = e.get("wiring", [])
	return {
		"specs": specs,
		"hull_index": hull_index,
		"turret_index": turret_index,
		"ai": ai,
		# 玩家模板专用：视野半径（黑幕）与出厂接线。敌人模板不写这两项，取默认值。
		"vision": float(e.get("vision", 0.0)),
		"wiring": wiring if wiring is Array else [],
		# 角色名 → 下标（与 specs 同序），给出厂 wiring 按角色寻址，不写死下标
		"roles": roles,
	}
