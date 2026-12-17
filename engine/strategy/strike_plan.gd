extends RefCounted

## 战略巡航导弹打击计划（DESIGN §25.14）：**跨场景的一次性会话对象**。
##
## 为什么不用关卡 JSON 传：目标点、进场方向、弹头都是"这一发"的临时状态，
## 不属于那一格的战术后勤（那一格以后还会被反复进入）。塞进关卡文件会把它污染成
## "每格只能打一次"，而且撤离/重开时还得清理。这里用 static，和战略图记玩家位置同一套做法。
##
## 三段生命周期：
##   targeting → 战略图选中某格，进关卡点目标（arena 里只做观瞄）
##   armed     → 点完目标回到战略图，**等着导弹飞过去**
##   strike    → 导弹到位、带着这份计划进关卡：从对应边界进场、对准目标点
##
## 坐标：战略图上目标点是"格内相对坐标" `target_uv ∈ [0,1]²`，
## 进关卡时按 `ARENA_BOUNDS` 线性映射成世界坐标。两边用同一张矩形，
## 所以"在哪里点的"和"导弹落在哪里"不会错位。

const ArenaSpace = preload("res://engine/sim/world/arena_space.gd")

## 战术关的可行场地（边界墙内沿）。**不要在别处再写一份**——真源在 `arena_space.gd`。
const ARENA_BOUNDS := ArenaSpace.BOUNDS
## 进场点离边界内沿的余量：贴边出生会正好压在边界墙里。
const ENTRY_INSET := 24.0
## 目标点在格内的可落范围：贴边会让导弹正好撞在边界墙上。
const UV_MIN := 0.02
const UV_MAX := 0.98

const MODE_NONE := ""
const MODE_TARGETING := "targeting"
const MODE_ARMED := "armed"
const MODE_STRIKE := "strike"

const WARHEAD_HE := "he"
const WARHEAD_NUKE := "nuke"

## 当前阶段（MODE_*）
static var mode := MODE_NONE
## 目标格（战略格坐标）
static var cell := Vector2i(-1, -1)
## 目标点（格内相对坐标）
static var target_uv := Vector2(0.5, 0.5)
## 进场方向（战略图上的飞行方向，单位向量）。关卡按 `-travel_dir` 那一侧边界进场。
static var travel_dir := Vector2.ZERO
## 弹头（WARHEAD_*）
static var warhead := WARHEAD_HE


static func is_active() -> bool:
	return mode != MODE_NONE


static func clear() -> void:
	mode = MODE_NONE
	cell = Vector2i(-1, -1)
	target_uv = Vector2(0.5, 0.5)
	travel_dir = Vector2.ZERO
	warhead = WARHEAD_HE


## 战略图点了某一格：进关卡点目标。
static func begin_targeting(p_cell: Vector2i, p_warhead := WARHEAD_HE) -> void:
	mode = MODE_TARGETING
	cell = p_cell
	target_uv = Vector2(0.5, 0.5)
	travel_dir = Vector2.ZERO
	warhead = p_warhead


## 关卡里点完目标：回战略图，等导弹飞过去。
static func set_target(uv: Vector2) -> void:
	target_uv = Vector2(
		clampf(uv.x, UV_MIN, UV_MAX),
		clampf(uv.y, UV_MIN, UV_MAX))
	mode = MODE_ARMED


## 导弹在战略图上飞到目标格：带方向进关卡。
static func begin_strike(dir: Vector2, p_warhead: String) -> void:
	travel_dir = dir.normalized() if dir.length() > 0.0001 else Vector2.LEFT
	warhead = p_warhead
	mode = MODE_STRIKE


## 目标点的世界坐标（在战术关里）。
static func target_world() -> Vector2:
	return world_from_uv(target_uv)


static func world_from_uv(uv: Vector2) -> Vector2:
	return ARENA_BOUNDS.position + ARENA_BOUNDS.size * uv


## 世界坐标 → 格内相对坐标（观瞄点选用），钳在 0..1。
static func uv_from_world(p: Vector2) -> Vector2:
	var uv := (p - ARENA_BOUNDS.position) / ARENA_BOUNDS.size
	return Vector2(clampf(uv.x, 0.0, 1.0), clampf(uv.y, 0.0, 1.0))


## 进场点：从目标点沿 `-dir` 反推到场地边界（内缩 `ENTRY_INSET`）。
## `dir` = 导弹的飞行方向，所以"从哪一侧飞进来"就是它来的那一侧。
static func entry_point(target: Vector2, dir: Vector2) -> Vector2:
	var r := ARENA_BOUNDS.grow(-ENTRY_INSET)
	var tgt := Vector2(
		clampf(target.x, r.position.x + 1.0, r.end.x - 1.0),
		clampf(target.y, r.position.y + 1.0, r.end.y - 1.0))
	var d := -dir
	if d.length() < 0.0001:
		d = Vector2.LEFT
	d = d.normalized()
	# 射线从矩形内部往外打：先碰到的那个边就是进场边
	var t := INF
	if absf(d.x) > 0.0001:
		var edge_x := r.end.x if d.x > 0.0 else r.position.x
		t = minf(t, (edge_x - tgt.x) / d.x)
	if absf(d.y) > 0.0001:
		var edge_y := r.end.y if d.y > 0.0 else r.position.y
		t = minf(t, (edge_y - tgt.y) / d.y)
	if not is_finite(t) or t < 0.0:
		return tgt
	# 等比例位置：沿边那个坐标取**目标点自己的**，而不是"射线打到哪算哪"
	# （斜着飞时射线会偏到角上，用户要的是同一条边的同比例位置）。
	var entry := tgt + d * t
	if absf(d.x) > absf(d.y):
		entry.y = tgt.y
	else:
		entry.x = tgt.x
	return entry


static func warhead_label(w := "") -> String:
	var key := w if not w.is_empty() else warhead
	return "核战斗部" if key == WARHEAD_NUKE else "常规战斗部"
