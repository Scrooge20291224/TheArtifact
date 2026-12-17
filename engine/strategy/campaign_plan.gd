extends RefCounted

## 战役进/出场的跨场景会话（DESIGN §25.16）：**只有战役模式用**。
##
## 两种模式的分工（用户口径）：
##   * **战役**：战略地图 ↔ 战术关卡，只能走**进出口 Nature**（EntryExitNature，四边自动生成）。
##     玩家进关选"最近的那条边"，出生在该边区内的**随机位置**；离开时记录"哪条边 + 沿边比例"，
##     回战略图后把玩家点放回这一格对应边、对应比例的位置（向格内缩一点点，仍在本格）。
##   * **自由任务 / 联机**：没有战略地图，玩家出生走 `PlayerSpawnNature`，与这里无关。
##
## 为什么和 `StrikePlan` 分开：导弹打击有自己的"目标点 / 弹头 / 等比例进场"，
## 玩家进关只有"哪一格、哪条边"。塞在一起会出现"玩家进关却带着弹头"这种脏状态。

const MODE_NONE := ""
const MODE_PLAYER := "player"

const EDGE_NORTH := &"north"
const EDGE_SOUTH := &"south"
const EDGE_WEST := &"west"
const EDGE_EAST := &"east"

static var mode := MODE_NONE
## 目标格（战略格坐标）
static var cell := Vector2i(-1, -1)
## 玩家进关时选的那条边（EDGE_*）
static var entry_edge := &""
## 玩家在这条边上的**等比例**位置（0..1）：和战略格里的位置对应，
## 和战略武器进场用同一套"等比例"口径（用户要求两者一致）。
static var entry_ratio := 0.5

## 本次出击带出去的载具（`PlayerFleet` 的 id，顺序即编队顺序）。
## **第一台必须带核**（它进场后是玩家主控车），其余无核有无线的随队：
## 一起出现在场上，但**不预先连接**，玩家进关后自己配对（§26.12，用户 2026-12-17 定）。
static var deploy_ids: Array = []

## 空投落点（§26.12 P4b）：载具 id → 装配体包围盒**中心**的世界坐标。
## 进关后不立刻摊开编队，而是先由玩家在地图上找地方（轮廓跟鼠标），
## 放下的记在这里；Enter 时才按它生成了。没落点的 = 这一程没上飞机，
## 从 `deploy_ids` 里剔掉（舰队账本一动不动）。
static var deploy_spots := {}

## 离开战术图时暂存的"从哪条边、哪个比例走的"，等战略图下次 `_ready` 取走
static var _pending := {}


static func is_active() -> bool:
	return mode != MODE_NONE


static func is_player() -> bool:
	return mode == MODE_PLAYER


static func clear() -> void:
	mode = MODE_NONE
	cell = Vector2i(-1, -1)
	entry_edge = &""
	entry_ratio = 0.5
	deploy_ids = []
	deploy_spots = {}


## 战略图按 Enter 进格：记下这一格、"最近的那条边"、以及在这条边上的等比例位置。
static func begin_player(p_cell: Vector2i, p_edge: StringName, p_ratio := 0.5) -> void:
	mode = MODE_PLAYER
	cell = p_cell
	entry_edge = p_edge
	entry_ratio = clampf(p_ratio, 0.0, 1.0)
	# 上一格留下的落点不能跟着进来：它属于另一张地图的坐标
	deploy_spots = {}


# ---------------------------------------------------------------- 空投布场

## 这一局进关后要不要先布场：**只有战役 + 编队里真有载具**才布。
## 自由任务 / 联机 / 编队为空的普通开局都不经过这一步（行为一字不变）。
static func needs_placement() -> bool:
	return mode == MODE_PLAYER and not deploy_ids.is_empty()


## 这台载具放下的位置（包围盒中心）；没放返回 `Vector2.INF`。
static func spot_of(id: String) -> Vector2:
	var p = deploy_spots.get(id, null)
	return p if p is Vector2 else Vector2.INF


## Enter 时按落点收编队：**没放下的从这一程剔掉**（等于本次不出击）。
## 账本一行不动——载具还在舰队里，下一格照样能带。
static func drop_unplaced() -> void:
	var keep: Array = []
	for id in deploy_ids:
		if deploy_spots.has(String(id)):
			keep.append(String(id))
	deploy_ids = keep


## 从进出口 Nature 离开：把"边 + 沿边比例"暂存起来，切回战略图时由它摆放玩家点。
static func finish_exit(p_cell: Vector2i, p_edge: StringName, ratio: float) -> void:
	mode = MODE_NONE
	cell = p_cell
	entry_edge = &""
	entry_ratio = 0.5
	_pending = {
		"cell": p_cell,
		"edge": p_edge,
		"ratio": clampf(ratio, 0.0, 1.0),
	}


## 战略图取走一次离场记录（取完即清，避免重复应用）。
static func take_exit() -> Dictionary:
	var d := _pending
	_pending = {}
	return d


static func edge_label(edge: StringName) -> String:
	match edge:
		EDGE_NORTH:
			return "上边"
		EDGE_SOUTH:
			return "下边"
		EDGE_WEST:
			return "左边"
		EDGE_EAST:
			return "右边"
	return String(edge)
