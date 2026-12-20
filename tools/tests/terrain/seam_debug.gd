extends Node2D

## 临时诊断（A5c-补）：砖缝漏视线的定量实验，不进正式测试表。
## 用 a5c 真实墙几何（[-30,-200,60,400]，brick=40 → 2×10）喂 Perception.polygon()，
## 对比 overlap=0 与 overlap=2 的"逃逸射线"数量，并对每条逃逸射线
## 记录它与最近砖角的距离——验证/证伪"缝角穿线"机制。

const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

const WALL := Rect2(-30, -200, 60, 400)
const CELL := 40.0
const EYE := Vector2(-540, -140)   # 玩家出生点附近
const RADIUS := 1500.0             # player_demo vision（vehicles.json）

## 边界墙 + 砖墙 = 完整遮挡表（与游戏 nature_rects 同口径，ground 不建 blocker）。
const BOUNDS := [
	Rect2(-1600, -1200, 3200, 40),
	Rect2(-1600, 1160, 3200, 40),
	Rect2(-1600, -1160, 40, 2320),
	Rect2(1560, -1160, 40, 2320),
]


func _ready() -> void:
	for overlap in [0.0, 2.0]:
		for eye_off in [Vector2.ZERO, Vector2(0, 60), Vector2(0, -60), Vector2(80, 0), Vector2(-80, 0)]:
			_run(overlap, EYE + eye_off)
	get_tree().quit(0)


func _run(overlap: float, eye: Vector2) -> void:
	var bricks: Array = TerrainRulesScript.wall_bricks(WALL, CELL, overlap)
	var corners: PackedVector2Array = PackedVector2Array()
	var segs: Array = []
	for b in bricks:
		var r: Rect2 = b
		corners.append(r.position)
		corners.append(Vector2(r.end.x, r.position.y))
		corners.append(r.end)
		corners.append(Vector2(r.position.x, r.end.y))
		segs.append_array(PerceptionScript.rect_segments(r))
	for rb in BOUNDS:
		segs.append_array(PerceptionScript.rect_segments(rb))
	var p = PerceptionScript.new()
	p.set_segments(segs)
	# 与游戏同口径：方向性视野，facing 朝东（墙的方向）
	var poly: PackedVector2Array = p.polygon(eye, RADIUS, Vector2(1, 0))
	var escaped := 0
	var report := ""
	for v in poly:
		var d: Vector2 = v - eye
		var dist := d.length()
		# 方向性 reach：与 polygon() 同公式，背面/侧面顶点本来就近，不算逃逸
		var cos_t := cos(atan2(d.y, d.x))  # facing 东 → face_ang=0
		var reach := RADIUS * (0.2 + 0.8 * pow((1.0 + cos_t) * 0.5, 1.5))
		if dist < reach - 0.5:
			continue
		if not _ray_crosses_rect(eye, d / dist, WALL):
			continue
		escaped += 1
		if escaped <= 6:
			var best_d := INF
			var best_c := Vector2.ZERO
			for c in corners:
				var cd := _ray_point_dist(eye, d / dist, c)
				if cd < best_d:
					best_d = cd
					best_c = c
			report += "\n  逃逸@角%.3f rad reach=%.0f 穿墙点x=%.1f 离最近砖角%.4fpx(角%s)" \
				% [atan2(d.y, d.x), reach, _cross_x(eye, d / dist), best_d, str(best_c)]
	print("[seam] overlap=%.0f eye=%s 顶点=%d 逃逸=%d%s" \
		% [overlap, str(eye), poly.size(), escaped, report])


## 射线（origin, dir 单位向量）是否与 rect 相交（slab 法，origin 在 rect 外）。
func _ray_crosses_rect(o: Vector2, d: Vector2, r: Rect2) -> bool:
	if r.has_point(o):
		return true
	var tmin := -INF
	var tmax := INF
	for axis in 2:
		var o_c := o.x if axis == 0 else o.y
		var d_c := d.x if axis == 0 else d.y
		var lo := r.position.x if axis == 0 else r.position.y
		var hi := r.end.x if axis == 0 else r.end.y
		if absf(d_c) < 0.0000001:
			if o_c < lo or o_c > hi:
				return false
		else:
			var t1 := (lo - o_c) / d_c
			var t2 := (hi - o_c) / d_c
			if t1 > t2:
				var tmp := t1
				t1 = t2
				t2 = tmp
			tmin = maxf(tmin, t1)
			tmax = minf(tmax, t2)
			if tmin > tmax or tmax < 0.0:
				return false
	return tmax > 0.0


## 点到射线（origin, 单位 dir，t>=0）的垂距。
func _ray_point_dist(o: Vector2, d: Vector2, p: Vector2) -> float:
	var v := p - o
	var t := v.dot(d)
	if t < 0.0:
		return v.length()
	return sqrt(maxf(v.length_squared() - t * t, 0.0))


## 射线穿过墙体 x 范围时的 x（诊断用，墙在竖直方向长）。
func _cross_x(o: Vector2, d: Vector2) -> float:
	if absf(d.x) < 0.0000001:
		return o.x
	var t := (0.0 - o.x) / d.x  # 墙中线 x=0
	return o.x + d.x * t
