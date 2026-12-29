class_name NatureStack
extends RefCounted

const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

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
	## 三种形态：常数（float/int）= 台地/矮台；Dictionary = 斜坡描述（见 _ramp_height）；
	## Callable(p) = 逐点闭式高度（墙区域：砖块感知，墙=地形子类 2026-12-22 用户定）。
	## 用 Variant 承载三种形态，解析集中在 height_at，查询方不关心是谁提供的。
	var height = null
	var area := PackedVector2Array()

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
		# is_point_in_polygon + 逐边距离检查整个跳过。
		# 无分配版（2026-12-22 性能批）：grow() 每次造新 Rect2，热点路径
		# （height_at 每帧数百次 × 每层一次）全是垃圾，手写成分比较。
		var ab := aabb()
		if p.x < ab.position.x - BORDER_EPS or p.x > ab.end.x + BORDER_EPS \
				or p.y < ab.position.y - BORDER_EPS or p.y > ab.end.y + BORDER_EPS:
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
## height_layers() 的缓存（2026-12-22 性能批）：LOS 扫线/黑幕端点射线每帧
## 都要拿这张表，逐次重建数组是纯浪费。层增删时失效。
var _height_layers_cache: Array = []
var _height_layers_dirty := true


func add_layer(layer: Layer) -> void:
	_layers.append(layer)
	_layers.sort_custom(func(a, b): return a.priority > b.priority)
	_height_layers_dirty = true
	_layer_grid_dirty = true
	_vert_bake_dirty = true


## 摘掉一层（可破坏墙塌了：它的阻挡层必须一起消失，否则会留下一堵看不见的墙）。
func remove_layer(layer: Layer) -> void:
	_layers.erase(layer)
	_height_layers_dirty = true
	_layer_grid_dirty = true
	_vert_bake_dirty = true


## 该点最上层的"有这一属性的层"；返回 null 表示没有任何层表达它。
## 层网格（2026-12-22 性能批）：height_at 每帧被预览采样/车探针/弹体判挡
## 调数百次，逐层 covers() 调用开销支配一切。层加载期定型（增删层置脏），
## 网格 cell → 层列表（_layers 已按 priority 降序，列表天然"顶层优先"）。
func _top_layer_with(p: Vector2, prop: String) -> Layer:
	if _layer_grid_dirty:
		_rebuild_layer_grid()
	var arr = _layer_grid.get(
		Vector2i(floori(p.x / REGION_GRID_CELL), floori(p.y / REGION_GRID_CELL)))
	if arr != null:
		for layer in arr:
			if layer.get(prop) == null:
				continue
			if layer.covers(p):
				return layer
	# 无 area 的层覆盖全图（covers 对空 area 恒真），不进网格，逐个兜底检查。
	for layer in _layer_grid_global:
		if layer.get(prop) == null:
			continue
		return layer
	return null


## 层网格：cell → 层列表（AABB 外扩 1px 覆盖的格子都登记）；空 area 层全图
## 覆盖，单独放 _layer_grid_global。与通行区域网格共用 REGION_GRID_CELL。
var _layer_grid := {}
var _layer_grid_global: Array = []
var _layer_grid_dirty := true


func _rebuild_layer_grid() -> void:
	_layer_grid.clear()
	_layer_grid_global.clear()
	for layer in _layers:
		var ab: Rect2 = layer.aabb()
		if layer.area.is_empty():
			_layer_grid_global.append(layer)
			continue
		var gab := ab.grow(1.0)
		var c0 := Vector2i(floori(gab.position.x / REGION_GRID_CELL),
			floori(gab.position.y / REGION_GRID_CELL))
		var c1 := Vector2i(floori(gab.end.x / REGION_GRID_CELL),
			floori(gab.end.y / REGION_GRID_CELL))
		for cx in range(c0.x, c1.x + 1):
			for cy in range(c0.y, c1.y + 1):
				var key := Vector2i(cx, cy)
				var arr = _layer_grid.get(key)
				if arr == null:
					arr = []
					_layer_grid[key] = arr
				arr.append(layer)
	_layer_grid_dirty = false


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
	if not _height_layers_dirty:
		return _height_layers_cache
	var out: Array = []
	for layer in _layers:
		if layer.height != null and not layer.area.is_empty():
			out.append(layer)
	_height_layers_cache = out
	_height_layers_dirty = false
	return out


