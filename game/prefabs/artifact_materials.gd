extends RefCounted

## Artifact 材质表（数据层）：`res://game/data/artifact_materials.json`。
##
## 材质只回答两件事：**有多沉**（密度，进而推出质量/装甲/血量）和**长什么样**（基色/贴图）。
## 所以改一个材质的密度，等于同时改了所有引用它的模块——这是"不逐个模块手写数值"的前提。
##
## 单条不合法只跳过那一条并报错，不牵连整份文件；文件读不出来时整表回落到内置默认值，
## 引擎照常跑（材质缺失不该让游戏起不来）。

## 相对内容根（`content/`）的路径：外部同名文件优先，由 ContentResolver 决定从哪读。
const DATA_PATH := "data/units/artifact_materials.json"

const ContentResolver = preload("res://game/framework/content_resolver.gd")

## 文件读不出来时的兜底：与 JSON 里那一版同值，保证"没有数据也有游戏"。
const DEFAULT_MATERIALS := {
	&"armor": {"density": 7.8, "color": Color(0.62, 0.66, 0.73), "texture": "res://assets/tex/mat_armor.png"},
	&"weapon": {"density": 7.0, "color": Color(0.38, 0.40, 0.45), "texture": "res://assets/tex/mat_weapon.png"},
	&"frame": {"density": 4.5, "color": Color(0.50, 0.45, 0.38), "texture": "res://assets/tex/mat_frame.png"},
	&"machine": {"density": 6.0, "color": Color(0.60, 0.54, 0.40), "texture": "res://assets/tex/mat_machine.png"},
	&"electric": {"density": 3.0, "color": Color(0.34, 0.55, 0.60), "texture": "res://assets/tex/mat_electric.png"},
	&"engine": {"density": 5.0, "color": Color(0.66, 0.42, 0.28), "texture": "res://assets/tex/mat_engine.png"},
	&"composite": {"density": 2.4, "color": Color(0.70, 0.72, 0.64), "texture": ""},
	&"alloy": {"density": 2.7, "color": Color(0.56, 0.62, 0.70), "texture": ""},
}
const DEFAULT_ARMOR_PER_DENSITY := 8.0
const DEFAULT_HP_PER_AREA := 0.03
const DEFAULT_MASS_PER_AREA_DENSITY := 0.0002
## 未登记的材质按钢算：材质拼错不该让模块凭空变轻或消失。
const FALLBACK := &"armor"

static var _db: Dictionary = {}
static var _armor_per_density := DEFAULT_ARMOR_PER_DENSITY
static var _hp_per_area := DEFAULT_HP_PER_AREA
static var _mass_per_area_density := DEFAULT_MASS_PER_AREA_DENSITY
static var _loaded := false


static func ids() -> Array:
	_ensure()
	return _db.keys()


static func has(id: StringName) -> bool:
	_ensure()
	return _db.has(id)


static func label(id: StringName) -> String:
	_ensure()
	var e: Dictionary = _db.get(id, {})
	return String(e.get("label", String(id)))


## 密度（吨/平方米量纲，只用于本项目的物理模型）。未登记按钢算。
static func density(id: StringName) -> float:
	_ensure()
	var e: Dictionary = _db.get(id, _db[FALLBACK])
	return float(e.get("density", 7.8))


## 材质基色。模块自己的 `color` 与它混合后才是最终顶点色。
static func color(id: StringName) -> Color:
	_ensure()
	var e: Dictionary = _db.get(id, _db[FALLBACK])
	return e.get("color", Color(0.62, 0.66, 0.73))


static func texture_path(id: StringName) -> String:
	_ensure()
	var e: Dictionary = _db.get(id, _db[FALLBACK])
	return String(e.get("texture", ""))


static func armor_per_density() -> float:
	_ensure()
	return _armor_per_density


static func hp_per_area() -> float:
	_ensure()
	return _hp_per_area


static func mass_per_area_density() -> float:
	_ensure()
	return _mass_per_area_density


# ---------------------------------------------------------------- 加载与校验

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	_db = DEFAULT_MATERIALS.duplicate(true)
	var text := ContentResolver.read_text(DATA_PATH)
	if text.is_empty():
		push_error("[material] 所有内容根里都没有 %s，用内置默认材质表" % DATA_PATH)
		return
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("[material] %s 不是合法 JSON 对象，用内置默认材质表" % DATA_PATH)
		return
	var model = parsed.get("model", {})
	if model is Dictionary:
		_armor_per_density = float(model.get("armor_per_density", _armor_per_density))
		_hp_per_area = float(model.get("hp_per_area", _hp_per_area))
		_mass_per_area_density = float(model.get("mass_per_area_density", _mass_per_area_density))
	var arr = parsed.get("materials", [])
	if not (arr is Array):
		push_error("[material] %s 缺 materials 数组，用内置默认材质表" % DATA_PATH)
		return
	_db = {}
	for i in arr.size():
		var e = arr[i]
		if not (e is Dictionary):
			push_error("[material] 第 %d 条不是对象，跳过" % i)
			continue
		var id := StringName(String(e.get("id", "")))
		if String(id).is_empty():
			push_error("[material] 第 %d 条缺 id，跳过" % i)
			continue
		if _db.has(id):
			push_error("[material] id=%s 重复，跳过后一条" % String(id))
			continue
		if float(e.get("density", 0.0)) <= 0.0:
			push_error("[material] %s 的 density 必须大于 0（已跳过）" % String(id))
			continue
		var entry := {
			"label": String(e.get("label", String(id))),
			"density": float(e.get("density", 0.0)),
			"color": _color(e.get("color", []), Color(0.62, 0.66, 0.73)),
			"texture": String(e.get("texture", "")),
		}
		_db[id] = entry
	if not _db.has(FALLBACK):
		push_error("[material] 缺兜底材质 %s，所有未登记材质都会取不到颜色" % String(FALLBACK))


static func _color(raw, fallback: Color) -> Color:
	if raw is Array and raw.size() >= 3:
		var a := 1.0
		if raw.size() >= 4:
			a = float(raw[3])
		return Color(float(raw[0]), float(raw[1]), float(raw[2]), a)
	return fallback
