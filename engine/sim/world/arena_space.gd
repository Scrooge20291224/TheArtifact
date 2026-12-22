extends RefCounted

## 战术关的空间尺度（DESIGN §25.12 / §25.14）：**一处定义，别再各写一遍**。
##
## 为什么需要这个文件：`±1500` 与「一格 = 3000 px」这一件事原来散在四处——
## `strike_plan.ARENA_BOUNDS`、`level_phase.DEFAULT_BOUNDS`、`player_fleet.PX_PER_CELL`、
## 以及 `level_loader` 从地形区域里自己合并出来的一份。四处只要有一处漂移，
## 症状是"落点看着合法、车却压在墙上"这种难查的错。
##
## 两条口径（**不要混**）：
##   * `BOUNDS` = 边界墙**内沿**圈起来的可行场地。所有"能不能摆在这里"的判定都以它为准。
##     拿外沿（地图区域含边界墙厚度，±1560）当场地会让"内缩 70 px"的合法区
##     反而压进边界墙里 10 px——巨型载具落下就卡住，这正是实测那一类 bug 的来源。
##   * `CELL` = 一格的长度 = 场地宽度。战略图"一格 = 一个战术关"就是这一条派生的。
##
## 为什么 `inner_bounds()` 要调用方把"哪些是边界墙"挑出来：
## 材质 id 是内容层的词（`wall_boundary`），引擎不认它；这里只做几何。

## 一格 = 一个战术关的墙到墙内沿
const CELL := 3000.0
## 可行场地（边界墙内沿）
const BOUNDS := Rect2(-1500.0, -1500.0, CELL, CELL)


## 像素 → 格（战略图速度、燃料都按这条换算）
static func world_to_cells(px: float) -> float:
	return px / CELL


## 格 → 像素
static func cells_to_world(cells: float) -> float:
	return cells * CELL


## 从地形区域表算**可行场地**（边界墙内沿）。
##
## `regions` = 关卡/地图的完整区域表（含地面、内墙）；`boundaries` = 其中**场地边界墙**
## 的那些条目（由内容层按材质挑出来传进来）。
## 算法：先取所有区域的外接矩形，再按"贴着外沿、且横穿整条边"的边界墙往里收一圈。
## 找不到边界墙条目时返回外接矩形——老存档 / 自定义地图的兜底，行为与改动前一致。
static func inner_bounds(regions: Array, boundaries: Array) -> Rect2:
	var outer := Rect2()
	var has := false
	for r in regions:
		if not (r is Dictionary):
			continue
		var rect := _rect(r.get("rect", []))
		if rect.size.x <= 0.0 or rect.size.y <= 0.0:
			continue
		outer = rect if not has else outer.merge(rect)
		has = true
	if not has:
		return Rect2()
	var lo := outer.position
	var hi := outer.end
	for r in boundaries:
		if not (r is Dictionary):
			continue
		var b := _rect(r.get("rect", []))
		if b.size.x <= 0.0 or b.size.y <= 0.0:
			continue
		# 横穿整条上/下沿的墙收 y；竖穿整条左/右沿的墙收 x。斜着压角的不动（会让场地变窄得离谱）。
		if b.size.x >= outer.size.x - 0.5:
			if b.position.y <= outer.position.y + 0.5:
				lo.y = maxf(lo.y, b.end.y)
			if b.end.y >= outer.end.y - 0.5:
				hi.y = minf(hi.y, b.position.y)
		if b.size.y >= outer.size.y - 0.5:
			if b.position.x <= outer.position.x + 0.5:
				lo.x = maxf(lo.x, b.end.x)
			if b.end.x >= outer.end.x - 0.5:
				hi.x = minf(hi.x, b.position.x)
	if hi.x <= lo.x or hi.y <= lo.y:
		return outer
	return Rect2(lo, hi - lo)


## [x, y, 宽, 高] → Rect2
static func _rect(raw) -> Rect2:
	if raw is Array and (raw as Array).size() >= 4:
		return Rect2(float(raw[0]), float(raw[1]), float(raw[2]), float(raw[3]))
	return Rect2()
