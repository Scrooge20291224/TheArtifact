extends RefCounted

## 舰队·**捕获结算**（DESIGN §25.17）：玩家离开战术图时，**逻辑链上接通的东西都跟着走**。
##
## 判据只有一条，就是引擎自己的归属权（`AssemblyBody.owner_root`）：
## 一块模块沿 `connected_by` 上溯、逐边校验导电（`conducts`），最终落到**玩家那颗核心**，
## 这块模块就归玩家；它所属的装配体就是被玩家捕获的载具。
## 于是下面这些情况全部自动成立，不需要给谁打"已捕获"标记：
##   * 打残后强行焊到玩家车上、还连在我这棵树里的件；
##   * U 配对过的无核件（母舰 / 无人平台）——配对把它的无线模块重挂到我这条链上；
##   * 被入侵链路牵着、但没被配对的东西**不算**（入侵只给读条，不改拓扑）。
## 链路一断（超距 / 无线模块被打瘫 / 那颗核心死了）就不算——这正是"捕获"该有的物理含义。
##
## **本文件不落盘**（§26.1 之后只有一个账本）：舰队资产全在 `PlayerFleet`
## （`user://strategy/player_fleet.json`），这里只是它的**入库入口**——
## 判"这一趟谁归玩家"、把这些人抄进账本、再把他们从这一格的副本里剔除。
## 以前这里还维护一份自己的 `ships` 数组并写 `fleet.json`，于是同一件事有两个真源：
## 恢复存档后"账本里有、fleet.json 里没有"（或反过来）会互相打脸。
## 旧 `fleet.json` 由 `PlayerFleet` 做**只读迁移**，本文件再也不碰它。
##
## 捕获过的装配体还要**从这一格的副本里剔除**（用户在 `host.get_meta("level_load")`
## 的记录上打 `captured`，由 `level_state.dump` 跳过），否则下次进同一格它还在原地。

const LevelState = preload("res://engine/strategy/level_state.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")


# ---------------------------------------------------------------- 捕获

## 本次进关里"归玩家"的装配体（不含玩家自己那台车）。
## 返回 `{ok, reason, core, bodies}`；`bodies` 是装配体数组。
static func captured(player_asm) -> Dictionary:
	if not is_instance_valid(player_asm):
		return {"ok": false, "reason": "没有玩家载具", "core": null, "bodies": []}
	var core = player_asm.control_core()
	if core == null:
		return {"ok": false, "reason": "玩家载具没有活跃核心", "core": null, "bodies": []}
	var bodies: Array = []
	for a in AssemblyBody._all_bodies:
		if not is_instance_valid(a) or a == player_asm or a.modules.is_empty():
			continue
		for m in a.modules:
			if not is_instance_valid(m) or not m.is_active():
				continue
			# 归属权 = 沿 connected_by 上溯到**我这颗**核心（逐边校验导电）
			if a.owner_root(m) == core:
				bodies.append(a)
				break
	return {"ok": true, "reason": "", "core": core, "bodies": bodies}


## 把本次捕获的载具记进舰队账本，并把它们从这一格的副本里剔除。
## 返回 `{ok, reason, count, ships}`。必须在 `level_state.dump` **之前**调用
## （`EntryExitNature` 就是在离场那一下先记、再切场景）。
static func record(host, cell: Vector2i) -> Dictionary:
	var res = host.get_meta(&"level_load", {})
	if not (res is Dictionary) or (res as Dictionary).is_empty():
		return {"ok": false, "reason": "没有加载记录（不是 LevelLoader 摆的场）", "count": 0, "ships": []}
	var player_asm = host.get("player_assembly")
	var cap := captured(player_asm)
	if not bool(cap["ok"]):
		return {"ok": false, "reason": String(cap["reason"]), "count": 0, "ships": []}
	var bodies: Array = cap["bodies"]
	if bodies.is_empty():
		return {"ok": true, "reason": "", "count": 0, "ships": []}

	var stamp := Time.get_datetime_string_from_system(true)
	var got: Array = []
	## 与 `got` 一一对应的活装配体：入库账本时要抄模块快照（含损伤）。
	var got_bodies: Array = []
	# npcs / hulls / loose 三类记录形状不完全一样，但都带 `asm`，走同一条路：
	#   npcs / hulls = 关卡模板摆的东西（placement 已在记录里）；
	#   loose        = 从外面带进这一格、模板里没有的装配体（出击编队随队生成的车）。
	#                  它本身就是一份 `PlayerFleet` 快照，补一份 placement 才符合舰队记录的形状。
	for key in ["npcs", "hulls", "loose"]:
		for rec in res.get(key, []):
			if not (rec is Dictionary):
				continue
			var asm = rec.get("asm", null)
			if not is_instance_valid(asm) or not bodies.has(asm):
				continue
			var raw_placement = rec.get("placement", {})
			if key == "loose":
				raw_placement = {
					"kind": String(rec.get("kind", "npc")),
					"base": String(rec.get("base", "")),
					"npc": String(rec.get("npc", "")),
					"blueprint": String(rec.get("blueprint", "")),
				}
			var placement := _placement_of(asm, raw_placement)
			if placement.is_empty():
				continue
			# 从这一格的副本里剔除：`level_state.dump` 见到这条就不写回
			rec["captured"] = true
			var kind := "npc" if key == "npcs" else "hull"
			if key == "loose":
				kind = String(rec.get("kind", "npc"))
			var base: String = String(rec.get("npc", "")) if kind == "npc" \
				else String(rec.get("blueprint", ""))
			# 编队带出来的车本来就有账本 id：沿用，别在"开走"时换一个身份
			var ship_id := String(rec.get("fleet_id", ""))
			if ship_id.is_empty():
				ship_id = "%s:%s@%d,%d" % [kind, base, cell.x, cell.y]
			got.append({
				"id": ship_id,
				"kind": kind,
				"npc": String(rec.get("npc", "")),
				"blueprint": String(rec.get("blueprint", "")),
				"cell": [cell.x, cell.y],
				"recorded_at": stamp,
				"placement": placement,
			})
			got_bodies.append(asm)
	for i in got.size():
		# 同一台车进账本（§26 P0）：活着的时候抄快照，之后算速度不再依赖场上
		PlayerFleet.import_ship(got[i], got_bodies[i])
	return {"ok": true, "reason": "", "count": got.size(), "ships": got}


