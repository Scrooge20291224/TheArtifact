class_name NatureStack
extends RefCounted

## Nature overlay 覆盖层级：priority 越大越优先。
## 覆盖是**按属性独立**的：一层只覆盖它自己表达了的属性，
## 没表达的属性继续往下找"最上面一个有该属性的层"。
## 例：激光的伤害层叠在地面上，它没有 blocking 属性，所以不会改变通行。
## area 为空表示全图生效（PlainNature 底层）。

class Layer:
	var id: StringName = &""
	var priority := 0
	## 这些属性用 null 表示"本层不表达该属性"，查询时被跳过
	var blocking = null
	var friction_multiplier = null
	var damage_dps = null
	## 地形高度：与 blocking/friction 平级的通用属性（地形三块的地基）。
	## 数值 = 该区域地面高度；null = 本层不表达高度（查询时跳过）。
	## 两种形态：常数（float/int）= 台地/矮台/墙；Dictionary = 斜坡描述（见 _ramp_height）。
	## 用 Variant 承载两种形态，解析集中在 height_at，查询方不关心是谁提供的。
	var height = null
	var area := PackedVector2Array()
	## 高度区域的物理碰撞体（B6）：加载器建 StaticBody2D 时回填。
	## 消费者（装配体首触判决）用它切换碰撞例外——通过=例外在（自由通行），
	## 失败=例外移除（Godot 引擎接管阻挡）。纯数据层允许持有引擎对象引用；
	## 地形高度层是静态的，不随砖块摧毁而消失，引用生命周期与关卡同长。
	var body: StaticBody2D = null

	func covers(p: Vector2) -> bool:
		if area.is_empty():
			return true
		return Geometry2D.is_point_in_polygon(p, area)


var _layers: Array = []


func add_layer(layer: Layer) -> void:
	_layers.append(layer)
	_layers.sort_custom(func(a, b): return a.priority > b.priority)


## 摘掉一层（可破坏墙塌了：它的阻挡层必须一起消失，否则会留下一堵看不见的墙）。
func remove_layer(layer: Layer) -> void:
	_layers.erase(layer)


## 该点最上层的"有这一属性的层"；返回 null 表示没有任何层表达它。
func _top_layer_with(p: Vector2, prop: String) -> Layer:
	for layer in _layers:
		if layer.covers(p) and layer.get(prop) != null:
			return layer
	return null


## 该点最上层（不论属性），仅用于调试展示
func resolve_at(p: Vector2) -> Layer:
	for layer in _layers:
		if layer.covers(p):
			return layer
	return null


func friction_multiplier_at(p: Vector2) -> float:
	var layer := _top_layer_with(p, "friction_multiplier")
	return 1.0 if layer == null else float(layer.friction_multiplier)


## 通行由实体碰撞体承担；这个查询给"非实体阻挡区"和 AI 预留
func blocking_at(p: Vector2) -> bool:
	var layer := _top_layer_with(p, "blocking")
	return false if layer == null else bool(layer.blocking)


func damage_dps_at(p: Vector2) -> float:
	var layer := _top_layer_with(p, "damage_dps")
	return 0.0 if layer == null else float(layer.damage_dps)


## 表达高度的层列表（精确 area + height 原始描述）。
## 消费者（地形视觉层）用它把色带/崖线贴住真实区域边界——
## 采样网格与区域边界天然不对齐，整格涂色会把墙体色带涂出墙外
## （2026-12-20 "砖缝漏光"实锤）。返回层对象本身；消费者只读 area，
## 高度值一律走 height_at，不在本查询外解释斜坡/常数语义。
func height_layers() -> Array:
	var out: Array = []
	for layer in _layers:
		if layer.height != null and not layer.area.is_empty():
			out.append(layer)
	return out


## 地形高度查询 `terrain_height_at(p)`：该点地面高度。
## 没有任何层表达高度 → 0.0（平地退化，保证旧关卡零回归）。
## 这是地形三块的唯一原语：移动/观察/射击都读它。
func height_at(p: Vector2) -> float:
	var layer := _top_layer_with(p, "height")
	if layer == null:
		return 0.0
	var h = layer.height
	# 常数高度（台地/矮台/墙）
	if h is float or h is int:
		return float(h)
	# 斜坡：t=clamp(dot(p−a,dir)/L,0,1)，高度=t·H（DESIGN §754-762，闭式解无采样）
	if h is Dictionary:
		return _ramp_height(h, p)
	return 0.0


## 斜坡高度闭式解。dir 需为单位向量；L<=0 / 字段缺失视为无效斜坡，退化平地。
## 解析集中在这里：移动/观察/射击永远只调 height_at，不各自解释斜坡数据。
func _ramp_height(r: Dictionary, p: Vector2) -> float:
	if String(r.get("kind", "")) != "ramp":
		return 0.0
	var a_arr: Array = r.get("a", [])
	var d_arr: Array = r.get("dir", [])
	if a_arr.size() < 2 or d_arr.size() < 2:
		return 0.0
	var a := Vector2(float(a_arr[0]), float(a_arr[1]))
	var d := Vector2(float(d_arr[0]), float(d_arr[1]))
	var L := float(r.get("L", 0.0))
	var H := float(r.get("H", 0.0))
	if L <= 0.0:
		return 0.0
	var t := clampf((p - a).dot(d) / L, 0.0, 1.0)
	return t * H
