class_name VehiclePrefabs
extends RefCounted

## 敌方载具 Prefab（模板库）。
##
## 一份 prefab = **一张『模块 id + 相对位姿』清单**：
##   车体（核心）+ 左右侧裙 + 首上装甲 + 尾部引擎舱 + 炮塔底座
## 模块本体（形状、材料、推进器、能力）写在 `content/data/modules.json`；
## 这里只决定"焊在哪、朝哪、这台车自己的涂装与炮塔参数"（`content/data/vehicles.json`）。
##
## 装配规则因此不再在代码里：贴边、压住车头、炮塔压车体，这些位置全都是 JSON 里的 `pos`。
## 本文件只做三件事：读表、校验、把清单变成 `bake.spawn_component` 能吃的 specs。
##
## 炮塔模块**只有底座一个 Artifact**：模块本身不转、不算碰撞；
## 视觉上的炮管旋转只是 `module.turret_vis` 驱动的一条动画（`AssemblyBody._draw`），
## 子弹从模块中心朝目标点射出，射击是全向的（车头视野决定"看不看得见"）。
##
## 用法：
##   var p := VehiclePrefabs.get_prefab(&"mbt")
##   var asm := bake.spawn_component(p["specs"])
##   var ai := VisionAI.new(); ai.setup(asm, player, rects)
##   ai.add_turret(VehiclePrefabs.turret_of(asm, p["turret_index"]))

## 相对内容根（`content/`）的路径：外部同名文件优先，由 ContentResolver 决定从哪读。
const DATA_PATH := "data/units/vehicles.json"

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


## 从已烘焙的装配体里取出炮塔能力（喂给 VisionAI.add_turret）。
static func turret_of(asm, turret_index: int):
	if not is_instance_valid(asm) or turret_index < 0 or turret_index >= asm.modules.size():
		return null
	for ab in asm.modules[turret_index].def.abilities:
		if ab is Abilities.TurretAI:
			return ab
	return null


# ---------------------------------------------------------------- 加载与校验

## 读一次就缓存。单条不合法只跳过那一条并报错，不牵连整份文件。
static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	var text := ContentResolver.read_text(DATA_PATH)
	if text.is_empty():
		push_error("[prefab] 所有内容根里都没有 %s" % DATA_PATH)
		return
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("[prefab] %s 不是合法 JSON 对象" % DATA_PATH)
		return
	var arr = parsed.get("vehicles", [])
	if not (arr is Array):
		push_error("[prefab] %s 缺 vehicles 数组" % DATA_PATH)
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
	if _db.is_empty():
		push_error("[prefab] %s 里一条合法载具都没有" % DATA_PATH)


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
	return ""


static func _build(e: Dictionary, faction: int) -> Dictionary:
	var specs: Array = []
	var hull_index := -1
	var turret_index := -1
	for m in e.get("modules", []):
		var entry: Dictionary = m
		var ov = entry.get("overrides", {})
		if not (ov is Dictionary):
			ov = {}
		var def: ModuleDef = ModuleDefsScript.get_module(
			StringName(String(entry.get("module", ""))), ov, faction)
		if def == null:
			push_error("[prefab] %s 的模块 %s 造不出来，整车跳过"
				% [String(e.get("id", "")), String(entry.get("module", ""))])
			return {}
		var pos := _vec2(entry.get("pos", []), Vector2.ZERO)
		var rot := deg_to_rad(float(entry.get("rot", 0.0)))
		var role := String(entry.get("role", ""))
		if role == "hull":
			hull_index = specs.size()
		elif role == "turret":
			turret_index = specs.size()
		specs.append({"def": def, "xform": Transform2D(rot, pos), "faction": faction})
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
	}


## [x, y] → Vector2；缺项或格式不对就用兜底值。
static func _vec2(raw, fallback: Vector2) -> Vector2:
	if raw is Array and raw.size() >= 2:
		return Vector2(float(raw[0]), float(raw[1]))
	return fallback
