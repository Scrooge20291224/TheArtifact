extends RefCounted

## 全局特效通道（NETPLAY）：服务端所有"纯视觉"的绘制都从这一个入口出去。
##
## 每个特效自带可见范围（scope）：
##   LOCAL   只在本机画：准星、悬停、瞄准预览——客户端自己就算得出来，不该占带宽
##   GLOBAL  两端都要看到：爆炸圈、激光束——它们是服务端裁决的后果，客户端没有这份数据
##
## 这个入口同时是"要不要下发"的唯一判据：`net_list()` 只吐 GLOBAL 的活特效，
## 客户端收到后走同一条绘制路径（`net/fx_layer.gd`），所以两端画法不会分叉。
##
## 条目里不存节点，只有一个 `key`：同一条激光每帧续命时用它去重——
## 既不会重复建条目，也不会在链路上越积越多。

const LOCAL := 0
const GLOBAL := 1
const KIND_CIRCLE := 0
const KIND_RECT := 1

static var _items := {}
static var _next := 1
## 从链路收到过多少条特效（客户端诊断用；到货后寿命很短，看"当前数量"容易误判）
static var received := 0


static func clear() -> void:
	_items.clear()


static func count() -> int:
	return _items.size()


## 圆形（爆炸圈 / 冲击波）
static func blast(pos: Vector2, radius: float, color: Color, ttl := 0.12,
		scope := GLOBAL, key := 0) -> void:
	_push(key, KIND_CIRCLE, pos, 0.0, radius, Vector2.ZERO, color, ttl, scope)


## 矩形（激光 / 光束），`rot` 用节点的朝向，`size` 是长宽。
static func beam(pos: Vector2, rot: float, size: Vector2, color: Color, ttl := 0.15,
		scope := GLOBAL, key := 0) -> void:
	_push(key, KIND_RECT, pos, rot, 0.0, size, color, ttl, scope)


static func _push(key: int, kind: int, pos: Vector2, rot: float, radius: float,
		size: Vector2, color: Color, ttl: float, scope: int) -> void:
	if key <= 0:
		key = _next
		_next += 1
	_items[key] = {
		"key": key, "kind": kind, "pos": pos, "rot": rot,
		"radius": radius, "size": size, "color": color,
		"ttl": ttl, "scope": scope,
	}


static func step(delta: float) -> void:
	for k in _items.keys():
		var e: Dictionary = _items[k]
		e["ttl"] = float(e["ttl"]) - delta
		if float(e["ttl"]) <= 0.0:
			_items.erase(k)


static func alive() -> bool:
	return not _items.is_empty()


## 下行用：只带 GLOBAL 的活特效（本机可见的不占带宽）。
static func net_list() -> Array:
	var out: Array = []
	for k in _items.keys():
		var e: Dictionary = _items[k]
		if int(e["scope"]) == GLOBAL:
			out.append(e)
	return out


## 客户端：把服务端下发的特效并进来。同一个 key 直接覆盖（续命），不重复建。
static func apply_remote(list: Array) -> void:
	for e in list:
		if typeof(e) != TYPE_DICTIONARY:
			continue
		_items[int(e["key"])] = e
		received += 1


## 绘制入口（`net/fx_layer.gd` 调）：返回本机该画的全部条目（本地 + 全局）。
static func drawables() -> Array:
	return _items.values()