## ---- 视线补射线烘焙表（2026-12-29 性能批）----
## Perception.rings 每次重算都逐层枚举顶点与坡折痕投补射线——层集合加载期
## 定型，逐帧重扫是纯浪费（探针实测：地形密集关这段 7-85µs，且随层数涨）。
## 塌砖只改高度不改几何（墙整层摘除才走 remove_layer），故失效纪律与
## height_layers 相同：add_layer / remove_layer 置脏，其余时刻只读。
var _vert_bake := PackedVector2Array()
var _crease_bake := PackedVector2Array()
var _vert_bake_dirty := true


## 顶点/折痕烘焙表：{"verts", "creases"}。按位置去重——共享顶点重复投的
## 补射线角度相同，Perception 端本就会被角度去重吸收，提前去重只省射线数。
func vision_bake() -> Dictionary:
	if _vert_bake_dirty:
		var seen := {}
		var vs := PackedVector2Array()
		var cs := PackedVector2Array()
		for layer in height_layers():
			for v in layer.area:
				if not seen.has(v):
					seen[v] = true
					vs.append(v)
			for cp in TerrainRulesScript.ramp_crease_points(layer):
				if not seen.has(cp):
					seen[cp] = true
					cs.append(cp)
		_vert_bake = vs
		_crease_bake = cs
		_vert_bake_dirty = false
	return {"verts": _vert_bake, "creases": _crease_bake}


## ---- 通行子区域（静态邻差模型，2026-12-22 用户定）----
## 通行判定数据彻底静态化：地形预分解成"Nature 与邻居"的子区域，每区域
## 带一个静态代表高度；通行 = 跨界两侧静态高度差分档（50/档）vs 底盘适应
## 档位，**不再采样载具所处点与进入点的连续高度差**（首触 Δ 制作废，状态机/
## 滞回/车心在层内特判全部退役——墙只存在于向上的边上，防嵌墙变结构保证）。
## 斜坡按自身线性结构自然分档：
##   * 纵向条（沿坡轴）：相对落差 = 目标条高 − 当前条高（梯度门控，能爬多陡）；
##   * 横向带（跨侧向）：绝对落差 = 带高 − 行进方向带外平地高（"斜坡侧面与
##     侧面平地的高度差超阈值的位置，不能从侧面进入"——瞭望坡东崖/楔面高段
##     从此结构性不可进，阶梯式爬顶也被横向绝对门控封死）。
## 消费方（装配体）每帧只做区域归属查询 + 档位比较，成本 O(探针×区域)。

## 条带目标边长。决定"梯度→档位"折算：陡坡被挡 ≈ 梯度×条宽 ≥ 150（3 档）。
## 75px：楔面横向 2高度/px → Δ150 全挡；南坡纵向 0.6/px → Δ45 全过；
## 瞭望坡纵向 0.72/px → Δ54 一档。（数值待拍，2026-12-22）
const PASS_STRIP := 75.0

class PassRegion:
	var layer: Layer           # 回指层
	var height := 0.0          # 静态代表高度（常数层=层高；条带=闭式解中心值）
	var band := -1             # 横向带序号（常数层 -1）；带间横向跨界走绝对门控
	var aabb := Rect2()
	var body: StaticBody2D = null  # 本区域的阻挡体（build 时建，装配体切例外）
	## 门控跳过标记（2026-12-29 收窄语义）：true = 车的档位门控跳过本区域，
	## 车辆阻挡走纯物理接触。现在只剩一种使用者——**无敌砖**（hp≤0，含场地
	## 边界）：不可破坏、无"打矮/打洞"概念，且母舰出界豁免（对边界砖的成对
	## 例外）不能被门控翻转动掉。可破坏砖不再标 no_climb（见 build_pass_regions）。
	var no_climb := false
	## 砖块区域的自有判定矩形：contains 不走 layer.covers（层面积是整面墙，
	## 砖只占一格）。非砖区域为空 Rect2（面积 0）。
	var own_rect := Rect2()
	## 可破坏砖回指（邻差模型局部更新锚点，2026-12-29 用户定）：非 null 时
	## 本区域代表高度跟随砖块现高（受损信号 → reg.height），塌砖时区域整体
	## 摘除——门控档位随伤害实时降档（打矮到一档内直接可爬），洞位即时放行。
	var brick = null
	# 斜坡条带专用（常数层不用）：
	var o := Vector2.ZERO      # 坡原点
	var d := Vector2.RIGHT     # 坡轴单位向量
	var n := Vector2.DOWN      # 侧向单位向量
	var t_range := Vector2.ZERO  # 纵向参数范围 [t0,t1]（×L 为弧长）
	var s_range := Vector2.ZERO  # 横向参数范围 [s0,s1]
	var poly := PackedVector2Array()  # 覆盖四角（世界系）
	## 两外侧平地高 [s 低侧, s 高侧]：从带中点沿侧向走出层后采样，
	## 横向绝对门控的基准（层外可能是别的层，height_at 自动取邻居）。
	var side_ground := Vector2.ZERO

	func contains(p: Vector2) -> bool:
		if not aabb.has_point(p):
			return false
		# 砖块区域走自有矩形（精确一格）；普通层区域走层覆盖 + 边界带。
		if own_rect.get_area() > 0.0:
			return own_rect.has_point(p)
		if band < 0:
			return layer.covers(p)
		var lp := p - o
		var t := lp.dot(d)
		if t < t_range.x or t > t_range.y:
			return false
		var s := lp.dot(n)
		if s < s_range.x or s > s_range.y:
			return false
		return layer.covers(p)


