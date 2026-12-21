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

	## area 的包围盒（懒算一次）。area 只在加载/构造期赋值，之后只读，
	## 缓存安全；宽相位剔除的地基——每条视线射线、每次点查询都先过它，
	## 不沾边的层连 is_point_in_polygon 都不用碰（2026-12-21 性能批）。
	var _aabb := Rect2()
	var _aabb_done := false

	func aabb() -> Rect2:
		if not _aabb_done:
			if area.is_empty():
				_aabb = Rect2()
			else:
				var lo := area[0]
				var hi := lo
				for i in range(1, area.size()):
					var v := area[i]
					lo = lo.min(v)
					hi = hi.max(v)
				_aabb = Rect2(lo, hi - lo)
			_aabb_done = true
		return _aabb

	func covers(p: Vector2) -> bool:
		if area.is_empty():
			return true
		# AABB 快筛：p 连包围盒（外扩边界带）都不沾 → 必不覆盖。
		# 大地图上绝大多数点查询与绝大多数层无关，这一条先把
		# is_point_in_polygon + 逐边距离检查整个跳掉。
		if not aabb().grow(BORDER_EPS).has_point(p):
			return false
		if Geometry2D.is_point_in_polygon(p, area):
			return true
		return _on_border(p)

	## 边界带（2026-12-21 眼高塌陷修复）。原始设计：视线高度 = 车中心点
	## 的地面高度 + 底盘身高加成——判据必须精确取车心点，因此边界点上
	## height_at 返回 0 就是实现 bug：is_point_in_polygon 对恰在边上的
	## 点返回值不确定（Godot 实现定义），而载具车心恰停在层边界线上是
	## 常态（坡与台地衔接处）。含边界带 BORDER_EPS 即视为覆盖，height_at
	## 按该层闭式解取值。0.5px 远小于任何游戏尺度，不改变实际几何。
	const BORDER_EPS := 0.5

	func _on_border(p: Vector2) -> bool:
		var n := area.size()
		var e2 := BORDER_EPS * BORDER_EPS
		for i in n:
			var a := area[i]
			var v: Vector2 = area[(i + 1) % n] - a
			var l2 := v.length_squared()
			if l2 < 1e-9:
				continue
			var t := clampf((p - a).dot(v) / l2, 0.0, 1.0)
			if p.distance_squared_to(a + v * t) <= e2:
				return true
		return false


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
	return height_in_layer(_top_layer_with(p, "height"), p)


## p 处的最上层高度层（层对象本身，扫线分段专用）。
## 独立点的地面高度请用 height_at；LOS 扫线把视线切成段后，每段的
## 归属由段中点决定（段内无边界穿过 → 顶层不变），段端点的高度必须
## 用 height_in_layer 向**所属层**取——端点跨在层边界上时（入射点/
## 出射点必然如此），全局点查询会被邻层的边界带劫持（如嵌在台层里的
## 凹坑把贴坑沿的台面点判成坑内 → 台面 180 被取成坑底 -40）。
func height_layer_at(p: Vector2):
	return _top_layer_with(p, "height")


## 指定层在 p 处的闭式解高度（不查归属，允许 p 在层边界带附近）。
func height_in_layer(layer, p: Vector2) -> float:
	if layer == null:
		return 0.0
	var h = layer.height
	# 常数高度（台地/矮台/墙）
	if h is float or h is int:
		return float(h)
	# 斜坡：t=clamp(dot(p−a,dir)/L,0,1)，高度=t·H（DESIGN §754-762，闭式解无采样）
	if h is Dictionary:
		return _ramp_height(h, p, layer.area)
	return 0.0


## 斜坡高度闭式解。dir 需为单位向量；L<=0 / 字段缺失视为无效斜坡，退化平地。
## 解析集中在这里：移动/观察/射击永远只调 height_at，不各自解释斜坡数据。
##
## side_falloff（用户 2026-12-21 拍板，路堤式侧坡，opt-in 默认 0 = 现状垂直侧崖）：
## 斜坡两条侧缘各向内生成 w 宽的横向过渡带，高度 = 纵向进度 t × 横向进度 f，
## 区域侧缘处 f=0（与平地齐平，无缝衔接）。横向进度从层多边形沿侧向的
## 投影范围推出——任意多边形斜坡都成立，不只矩形。
## 语义影响：
##   * 观察：侧缘不再垂直切下，眼高能望进过渡带（楔面比崖顶矮）；
##   * 移动：侧向爬坡的 Δ ≈ H/w×探测距离，w 足够大（>0.37·H）时是低档缓坡，
##     与 B6 判决自然兼容——能看透的侧面也爬得上去，视觉与移动语义统一；
##   * 视线精确性：过渡带内高度是纵向×横向两个线性函数的乘积（双线性），
##     "段内端点比较即精确解"的前提（段内高度线性）在带内退化为近似——
##     楔面本身平缓，误差只有几个像素，崖壁（视线挡的主体）不受影响。
func _ramp_height(r: Dictionary, p: Vector2, area: PackedVector2Array) -> float:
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
	var h := t * H
	# 侧向过渡：横向坐标 s = (p−a)·n，n 为 dir 的侧向法线；过渡带从两侧边缘
	# 各向内 w 宽，f 从 0 升到 1；两侧带互相重叠时取较小者（中央必达全高）。
	var w := float(r.get("side_falloff", 0.0))
	if w <= 0.0 or area.size() < 3:
		return h
	var n := Vector2(-d.y, d.x)
	var s := (p - a).dot(n)
	var s_min := INF
	var s_max := -INF
	for v in area:
		var sv: float = (Vector2(v) - a).dot(n)
		s_min = minf(s_min, sv)
		s_max = maxf(s_max, sv)
	var f0 := clampf((s - s_min) / w, 0.0, 1.0)
	var f1 := clampf((s_max - s) / w, 0.0, 1.0)
	return h * minf(f0, f1)