## 反向结算（§26.12，用户 2026-12-17 定）：**带出去、没带回来**的编队载具留给这一格。
##
## `record()` 打不上 `captured` 的 `loose` 条目，说明离场那一刻它并不在玩家链路里
## （没配对、没开走、也没被焊到玩家车上）——那它就只是这一格里的普通 Artifact：
## 资产留在副本里（`level_state` 会写回位置与损伤），**账本里那条必须删掉**。
## 不删的话会出现"丢在关卡里却跟着回舰队、下次还能从舰队带出来"的幽灵载具。
## 返回被移除的 id 列表（日志/测试用）。
static func release_left(host) -> Array:
	var res = host.get_meta(&"level_load", null)
	if not (res is Dictionary):
		return []
	var out: Array = []
	for rec in (res as Dictionary).get("loose", []):
		if not (rec is Dictionary):
			continue
		if bool((rec as Dictionary).get("captured", false)):
			continue  # 已经开走：账本留着它
		var id := String((rec as Dictionary).get("fleet_id", ""))
		if id.is_empty():
			continue
		if PlayerFleet.remove(id):
			out.append(id)
	return out


## 玩家自己那台车也回写账本（与捕获同一份快照口径，§25.15 / §26.12）。
##
## 离场那一刻场上那台车 = 出厂快照 + 这一局加装/拆掉的模块（概念示例关的车尾近防塔就是
## 内容层在进关时装上去的）。不回写的话，"舰队配置界面"和"下一关的玩家车"都按旧快照重建，
## 看起来就像配置界面里少画了一块（用户 2026-12-17 报的 bug）。
##
## 账本 id 取**这一程编队的第一台**（`CampaignPlan.deploy_ids[0]`，主控车）。
## 返回刷新的 id；没刷新（非战役 / 账本里没有 / 没有玩家）返回空串。
static func record_player(host) -> String:
	var ids: Array = CampaignPlan.deploy_ids
	if ids.is_empty():
		return ""
	var asm = host.get("player_assembly")
	if not is_instance_valid(asm):
		return ""
	var r: Dictionary = PlayerFleet.resync(String(ids[0]), asm)
	if not bool(r.get("ok", false)):
		print("[fleet] 玩家车没回写账本：%s" % String(r.get("reason", "")))
		return ""
	return String(ids[0])


# ---------------------------------------------------------------- 记录形状

## 一条"能直接塞回关卡文件"的 placement：位置/朝向/损伤/已析构模块。
## 与 `level_state` 写回副本时用的形状完全一致，所以两边共用同一套算法。
static func _placement_of(asm, raw) -> Dictionary:
	var p: Dictionary = (raw as Dictionary).duplicate(true) if raw is Dictionary else {}
	if p.is_empty():
		return {}
	p["pos"] = [asm.global_position.x, asm.global_position.y]
	p["rot"] = rad_to_deg(asm.rotation)
	p.erase("face")  # 存了明确朝向，就不再让 face=center 覆盖它
	p["damage"] = LevelState.module_damage(asm)
	var missing := LevelState.module_missing(asm)
	if not missing.is_empty():
		p["missing"] = missing
	return p
