extends RefCounted

## 多边形"贴住"判据（唯一定义）：相交，或边到边最小间距 ≤ `TOUCH_EPS`。
##
## 谁在用：
##   * `BakeService._link_touching` —— 一局里造车 / 对接 / 从存档重建时的物理焊合；
##   * `BuildPlan` —— 装配界面里"没端口的件（炮塔 / 近防塔）能不能贴上去"。
##
## 两边必须是同一份：界面里能贴、进关卡却散架（或反过来）是灾难性的不一致。
## 端口（`ModuleDef.mated_xform`）只负责**精确对位**，接触才是"连接"的本体。

## 多近算"贴上"（px）。与旧 `BakeService` 里的 1.0 保持一致。
const TOUCH_EPS := 1.0


static func polys_touch(pa: PackedVector2Array, pb: PackedVector2Array) -> bool:
	if pa.size() < 3 or pb.size() < 3:
		return false
	if not Geometry2D.intersect_polygons(pa, pb).is_empty():
		return true
	return poly_distance(pa, pb) <= TOUCH_EPS


## 两个多边形的最小间距（顶点对边逐条求距离；顶点数很少，够用）。
static func poly_distance(pa: PackedVector2Array, pb: PackedVector2Array) -> float:
	var best := INF
	for i in pa.size():
		best = minf(best, point_poly_distance(pa[i], pb))
	for j in pb.size():
		best = minf(best, point_poly_distance(pb[j], pa))
	return best


static func point_poly_distance(p: Vector2, poly: PackedVector2Array) -> float:
	var best := INF
	var n := poly.size()
	for i in n:
		var q: Vector2 = Geometry2D.get_closest_point_to_segment(p, poly[i], poly[(i + 1) % n])
		best = minf(best, p.distance_to(q))
	return best
