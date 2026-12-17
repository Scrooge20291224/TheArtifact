extends RefCounted

## 「账本 / 快照条目」→ 场上装配体（DESIGN §25.15 / §26.12）：**只有这一条路**。
##
## 两条来源同形，都是 `PlayerFleet.to_specs()` 认的那一份
## `{kind, base, npc, blueprint, fleet_id, faction, modules:[模块行...]}`：
##   * 关卡副本里的 `loose`（上一趟丢在这一格、或打剩下半残的车）→ `LevelLoader`；
##   * 出击编队（舰队账本里这一趟带下场的车）→ `arena._spawn_escort`。
##
## 以前这两处各写一遍，于是同一条规则总有一边漏掉：
##   1. `hull` 要走甲板层 + 补母舰 meta（漏了 → 母舰盖住玩家 / 舰桥接管不了 / 滚轮缩放失效）；
##   2. 逐块还原 `hp` / 状态 / 残骸血（漏了 → 打残的车再进来是满血，或"残骸自己修好了"）；
##   3. 结果得进 `assemblies`（漏了 → 不 step、不进可夺取候选表）。
## 现在这些只在这里：**要一台"按模块行摊开"的载具，就调 `spawn()`**。
##
## 不在本文件的两件事（因为两条来源的需求不同）：
##   * **摆在哪**：关卡片给 `pos/rot`；出击编队由布场导演给落点、或按包围盒排开；
##   * **谁是它的"主人"**：关卡记进 `level_load.loose`，编队记进账本 id —— 都是调用方的事。

const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const Mothership = preload("res://game/prefabs/mothership.gd")
const DrawLayers = preload("res://engine/view/draw_layers.gd")


## 摊一台出来。返回 `{asm, kind, base, npc, blueprint, fleet_id, faction, hull}`；
## 摊不出来（没有模块快照 / 没有 bake）返回 `{}`。
##
## `placement` 的 `modules` 就是**模块行本身**（不是蓝图），所以改装件、损伤、残骸状态
## 全都原样回来——这也正是它区别于"按 npcs.json 预制件重建"的地方。
static func spawn(bake, placement: Dictionary, faction := int(Types.Faction.PLAYER)) -> Dictionary:
	if bake == null or placement.is_empty():
		return {}
	var specs: Array = PlayerFleet.to_specs(placement)
	if specs.is_empty():
		push_error("[fleet] 摊不出规格（kind=%s base=%s），跳过" % [
			String(placement.get("kind", "")), String(placement.get("base", ""))])
		return {}
	for s in specs:
		if s is Dictionary:
			(s as Dictionary)["faction"] = faction
	var asm = bake.spawn_component(specs)
	if asm == null:
		return {}
	var kind := String(placement.get("kind", "npc"))
	var base := String(placement.get("base", ""))
	var is_hull := kind == "hull"
	if is_hull:
		# 运输舰是甲板：按层级表压到载具**下面**。用层号而不是"谁先 add_child"，
		# 生成顺序怎么变都不会再盖住玩家（重进这一格时船是在玩家车之后生成的）。
		DrawLayers.apply(asm, DrawLayers.HULL)
		# 船级许可（§25.17）：drivable / out_of_bounds / vision_radius。
		# 这条路不走 `Mothership.spawn`，不补 meta 就配不上对、舰桥接管不了。
		Mothership.apply_meta_by_id(asm, base)
	# 损伤 / 打瘫状态：与装配间预览共用 `PlayerFleet.apply_rows`（按"定义 + 位姿"配对，
	# 不怕 `as_prefab` 把核心挪到第一位）。
	PlayerFleet.apply_rows(asm, placement.get("modules", []))
	asm.refresh_after_damage()
	return {
		"asm": asm, "kind": kind, "base": base,
		"npc": String(placement.get("npc", "")),
		"blueprint": String(placement.get("blueprint", "")),
		"fleet_id": String(placement.get("fleet_id", "")),
		"faction": faction, "hull": is_hull,
	}
