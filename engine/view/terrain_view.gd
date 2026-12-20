extends RefCounted

## 地形高度视觉层（俯视视觉语言）。
##
## 为什么需要它：DESIGN「地形高度三块」把移动/观察/射击判据写全了，
## 却漏了"玩家怎么看见高度"——没有视觉，高地压制/断崖/坡向全是死数据，
## 玩家无从判断。本组件补上这一层，且严格只消费一个原语 nature.height_at(p)：
## 不认识 NatureStack 内部、不解释斜坡数据、不改任何物理规则。
## 任何提供高度的关卡自动可见；平地关卡（全 0）一行都不画，零视觉变化。
##
## 三种视觉（全部由 height_at 采样导出，不是各写一套）：
##   色带   —— 低冷高暖、半透明叠在地面上，一眼看出高低分布
##   等高线 —— 每 CONTOUR_INTERVAL 高度一条，线密=坡陡
##   崖线   —— 相邻采样点高差超阈值，描边标出断崖（能上/不能上的边界）
##
## 采样结果缓存：地形静态时零每帧开销。动态地形（可损墙塌了、升降平台）
## 改完高度后调 invalidate()，下一帧重新采样即可——消费者不用改。

const GRID_RANGE := 1600.0
## 采样步长：40px 一格，斜坡 L=600 有 15 段，等高线足够平滑
const STEP := 40.0
## 等高线间隔（高度单位），固定值便于玩家数线判断坡度
const CONTOUR_INTERVAL := 20.0
## 相邻格高差超过此值即判为崖线
const CLIFF_DELTA := 18.0

var _cols := 0
var _rows := 0
var _origin := Vector2(-GRID_RANGE, -GRID_RANGE)
var _h := PackedFloat32Array()
var _max_h := 0.0
var _dirty := true

## 地形高度变了（可损墙塌陷 / 动态平台）→ 下一帧重采样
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
	var band_lo := Color(0.12, 0.38, 0.72, 0.22)
	var band_hi := Color(0.98, 0.42, 0.12, 0.44)
	var contour_col := Color(1.0, 1.0, 0.82, 0.60)
	var cliff_col := Color(1.0, 0.30, 0.18, 0.90)
	for iy in _rows - 1:
		for ix in _cols - 1:
			var h := _at(ix, iy)
			var p := _origin + Vector2(ix * STEP, iy * STEP)
			if h > 0.01:
				var t := clampf(h / _max_h, 0.0, 1.0)
				c.draw_rect(Rect2(p, Vector2(STEP, STEP)), band_lo.lerp(band_hi, t), true)
			var hr := _at(ix + 1, iy)
			var hd := _at(ix, iy + 1)
			# 等高线：跨越整数等高层的格子边界画细线
			if floori(h / CONTOUR_INTERVAL) != floori(hr / CONTOUR_INTERVAL):
				c.draw_line(p + Vector2(STEP, 0.0), p + Vector2(STEP, STEP), contour_col, 1.5)
			if floori(h / CONTOUR_INTERVAL) != floori(hd / CONTOUR_INTERVAL):
				c.draw_line(p + Vector2(0.0, STEP), p + Vector2(STEP, STEP), contour_col, 1.5)
			# 崖线：高差突变画粗描边
			if absf(hr - h) >= CLIFF_DELTA:
				c.draw_line(p + Vector2(STEP, 0.0), p + Vector2(STEP, STEP), cliff_col, 3.0)
			if absf(hd - h) >= CLIFF_DELTA:
				c.draw_line(p + Vector2(0.0, STEP), p + Vector2(STEP, STEP), cliff_col, 3.0)
