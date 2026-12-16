class_name StrategyGrid
extends RefCounted

## 战略地图的坐标与判定（DESIGN §25.12）：**纯函数，不认识场景、不建节点**。
##
## 只有这一套约定，场景与单测都照它：
##   * 位置是**连续坐标，单位 = 格**：`(2.35, 3.71)` = 第 2 列第 3 行里偏右下的一点。
##   * 格索引 = `floor(位置)`；格中心 = `格索引 + 0.5`。
##   * 战略武器射程 = 坐标**直线距离（圆）**，判定 = **落点所在格**。
##     （不是"格中心的距离"，也不是"先按格算再打"——射程永远是坐标，格只负责落在哪。）
##   * 位置钳制在地图内 `[0, cols] × [0, rows]`：贴边合法，越界拉回。
##
## 放在这里的理由：移动与射程判定必须能被单测直接调，不能藏在 `_draw` / `_process` 里。


## 位置 → 格索引。负数向下取整（`-0.1 → -1`），与"格 = 覆盖 [x, x+1)"一致。
static func cell_of(pos: Vector2) -> Vector2i:
	return Vector2i(floori(pos.x), floori(pos.y))


## 格索引 → 格中心（连续坐标）。
static func cell_center(cell: Vector2i) -> Vector2:
	return Vector2(cell.x + 0.5, cell.y + 0.5)


## 格是否在地图内。
static func in_bounds(cell: Vector2i, cols: int, rows: int) -> bool:
	return cell.x >= 0 and cell.y >= 0 and cell.x < cols and cell.y < rows


## 格钳进地图（取最近的有效格）。
static func clamp_cell(cell: Vector2i, cols: int, rows: int) -> Vector2i:
	return Vector2i(clampi(cell.x, 0, cols - 1), clampi(cell.y, 0, rows - 1))


## 位置钳进地图：上限是 cols/rows 本身（贴着右边线/下边线站是合法的）。
static func clamp_pos(pos: Vector2, cols: int, rows: int) -> Vector2:
	return Vector2(clampf(pos.x, 0.0, float(cols)), clampf(pos.y, 0.0, float(rows)))


## 走一步：方向先归一化（斜走不会更快），再钳进地图。
static func move(pos: Vector2, dir: Vector2, speed: float, delta: float,
		cols: int, rows: int) -> Vector2:
	if dir == Vector2.ZERO:
		return pos
	return clamp_pos(pos + dir.normalized() * speed * delta, cols, rows)


## 距四条格子边最近的那条边（战役进关选"从哪边进场"用）。
## 位置是格内连续坐标：`(2.1, 3.6)` 在格 (2,3) 里更靠左、略靠下。
static func nearest_edge(pos: Vector2, cell: Vector2i) -> StringName:
	var left := pos.x - float(cell.x)
	var right := float(cell.x + 1) - pos.x
	var top := pos.y - float(cell.y)
	var bottom := float(cell.y + 1) - pos.y
	var m := minf(minf(left, right), minf(top, bottom))
	if is_equal_approx(m, left):
		return &"west"
	if is_equal_approx(m, right):
		return &"east"
	if is_equal_approx(m, top):
		return &"north"
	return &"south"


## 离场回图：把玩家点放回这一格"对应边、对应比例"的位置，并向格内缩 `inset`。
## 缩一点点是为了"人到了这格边境但还没跨进下一格"（格按 `floor` 判定）。
static func edge_position(cell: Vector2i, edge: StringName, ratio: float, inset := 0.03) -> Vector2:
	var r := clampf(ratio, 0.0, 1.0)
	var c := Vector2(cell)
	match edge:
		&"west":
			return Vector2(c.x + inset, c.y + r)
		&"east":
			return Vector2(c.x + 1.0 - inset, c.y + r)
		&"north":
			return Vector2(c.x + r, c.y + inset)
		&"south":
			return Vector2(c.x + r, c.y + 1.0 - inset)
	return c + Vector2(0.5, 0.5)


## 玩家在这条边上的等比例位置（0..1）：东西边看 y，南北边看 x。
## 与战略武器进场"等比例"同一套口径（用户要求玩家和导弹一致）。
static func edge_ratio(pos: Vector2, cell: Vector2i, edge: StringName) -> float:
	var c := Vector2(cell)
	if edge == &"west" or edge == &"east":
		return clampf(pos.y - c.y, 0.0, 1.0)
	return clampf(pos.x - c.x, 0.0, 1.0)


## 射程判定：两点（格单位）的直线距离 ≤ 射程。边界算够得着。
static func in_range(from: Vector2, to: Vector2, r: float) -> bool:
	return from.distance_to(to) <= r + 1e-6


## 落点：够得着就是瞄准点；够不着沿直线截到射程边上（"打不了那么远"）。
static func landing_point(from: Vector2, aim: Vector2, r: float) -> Vector2:
	var d := aim - from
	if d.length() <= r:
		return aim
	return from + d.normalized() * r


## 判定格 = 落点所在格。落点先钳进地图，免得"打到图外"算出一个不存在的格。
static func landing_cell(from: Vector2, aim: Vector2, r: float,
		cols: int, rows: int) -> Vector2i:
	return cell_of(clamp_pos(landing_point(from, aim, r), cols, rows))


## 格 → 像素矩形。`origin` 是地图左上角在屏幕上的位置。
static func cell_rect(cell: Vector2i, cell_px: float, origin: Vector2 = Vector2.ZERO) -> Rect2:
	return Rect2(origin + Vector2(cell) * cell_px, Vector2(cell_px, cell_px))


## 连续坐标 → 像素。
static func to_px(pos: Vector2, cell_px: float, origin: Vector2 = Vector2.ZERO) -> Vector2:
	return origin + pos * cell_px


## 像素 → 连续坐标（格单位）。`cell_px <= 0` 时返回原点，调用方自己保底。
static func to_pos(px: Vector2, cell_px: float, origin: Vector2 = Vector2.ZERO) -> Vector2:
	if cell_px <= 0.0:
		return Vector2.ZERO
	return (px - origin) / cell_px
