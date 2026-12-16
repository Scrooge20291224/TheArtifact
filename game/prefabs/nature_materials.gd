extends RefCounted

## Nature 材质表（数据层）：`res://game/data/nature_materials.json`。
##
## 地图.json 只写"哪块区域用哪种材质"，材质本身决定：
##   kind    → 物理上是什么，决定建场走哪条路径：
##               ground      地面区域（只登记，不建碰撞体）
##               wall        实体墙（静态碰撞 + Nature 阻挡层）
##               low_obstacle矮障碍（只挡爬不上去的底盘，不挡视线、不挡子弹）
##               marker      纯标记（没有碰撞，用来标出生点这类"位置"）
##               event       事件区（没有碰撞、不影响物理，只判定"谁进来了"，见 §25.13）
##   event   → 事件类型（kind=event 时用）："evac" …；LevelLoader 按它选 EventNature 子类
##   target  → 事件判定谁："player"（默认）/ "any"
##   repeatable → 事件可重复触发（默认一次）
##   armor   → 子弹打不打得穿（墙的硬度，将来可破坏 Nature 也读它）
##   spawn   → 出生点类型（"player" …），空字符串 = 不是出生点
##   consume → 哪种模式下生成完就把这块标记析构掉
##   visual  → 怎么画（贴图 / 铺贴尺寸 / 填充色 / 描边 / 内缩高光）
##
## 地图层不认"第七码头"这类具体关卡名，只认这些材质 id；
## 换一张地图 = 换一份 JSON，不需要改代码。

## 相对内容根（`content/`）的路径：外部同名文件优先，由 ContentResolver 决定从哪读。
const DATA_PATH := "data/world/nature_materials.json"

## 合法 kind：决定建场路径，不在表内的条目直接判为非法。
const KINDS := [&"ground", &"wall", &"low_obstacle", &"marker", &"event"]

const ContentResolver = preload("res://game/framework/content_resolver.gd")

static var _db: Dictionary = {}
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


static func kind(id: StringName) -> StringName:
	_ensure()
	return (_db.get(id, {}) as Dictionary).get("kind", &"ground")


static func armor(id: StringName) -> float:
	_ensure()
	return float((_db.get(id, {}) as Dictionary).get("armor", 0.0))


## 墙体耐久：>0 才是可破坏墙（爆炸能炸塌），0 = 不可破坏（默认，场地边界/脚本墙）。
static func hp(id: StringName) -> float:
	_ensure()
	return float((_db.get(id, {}) as Dictionary).get("hp", 0.0))


## 这块墙是不是"地图外沿"（场地边界）。允许驶出地图的大型载具会和它免碰撞（§25.17）。
static func is_boundary(id: StringName) -> bool:
	_ensure()
	return bool((_db.get(id, {}) as Dictionary).get("boundary", false))


## 出生点标记的类型（"player"/"npc"/…）。空字符串 = 这块材质不是出生点。
static func spawn_tag(id: StringName) -> String:
	_ensure()
	return String((_db.get(id, {}) as Dictionary).get("spawn", ""))


## 该模式（story / training / freeplay …）下，生成本体之后要不要把这块标记析构掉。
## 没写的模式按 false 处理：**默认不拆**，要拆的模式必须自己声明。
static func consumes_spawn(id: StringName, mode: String) -> bool:
	_ensure()
	var e: Dictionary = _db.get(id, {})
	var raw = e.get("consume", {})
	if not (raw is Dictionary):
		return false
	return bool((raw as Dictionary).get(mode, false))


## 事件类型（kind=event 时用）："evac" / "capture" / …；空 = 不是事件区。
static func event_id(id: StringName) -> StringName:
	_ensure()
	return (_db.get(id, {}) as Dictionary).get("event", &"")


## 事件判定谁："player"（默认）/ "any"。
static func event_target(id: StringName) -> String:
	_ensure()
	return String((_db.get(id, {}) as Dictionary).get("target", "player"))


## 事件可重复触发（默认一次）。
static func event_repeatable(id: StringName) -> bool:
	_ensure()
	return bool((_db.get(id, {}) as Dictionary).get("repeatable", false))


## 视觉参数：fill / border / highlight 已转成 Color，缺项为全透明。
static func visual(id: StringName) -> Dictionary:
	_ensure()
	var e: Dictionary = _db.get(id, {})
	var v = e.get("visual", {})
	if not (v is Dictionary):
		v = {}
	return {
		"fill": _color(v.get("fill", []), Color(0, 0, 0, 0)),
		"border": _color(v.get("border", []), Color(0, 0, 0, 0)),
		"highlight": _color(v.get("highlight", []), Color(0, 0, 0, 0)),
		"texture": String(v.get("texture", "")),
		"tile": float(v.get("tile", 0.0)),
	}


# ---------------------------------------------------------------- 加载与校验

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	var text := ContentResolver.read_text(DATA_PATH)
	if text.is_empty():
		push_error("[nature] 所有内容根里都没有 %s" % DATA_PATH)
		return
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("[nature] %s 不是合法 JSON 对象" % DATA_PATH)
		return
	var arr = parsed.get("materials", [])
	if not (arr is Array):
		push_error("[nature] %s 缺 materials 数组" % DATA_PATH)
		return
	for i in arr.size():
		var e = arr[i]
		if not (e is Dictionary):
			push_error("[nature] 第 %d 条不是对象，跳过" % i)
			continue
		var id := StringName(String(e.get("id", "")))
		if String(id).is_empty():
			push_error("[nature] 第 %d 条缺 id，跳过" % i)
			continue
		if _db.has(id):
			push_error("[nature] id=%s 重复，跳过后一条" % String(id))
			continue
		var k := StringName(String(e.get("kind", "")))
		if not KINDS.has(k):
			push_error("[nature] %s 的 kind=%s 不在 %s 内（已跳过）" % [String(id), String(k), str(KINDS)])
			continue
		_db[id] = {
			"label": String(e.get("label", String(id))),
			"kind": k,
			"armor": float(e.get("armor", 0.0)),
			"hp": float(e.get("hp", 0.0)),
			"boundary": bool(e.get("boundary", false)),
			"spawn": String(e.get("spawn", "")),
			"consume": e.get("consume", {}),
			"event": StringName(String(e.get("event", ""))),
			"target": String(e.get("target", "player")),
			"repeatable": bool(e.get("repeatable", false)),
			"visual": e.get("visual", {}),
		}


static func _color(raw, fallback: Color) -> Color:
	if raw is Array and raw.size() >= 3:
		var a := 1.0
		if raw.size() >= 4:
			a = float(raw[3])
		return Color(float(raw[0]), float(raw[1]), float(raw[2]), a)
	return fallback