var pass_regions: Array = []

## 墙区域状态（WallRegion，一面墙一个）：高度层（Callable 逐点砖块高度）的
## 高度提供方。build_pass_regions 据此给每块砖生成 no_climb 通行区域
## （body = 砖块 NatureBlocker 本体，弹体射线判挡 / 车辆物理阻挡共用）。
var wall_regions: Array = []


func build_pass_regions(host: Node = null) -> void:
	pass_regions.clear()
	_brick_regions.clear()
	for layer in height_layers():
		# 墙层跳过常数/斜坡路径：墙的高度在 wall_regions 里按砖块展开（下同）。
		# 墙不是车能爬的地形（no_climb），砖块区域的 body 直接指 NatureBlocker，
		# 不建 LAYER_TERRAIN 体——避免弹体撞墙出现双碰撞体结算竞态。
		if layer.id == &"wall":
			continue
		var h = layer.height
		if h is float or h is int:
			var reg := PassRegion.new()
			reg.layer = layer
			reg.height = float(h)
			reg.aabb = layer.aabb()
			reg.poly = layer.area
			pass_regions.append(reg)
		elif h is Dictionary:
			pass_regions.append_array(_ramp_pass_regions(layer))
	# 墙砖 → 通行区域（墙=地形子类 2026-12-22；2026-12-29 可爬统一）：
	# 弹体与车用同一张 pass_regions 表、同一颗砖块本体当区域体——Godot 碰撞
	# 例外是**成对**的，车与弹各自管理自己与砖块的那一对，互不干扰：
	#   * 可破坏砖（destructible）：与地形同一套邻差门控（斜坡登顶；打矮到
	#     一档内直接可爬——代表高度随受损信号局部更新）；塌砖局部摘除区域
	#     （洞 = 车弹都放行）。
	#   * 无敌砖（hp≤0，含场地边界）：保持 no_climb 纯物理阻挡——不可破坏
	#     无"打矮/打洞"概念，且母舰出界豁免（对边界砖的成对例外）不能被
	#     门控翻转动掉。
	for wr in wall_regions:
		for b in wr.bricks:
			var br: Rect2 = b["rect"]
			var blk = b["blocker"]
			var reg2 := PassRegion.new()
			reg2.layer = wr.layer
			reg2.own_rect = br
			reg2.aabb = br
			reg2.poly = TerrainRulesScript.rect_poly(br)
			reg2.body = blk
			if blk != null and is_instance_valid(blk) and blk.destructible():
				reg2.height = blk.current_height()
				reg2.brick = blk
				_brick_regions[blk] = reg2
				blk.height_changed.connect(_on_brick_height_changed.bind(blk))
				blk.destroyed.connect(_on_brick_destroyed)
			else:
				reg2.no_climb = true
			pass_regions.append(reg2)
	_build_region_bodies(host)
	_rebuild_region_grid()


## 砖块区域登记（blocker → PassRegion）：受损/坍塌局部更新的查找表。
## build_pass_regions 建表时填充，砖块信号回调据此定位区域。
var _brick_regions := {}


