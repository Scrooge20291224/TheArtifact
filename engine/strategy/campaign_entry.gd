extends RefCounted

## 战役进关（DESIGN §25.16 / §26.12）：**战略图上那一格被打开时，多出来的那套规则**。
##
## 为什么从 `level_loader` 里搬出来：加载器该干的事只有"数据 → 场上的东西"——
## 读关卡、铺地形、摆 NPC、恢复损伤。但之前它还夹着四段战役专属判断：
##   1. "这一关是不是战役副本"（拿 `ContentResolver.level_file()` 的路径前缀猜）；
##   2. 四边进出口区的生成（只有战役才有，且要和离场回写共用同一套边）；
##   3. 玩家从"最近那条边 + 沿边比例"进场（物理关里的出生点标记走不到这条路）；
##   4. 战役里老撤离点要不要跳过。
## 结果是：读加载器的人得先知道战役规则，才能看懂哪一行真正在加载关卡。
## 现在这四件事只在这里，加载器只问两句：`takes_player()` / `add_entry_zones()`。
##
## 与 `PlayerSpawnNature` 的分工：那块标记**只给位置**，是自由任务 / 联机的出生方式；
## 战役没有"关卡里写死的出生点"——出生点由"玩家从哪一格、哪条边进来"决定，
## 所以这里直接改 `host.player_assembly` 的位姿，不碰任何标记。
##
## 与 `CampaignPlan` 的分工：那是**这一趟的意图**（进哪一格、走哪条边、比例多少、带谁），
## 由战略图在切场景前写进去；这里只负责把它落到物理世界上。

const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
## 场地几何（边界墙内沿 / 一格多少 px）：引擎的口径，不是这里自己算的。
const ArenaSpace = preload("res://engine/sim/world/arena_space.gd")
## 四边进出口区（同一种 Nature，只是描的边不同；进出都走它）。
const EntryExitNatureScript = preload("res://game/prefabs/entry_exit_nature.gd")


## 这一关是不是"战役副本"（战略图生成的那一份）。自由任务 / 联机不满足。
##
## 判据是**产物目录前缀**：`StrategyLevelForge` 生成的关卡只落在 `user://strategy/levels/`。
## 这是目前唯一能区分"战役格"与"关卡文件"的标记（关卡 JSON 里的 `_strategy` 小节只作排查用，
## 玩家手改过也不会丢，但按目录判更直接）。
static func is_campaign() -> bool:
	return ContentResolver.level_file().begins_with(StrategyLevelForge.OUT_DIR + "/")


## 这一趟要不要"玩家从进出口进场"。
## 战役里点目标打巡航导弹（观瞄 / 打击）**不生成玩家**，所以只有"玩家进关"才算。
static func takes_player() -> bool:
	return is_campaign() and CampaignPlan.is_player()


## 战役：在场地四条边上自动生成进出口区（同一个类，只是描的边不同）。
## 出生与离场都按 `out["entry_zones"]`（边 → Nature）。
##
## `boundaries` 由调用方挑（材质 id 是内容层的词）；这里只要几何。
##
## 场地取**边界墙内沿**（`ArenaSpace.inner_bounds`），不是地图区域的外接矩形：
## 外接矩形含边界墙的厚度，按它算出来的"场地"比真正能站人的地方大一圈——
## 空投落点判定拿它内缩 70 px 之后反而压进墙里 10 px，巨型载具落下就卡住。
static func add_entry_zones(host, regions: Array, boundaries: Array, out: Dictionary) -> void:
	var bounds := ArenaSpace.inner_bounds(regions, boundaries)
	if bounds.size.x <= 0.0 or bounds.size.y <= 0.0:
		return
	var thick := clampf(minf(bounds.size.x, bounds.size.y) * 0.08, 90.0, 180.0)
	var specs := {
		CampaignPlan.EDGE_WEST: Rect2(bounds.position, Vector2(thick, bounds.size.y)),
		CampaignPlan.EDGE_EAST: Rect2(Vector2(bounds.end.x - thick, bounds.position.y),
			Vector2(thick, bounds.size.y)),
		CampaignPlan.EDGE_NORTH: Rect2(bounds.position, Vector2(bounds.size.x, thick)),
		CampaignPlan.EDGE_SOUTH: Rect2(Vector2(bounds.position.x, bounds.end.y - thick),
			Vector2(bounds.size.x, thick)),
	}
	var visual := {
		"fill": Color(0.16, 0.85, 0.78, 0.07),
		"border": Color(0.35, 0.95, 0.85, 0.50),
		"highlight": Color(0.50, 1.0, 0.90, 0.22),
	}
	var zones := {}
	for edge in specs.keys():
		var ev = EntryExitNatureScript.new()
		ev.setup_entry(host, specs[edge], visual, edge, bounds)
		host.add_child(ev)
		zones[edge] = ev
	out["entry_zones"] = zones
	out["arena_bounds"] = bounds
	print("[level] 战役进出口 4 个（边厚 %.0f，场地 %.0f×%.0f）"
		% [thick, bounds.size.x, bounds.size.y])


## 玩家站在"最近那条边"的进出口区里，**沿边位置与战略格等比例**（和战略武器同一口径），
## 深度取区中心，车头朝场地中心。
static func spawn_player(host, out: Dictionary) -> void:
	if not is_instance_valid(host.player_assembly):
		return
	var zone = (out.get("entry_zones", {}) as Dictionary).get(CampaignPlan.entry_edge, null)
	if zone == null or not is_instance_valid(zone):
		return
	var r: Rect2 = zone.rect
	var bounds: Rect2 = out.get("arena_bounds", r)
	var ratio := clampf(CampaignPlan.entry_ratio, 0.0, 1.0)
	var m := 24.0
	var p := r.get_center()
	match CampaignPlan.entry_edge:
		CampaignPlan.EDGE_WEST, CampaignPlan.EDGE_EAST:
			# 深度取区的**内侧**（靠场地里那一侧）：外侧压在边界墙里，会被物理推出去。
			var x := r.end.x - m if CampaignPlan.entry_edge == CampaignPlan.EDGE_WEST else r.position.x + m
			p = Vector2(x, clampf(bounds.position.y + ratio * bounds.size.y,
				bounds.position.y + m, bounds.end.y - m))
		_:
			var y := r.end.y - m if CampaignPlan.entry_edge == CampaignPlan.EDGE_NORTH else r.position.y + m
			p = Vector2(
				clampf(bounds.position.x + ratio * bounds.size.x,
					bounds.position.x + m, bounds.end.x - m),
				y)
	host.player_assembly.global_position = p
	host.player_assembly.rotation = (bounds.get_center() - p).angle()
	out["spawn"] = p
	out["spawn_consumed"] = false
	print("[campaign] 玩家从%s %.2f 处进场：出生在进出口区 %s" % [
		CampaignPlan.edge_label(CampaignPlan.entry_edge), ratio, str(p)])
