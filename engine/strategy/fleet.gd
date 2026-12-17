extends RefCounted

## 舰队（DESIGN §25.17）：玩家离开战术图时，**逻辑链上接通的东西都跟着走**。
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
## 落盘写 `user://strategy/fleet.json`，每条都带一份**关卡文件同形的 placement**：
## 将来"带着舰队进下一格"只需要把 placement 原样追加到那格的 npcs / hulls 数组里。
##
## 捕获过的装配体还要**从这一格的副本里剔除**（用户在 `host.get_meta("level_load")`
## 的记录上打 `captured`，由 `level_state.dump` 跳过），否则下次进同一格它还在原地。

const LevelState = preload("res://engine/strategy/level_state.gd")
## 舰队账本（§26）：捕获是它的**入库入口**——记完这一格，顺手把同一台车
## 抄进 `player_fleet.gd`（带模块物理快照，大地图速度要用）。
## 单向依赖：账本不 preload 本文件（它自己解析这份 json 做迁移），所以不会成环。
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")

const PATH := "user://strategy/fleet.json"

static var _ships: Array = []
static var _loaded := false


# ---------------------------------------------------------------- 查询

## 舰队清单（深拷贝：调用方改它不会污染内存里的那份）。
static func ships() -> Array:
	_ensure()
	return _ships.duplicate(true)


static func count() -> int:
	_ensure()
	return _ships.size()


## 清空舰队（重置战役进度时用；单独调用也可以，比如"解散舰队"）。
static func clear() -> void:
	_ships = []
	_loaded = true
	_write()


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


## 把本次捕获的载具记进舰队，并把它们从这一格的副本里剔除。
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

	_ensure()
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
		_ships.append(got[i])
		# 同一台车同时进账本（§26 P0）：活着的时候抄快照，之后算速度不再依赖场上
		PlayerFleet.import_ship(got[i], got_bodies[i])
	if not got.is_empty() and not _write():
		return {"ok": false, "reason": "舰队写不进 %s" % PATH, "count": 0, "ships": got}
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


# ---------------------------------------------------------------- 落盘

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	_ships = _read()


static func _read() -> Array:
	if not FileAccess.file_exists(PATH):
		return []
	var f := FileAccess.open(PATH, FileAccess.READ)
	if f == null:
		return []
	var text := f.get_as_text()
	f.close()
	var doc = JSON.parse_string(text)
	if not (doc is Dictionary):
		push_error("[fleet] %s 不是合法 JSON 对象（当作空舰队）" % PATH)
		return []
	var arr = doc.get("ships", [])
	return arr if arr is Array else []


static func _write() -> bool:
	var dir := PATH.get_base_dir()
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir)):
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(PATH, FileAccess.WRITE)
	if f == null:
		push_error("[fleet] 写不了 %s（错误码 %d）" % [PATH, FileAccess.get_open_error()])
		return false
	f.store_string(JSON.stringify({
		"schema": 1,
		"ships": _ships,
	}, "\t", false) + "\n")
	f.close()
	return true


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