## 邻差模型局部更新·受损（2026-12-29 用户定）：砖被打矮 → 该砖区域代表高度
## 跟随现高，门控档位随之下降——打矮到一档内直接可爬，无需重建任何表。
## 连接在 build_pass_regions（可破坏砖），信号由 NatureBlocker.take_damage 发。
func _on_brick_height_changed(new_height: float, blk) -> void:
	var reg = _brick_regions.get(blk)
	if reg != null:
		reg.height = new_height


## 邻差模型局部更新·坍塌：砖塌 = 洞（该点高度 0、阻挡体消失）→ 区域整体
## 摘除（pass_regions + 区域网格），车弹从此处放行。车辆/弹体侧以区域对象
## 为键的例外与门控记录，摘除后不再被遍历（两者都迭代 pass_regions 现表），
## 无需逐台清理；砖块本体释放即断接触。
func _on_brick_destroyed(blk) -> void:
	var reg = _brick_regions.get(blk)
	if reg == null:
		return
	_brick_regions.erase(blk)
	pass_regions.erase(reg)
	_remove_region_from_grid(reg)


## 从区域网格里摘掉一个区域（与 _rebuild_region_grid 同一套 cell 算法，
## 反向擦除）；空 cell 列表留着无害（region_at 空列表循环零次返回 null）。
func _remove_region_from_grid(reg) -> void:
	var ab: Rect2 = (reg as PassRegion).aabb.grow(1.0)
	var c0 := Vector2i(floori(ab.position.x / REGION_GRID_CELL),
		floori(ab.position.y / REGION_GRID_CELL))
	var c1 := Vector2i(floori(ab.end.x / REGION_GRID_CELL),
		floori(ab.end.y / REGION_GRID_CELL))
	for cx in range(c0.x, c1.x + 1):
		for cy in range(c0.y, c1.y + 1):
			var arr = _region_grid.get(Vector2i(cx, cy))
			if arr != null:
				arr.erase(reg)


## 斜坡 → 纵向段 × 横向带 的静态条带。横向带按侧向过渡结构切
## （走廊/楔面分界是 f 的折点），每带再按 PASS_STRIP 细分；纵向均分。
func _ramp_pass_regions(layer: Layer) -> Array:
	var out: Array = []
	var r: Dictionary = layer.height
	var a_arr: Array = r.get("a", [])
	var d_arr: Array = r.get("dir", [])
	if a_arr.size() < 2 or d_arr.size() < 2:
		return out
	var o := Vector2(float(a_arr[0]), float(a_arr[1]))
	var d := Vector2(float(d_arr[0]), float(d_arr[1])).normalized()
	var L := float(r.get("L", 0.0))
	if L <= 0.0:
		return out
	var w := float(r.get("side_falloff", 0.0))
	var n := Vector2(-d.y, d.x)
	var s_min := INF
	var s_max := -INF
	for v in layer.area:
		var sv: float = (Vector2(v) - o).dot(n)
		s_min = minf(s_min, sv)
		s_max = maxf(s_max, sv)
	var half := (s_max - s_min) * 0.5
	var breaks: Array = []
	if w > 0.0 and w < half:
		breaks = [s_min, s_min + w, s_max - w, s_max]
	else:
		breaks = [s_min, s_max]
	var bands: Array = []
	for i in breaks.size() - 1:
		var b0: float = breaks[i]
		var b1: float = breaks[i + 1]
		var nb := maxi(1, int(ceilf((b1 - b0) / PASS_STRIP)))
		for k in nb:
			bands.append(Vector2(
				b0 + (b1 - b0) * float(k) / float(nb),
				b0 + (b1 - b0) * float(k + 1) / float(nb)))
	var ns := maxi(1, int(ceilf(L / PASS_STRIP)))
	for bi in bands.size():
		var band: Vector2 = bands[bi]
		var s_c := (band.x + band.y) * 0.5
		for si in ns:
			var t0 := L * float(si) / float(ns)
			var t1 := L * float(si + 1) / float(ns)
			var reg := PassRegion.new()
			reg.layer = layer
			reg.band = bi
			reg.o = o
			reg.d = d
			reg.n = n
			reg.t_range = Vector2(t0, t1)
			reg.s_range = band
			reg.height = _ramp_height(r,
				o + d * ((t0 + t1) * 0.5) + n * s_c, layer.area)
			var c0 := o + d * t0 + n * band.x
			var c1 := o + d * t1 + n * band.x
			var c2 := o + d * t1 + n * band.y
			var c3 := o + d * t0 + n * band.y
			# 斜坡条带是**旋转矩形**（d/n 斜轴），不能走轴对齐 rect_poly。
			reg.poly = PackedVector2Array([c0, c1, c2, c3])
			reg.aabb = Rect2(c0, Vector2.ZERO)
			reg.aabb = reg.aabb.expand(c1).expand(c2).expand(c3)
			out.append(reg)
	for reg2 in out:
		reg2.side_ground = Vector2(
			_side_ground_height(layer, reg2, -1.0),
			_side_ground_height(layer, reg2, 1.0))
	return out


