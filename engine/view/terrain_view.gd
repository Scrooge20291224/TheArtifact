extends RefCounted

## 地形高度视觉层（俯视视觉语言）。
##
## 为什么需要它：DESIGN「地形高度三块」把移动/观察/射击判据写全了，
## 却漏了"玩家怎么看见高度"——没有视觉，高地压制/断崖/坡向全是死数据，
## 玩家无从判断。本组件补上这一层，且严格只消费两个原语：
##   nature.height_at(p)     —— 高度采样（唯一规则权威）
##   nature.height_layers()  —— 表达高度的层的精确区域（边界依据）
## 不认识 NatureStack 内部、不解释斜坡数据、不改任何物理规则。
## 任何提供高度的关卡自动可见；平地关卡（全 0）一行都不画，零视觉变化。
##
## 三种视觉（全部由高度查询导出，不是各写一套）：
##   色带   —— 低冷高暖、半透明叠在地面上，一眼看出高低分布
##   等高线 —— 每 CONTOUR_INTERVAL 高度一条，线密=坡陡
##   崖线   —— 高度层边缘内外高差超阈值处描边标出断崖（能上/不能上的边界）
##
## 为什么色带/崖线必须贴区域边界，不能按采样格整格涂：
## 采样网格与区域边界天然不对齐（墙东缘 x=52，采样格却铺到 x=80），
## 整格涂会把墙体色带涂出墙外——透过黑幕半透明渗出，玩家看到
## "砖缝漏光"（2026-12-20 实锤）。故色带取「采样格 ∩ 高度区域并集」，
## 崖线画在层边缘本身。
##
## 绘制分两步：_dirty 时烘焙指令缓存（几何裁剪只算一次），
## 每帧 draw_into 只重放缓存——静态地形每帧零几何开销。
## 动态地形（可损墙塌了、升降平台）改完高度后调 invalidate()，
## 下一帧重采样重烘焙——消费者不用改。

const GRID_RANGE := 1600.0
## 采样步长：40px 一格，斜坡 L=600 有 15 段，等高线足够平滑
const STEP := 40.0
## 等高线间隔（高度单位），固定值便于玩家数线判断坡度
const CONTOUR_INTERVAL := 20.0
## 层边缘内外高差超过此值即判为崖线
const CLIFF_DELTA := 18.0
## 崖线判定的边缘内外试探距离：必须小于砖块重叠宽度（2px 外扩），
## 否则相邻砖的边缘会被误判成断崖；重叠区让探头落在隔壁砖内、两侧同高
const EDGE_PROBE := 8.0

var _cols := 0
var _rows := 0
var _origin := Vector2(-GRID_RANGE, -GRID_RANGE)
var _h := PackedFloat32Array()
var _max_h := 0.0
var _dirty := true

## 烘焙产物（_dirty 时重算，每帧只重放）
var _union: Array = []          # 高度区域并集（PackedVector2Array 列表）
var _band_polys: Array = []     # [{poly: PackedVector2Array, col: Color}]
var _cliff_segs: Array = []     # [{a: Vector2, b: Vector2}]
var _contour_segs: Array = []   # [{a: Vector2, b: Vector2}]


## 地形高度变了（可损墙塌陷 / 动态平台）→ 下一帧重采样+重烘焙
func invalidate() -> void:
	_dirty = true


func _sample(nature) -> void:
	_cols = int(GRID_RANGE * 2.0 / STEP) + 1
	_rows = _cols
	_h = PackedFloat32Array()
	_h.resize(_cols * _rows)
	_max_h = 0.0
	for iy in _rows:
		for ix in _cols:
			var p := _origin + Vector2(ix * STEP, iy * STEP)
			var v := 0.0
			if nature != null:
				v = nature.height_at(p)
			_h[iy * _cols + ix] = v
			if v > _max_h:
				_max_h = v
	_dirty = false
	_bake(nature)


func _at(ix: int, iy: int) -> float:
	if ix < 0 or iy < 0 or ix >= _cols or iy >= _rows:
		return 0.0
	return _h[iy * _cols + ix]


## 把地形视觉画进 canvas。由 arena._draw() 在"地面之后、网格之前"调用，
## 保证顺序：地面贴图 → 色带 → 网格线 → 墙/载具（子节点）。
func draw_into(c: CanvasItem, nature) -> void:
	if _dirty:
		_sample(nature)
	if _max_h < 0.01:
		return  # 平地：整张图无高度，一行都不画
	for bp in _band_polys:
		c.draw_colored_polygon(bp["poly"], bp["col"])
	var contour_col := Color(1.0, 1.0, 0.82, 0.60)
	for s in _contour_segs:
		c.draw_line(s["a"], s["b"], contour_col, 1.5)
	var cliff_col := Color(1.0, 0.30, 0.18, 0.90)
	for s in _cliff_segs:
		c.draw_line(s["a"], s["b"], cliff_col, 3.0)