## 从条带中点沿侧向 dir_side 走出层（含边界带余量），采样层外第一点地面高。
## 走廊带要穿过同层楔面带才出界，步进循环天然处理。
func _side_ground_height(layer: Layer, reg, dir_side: float) -> float:
	var p: Vector2 = reg.o \
		+ reg.d * ((reg.t_range.x + reg.t_range.y) * 0.5) \
		+ reg.n * ((reg.s_range.x + reg.s_range.y) * 0.5)
	var step: Vector2 = reg.n * dir_side * 8.0
	for i in 512:
		p += step
		if not layer.covers(p):
			return height_at(p + step * 0.25)
	return 0.0


func region_at(p: Vector2):
	# 网格空间索引（2026-12-22 性能批）：车的 12 向环形探针 + 弹体 gated 检查
	# 每帧调十几次，线性扫 60+ 区域时 GDScript 属性访问开销支配一切。
	# 区域加载期定型（砖块塌了高度变、区域不消失），网格 build 一次够用。
	var arr = _region_grid.get(
		Vector2i(floori(p.x / REGION_GRID_CELL), floori(p.y / REGION_GRID_CELL)))
	if arr == null:
		return null
	for reg in arr:
		if reg.contains(p):
			return reg
	return null


## 通行区域网格：cell → 区域列表（区域 AABB 外扩 1px 覆盖的格子都登记，
## 盖住 contains 的边界带语义）。build_pass_regions 收齐区域后建一次。
const REGION_GRID_CELL := 256.0
var _region_grid := {}


func _rebuild_region_grid() -> void:
	_region_grid.clear()
	for reg in pass_regions:
		var ab: Rect2 = (reg as PassRegion).aabb.grow(1.0)
		var c0 := Vector2i(floori(ab.position.x / REGION_GRID_CELL),
			floori(ab.position.y / REGION_GRID_CELL))
		var c1 := Vector2i(floori(ab.end.x / REGION_GRID_CELL),
			floori(ab.end.y / REGION_GRID_CELL))
		for cx in range(c0.x, c1.x + 1):
			for cy in range(c0.y, c1.y + 1):
				var key := Vector2i(cx, cy)
				var arr = _region_grid.get(key)
				if arr == null:
					arr = []
					_region_grid[key] = arr
				arr.append(reg)


## 每区域一个阻挡体（B6 语义延续）：装配体默认全带例外（自由通行），
## 判定到"某区域入口边档超底盘适应档"只收**那个区域**的例外——
## 引擎接管阻挡时车体贴着该区域边缘滑动/转向/后退，其余方向不受牵连。
## LAYER_TERRAIN 独立成层：弹体掩码不含它（弹 vs 地形高度走曲射/直射判据）。
func _build_region_bodies(host: Node) -> void:
	for reg in pass_regions:
		# 墙砖区域（no_climb）自带 body = NatureBlocker 本体，不另建 TERRAIN 体。
		if reg.body != null:
			continue
		var tbody := StaticBody2D.new()
		tbody.collision_layer = Types.LAYER_TERRAIN
		tbody.collision_mask = 0
		var cpoly := CollisionPolygon2D.new()
		cpoly.polygon = reg.poly
		tbody.add_child(cpoly)
		if host != null:
			host.add_child(tbody)
		reg.body = tbody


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
	# 常数高度（台地/矮台）
	if h is float or h is int:
		return float(h)
	# 斜坡：t=clamp(dot(p−a,dir)/L,0,1)，高度=t·H（DESIGN §754-762，闭式解无采样）
	if h is Dictionary:
		return _ramp_height(h, p, layer.area)
	# 逐点闭式高度（墙区域，墙=地形子类）：Callable(p) → 砖块感知高度。
	# 塌掉的砖返回 0 = 墙上的洞，弹和车都能从洞里过（2026-12-22）。
	if h is Callable:
		return h.call(p)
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