# ---------------------------------------------------------------- 烘焙

## 烘焙全部绘制指令。几何裁剪只发生在重采样后，每帧重放零几何开销。
func _bake(nature) -> void:
	_union = []
	_band_polys = []
	_cliff_segs = []
	_contour_segs = []
	if _max_h < 0.01 or nature == null:
		return
	var layers: Array = []
	if nature.has_method("height_layers"):
		layers = nature.height_layers()
	# 高度区域并集：重叠层先从已有并集挖掉自己再补入，
	# 保证重叠区色带只涂一次（半透明叠加不会变深）
	for layer in layers:
		var a: PackedVector2Array = layer.area
		var kept: Array = []
		for pg in _union:
			kept.append_array(Geometry2D.clip_polygons(pg, a))
		kept.append(a)
		_union = kept
	_bake_bands()
	_bake_cliffs(nature, layers)
	_bake_contours(nature)


## 色带：采样格 ∩ 高度区域并集。
## 格子四角都落在同一并集片内走整格快速路径；跨界格才做几何求交。
func _bake_bands() -> void:
	var band_lo := Color(0.12, 0.38, 0.72, 0.22)
	var band_hi := Color(0.98, 0.42, 0.12, 0.44)
	for iy in _rows - 1:
		for ix in _cols - 1:
			var h := _at(ix, iy)
			if h <= 0.01:
				continue
			var t := clampf(h / _max_h, 0.0, 1.0)
			var col := band_lo.lerp(band_hi, t)
			var cell := Rect2(_origin + Vector2(ix * STEP, iy * STEP), Vector2(STEP, STEP))
			var inside := false
			for pg in _union:
				if Geometry2D.is_point_in_polygon(cell.position, pg) \
						and Geometry2D.is_point_in_polygon(cell.end, pg) \
						and Geometry2D.is_point_in_polygon(cell.position + Vector2(STEP, 0.0), pg) \
						and Geometry2D.is_point_in_polygon(cell.position + Vector2(0.0, STEP), pg):
					_band_polys.append({"poly": _rect_poly(cell), "col": col})
					inside = true
					break
			if not inside:
				for pg in _union:
					for ip in Geometry2D.intersect_polygons(_rect_poly(cell), pg):
						_band_polys.append({"poly": ip, "col": col})


## 崖线：高度层边缘内外高差超阈值 → 沿该边描红。
## 画在层边缘的精确位置（墙缘/台地缘/坡顶缘），而非采样格边——
## 相邻砖共享边两侧同高不画，砖缝不产生视觉噪声；砖块塌了 invalidate
## 重烘焙，洞的边缘自动成为新崖线。
func _bake_cliffs(nature, layers: Array) -> void:
	for layer in layers:
		var area: PackedVector2Array = layer.area
		var n := area.size()
		for i in n:
			var a := area[i]
			var b := area[(i + 1) % n]
			var e := b - a
			if e.length() < 0.001:
				continue
			var m := (a + b) * 0.5
			var nrm := Vector2(-e.y, e.x) / e.length()
			var h1: float = nature.height_at(m + nrm * EDGE_PROBE)
			var h2: float = nature.height_at(m - nrm * EDGE_PROBE)
			if absf(h1 - h2) >= CLIFF_DELTA:
				_cliff_segs.append({"a": a, "b": b})


## 等高线：跨整数等高层的采样格边；两端都必须落在高度区域内——
## 区域边缘的量化假线裁掉（边界表达归崖线），坡内部的真线保留。
func _bake_contours(nature) -> void:
	for iy in _rows - 1:
		for ix in _cols - 1:
			var h := _at(ix, iy)
			var p := _origin + Vector2(ix * STEP, iy * STEP)
			var hr := _at(ix + 1, iy)
			var hd := _at(ix, iy + 1)
			if floori(h / CONTOUR_INTERVAL) != floori(hr / CONTOUR_INTERVAL):
				var a1 := p + Vector2(STEP, 0.0)
				var b1 := p + Vector2(STEP, STEP)
				if nature.height_at(a1) > 0.01 and nature.height_at(b1) > 0.01:
					_contour_segs.append({"a": a1, "b": b1})
			if floori(h / CONTOUR_INTERVAL) != floori(hd / CONTOUR_INTERVAL):
				var a2 := p + Vector2(0.0, STEP)
				var b2 := p + Vector2(STEP, STEP)
				if nature.height_at(a2) > 0.01 and nature.height_at(b2) > 0.01:
					_contour_segs.append({"a": a2, "b": b2})


static func _rect_poly(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([
		r.position,
		Vector2(r.end.x, r.position.y),
		r.end,
		Vector2(r.position.x, r.end.y),
	])
