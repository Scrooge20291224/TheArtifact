extends RefCounted

## 战役关卡持久化（DESIGN §25.15）：**离开战术图时，把这一格"现在长什么样"写回副本**。
##
## 三个名词，别混：
##   * **模板**（`game/data/strategy/templates/*.json`）：只读的样板，谁都不许改；
##   * **副本**（`user://strategy/levels/<x>_<y>.json`）：格子第一次被访问时由
##     `StrategyLevelForge` 从模板拷出来；之后**读它、也覆盖它**；
##   * **加载记录**（`host.get_meta("level_load")`）：本次进关时 `LevelLoader` 留下的现场
##     （哪面墙对应哪条区域、哪些装配体是谁生的、源文件路径）。
##
## 写回的内容：
##   * `regions`：地形快照。被炸塌的墙（`wall_bodies[i]` 已经不在）从里面删掉；
##   * `wall_hp`：还活着的可破坏墙的剩余耐久（区域索引 → 血量）；
##   * `npcs`：存活敌人（尸体会从 `assemblies` 里消失，自然就不写了）+ 位置/朝向/损伤；
##   * `hulls`：存活母舰 + 位置/朝向/损伤；
##   * `loose`：**从外面带进这一格、模板里没有的装配体**（出击编队随队生成的车、丢下的载具）。
##     它们不按蓝图/预制件重建，而是整份存**模块行**（含每块 hp/状态），所以玩家改装过的车
##     也原样回来。"不是玩家控制的 Artifact 都不会从地图消失"就是这一条（用户 2026-12-17 定）。
##     没登记进这三张表的装配体不会被写回——编队母舰"丢在关卡里却消失"就是漏了这一步。
##   * `damage`（每个敌人/舰船一个数组）：**只记不再完好的模块**——
##     `{i: 模块下标, d: 模块 id, hp: 当前功能血, st: 状态, wk: 残骸耐久}`。
##     没有这条记录 = 满血满状态（用户要的"默认就是好的，有损失才额外记"）。
##     只写 hp 不写 st 是不够的：功能血归零的模块会进 WRECK（残骸），
##     不把 st 一起存回来，下次进关它就会以"1 点血的正常模块"复活——看上去就是修好了。
##   * `event_fired`：已经触发过的一次性事件（撤离点除外，它是离场出口，每次都要能用）。
##
## 只有**战役副本**才写：`--level` 指到别处、或普通单人开局时，这里什么都不做。

const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")


static func is_campaign_path(path: String) -> bool:
	return path.begins_with(StrategyLevelForge.OUT_DIR + "/")


## 从 host 的加载记录回写这一格的副本。返回 `{ok, path, reason, counts}`。
static func dump(host) -> Dictionary:
	var res = host.get_meta(&"level_load", null)
	if not (res is Dictionary):
		return {"ok": false, "reason": "没有加载记录（不是 LevelLoader 摆的场）"}
	var path := String(res.get("source_path", ""))
	if not is_campaign_path(path):
		return {"ok": false, "reason": "不是战役副本：%s" % path}
	var doc := _read_doc(path)
	if doc.is_empty():
		return {"ok": false, "reason": "副本读不出来：%s" % path}

	# 区域过滤：只对"有实体墙"的区域做删除判断，地面/矮障碍/标记/事件原样保留。
	var regions: Array = res.get("regions", [])
	var bodies: Dictionary = res.get("wall_bodies", {})
	var kept: Array = []
	var remap: Dictionary = {}
	var fallen := 0
	for i in regions.size():
		var r = regions[i]
		if not (r is Dictionary):
			continue
		# "塌了"有两种状态：已经 queue_free（引用失效），或者刚被打到 0 血但还没被释放
		# （同一帧内离开战术图就会遇到后者）。两种都从地形快照里删掉。
		# 注意先看 `has(i)`：被释放的 Object 引用和 `null` 比较是相等的，
		# 用 `body != null` 判断会把"这面墙没了"当成"这条区域本来就没墙"。
		# 墙砖网格化（用户 2026-12-20 定）：wall_bodies[i] 是砖块数组——
		# **全部砖塌**才算塌（还有活砖就保留区域：洞的语义是"部分没了、墙还立着"）。
		# 单体（未网格化墙）走原语义。
		if bodies.has(i):
			var rec = bodies[i]
			var gone := true
			if rec is Array:
				for b in rec:
					if is_instance_valid(b) and not (b.destructible() and float(b.hp) <= 0.0):
						gone = false
						break
			else:
				var body = rec
				gone = not is_instance_valid(body)
				if not gone and body.destructible() and float(body.hp) <= 0.0:
					gone = true
			if gone:
				fallen += 1
				continue
		remap[i] = kept.size()
		kept.append(r)
	doc["regions"] = kept

	doc["wall_hp"] = _wall_hp(bodies, remap)
	doc["npcs"] = _npcs(res)
	doc["hulls"] = _hulls(res)
	doc["loose"] = _loose(res)
	doc["event_fired"] = _fired_events(res, remap)
	doc["_runtime"] = {
		"dumped_at": Time.get_datetime_string_from_system(true),
		"npcs": (doc["npcs"] as Array).size(),
		"hulls": (doc["hulls"] as Array).size(),
		"loose": (doc["loose"] as Array).size(),
		"walls_fallen": fallen,
	}

	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "reason": "写不了 %s（错误码 %d）" % [path, FileAccess.get_open_error()]}
	f.store_string(JSON.stringify(doc, "\t", false) + "\n")
	f.close()
	return {
		"ok": true, "path": path, "reason": "",
		"counts": {"npcs": (doc["npcs"] as Array).size(), "hulls": (doc["hulls"] as Array).size(),
			"loose": (doc["loose"] as Array).size(), "walls_fallen": fallen},
	}


# ---------------------------------------------------------------- 收集

## 还活着的可破坏墙的剩余血量（区域索引 → hp 或砖块血量数组）。
## 不可破坏的墙不写（它们不会变）。砖块数组按**砖序号**存——塌了的砖记 0，
## 重进后那块砖不复活（洞保住）；只要还有活砖就写整条（顺序由 wall_bricks 保证确定）。
static func _wall_hp(bodies: Dictionary, remap: Dictionary) -> Dictionary:
	var out := {}
	for old in bodies.keys():
		var rec = bodies[old]
		if not remap.has(old):
			continue
		if rec is Array:
			var hps: Array = []
			var any_alive := false
			for b in rec:
				var h := 0.0
				if is_instance_valid(b) and b.destructible() and float(b.hp) > 0.0:
					h = float(b.hp)
					any_alive = true
				hps.append(h)
			if any_alive:
				out[str(remap[old])] = hps
		else:
			var body = rec
			if not is_instance_valid(body) or not body.destructible() or float(body.hp) <= 0.0:
				continue
			out[str(remap[old])] = body.hp
	return out


static func _npcs(res: Dictionary) -> Array:
	var out: Array = []
	for rec in res.get("npcs", []):
		if not (rec is Dictionary):
			continue
		if bool(rec.get("captured", false)):
			continue  # 被玩家带走了（§25.17）：从这一格的副本里剔除，下次不再原地出现
		var asm = rec.get("asm", null)
		if not is_instance_valid(asm):
			continue  # 被打掉的敌人：不再写回，下次就不会出现
		var placement: Dictionary = rec.get("placement", {})
		if placement.is_empty():
			continue
		var p := placement.duplicate(true)
		p["pos"] = [asm.global_position.x, asm.global_position.y]
		p["rot"] = rad_to_deg(asm.rotation)
		p.erase("face")  # 存了明确朝向，就不再让 face=center 覆盖它
		p["damage"] = module_damage(asm)
		var missing := module_missing(asm)
		if not missing.is_empty():
			p["missing"] = missing
		out.append(p)
	return out


static func _hulls(res: Dictionary) -> Array:
	var out: Array = []
	for rec in res.get("hulls", []):
		if not (rec is Dictionary):
			continue
		if bool(rec.get("captured", false)):
			continue  # 被玩家开走了（§25.17）：这一格以后不再有这艘船
		var asm = rec.get("asm", null)
		if not is_instance_valid(asm):
			continue
		var placement: Dictionary = rec.get("placement", {})
		if placement.is_empty():
			continue
		var p := placement.duplicate(true)
		p["pos"] = [asm.global_position.x, asm.global_position.y]
		p["rot"] = rad_to_deg(asm.rotation)
		p["damage"] = module_damage(asm)
		var missing := module_missing(asm)
		if not missing.is_empty():
			p["missing"] = missing
		out.append(p)
	return out


## 无主载具（`loose`）：**从外面带进这一格、模板里没有的装配体**（出击编队随队生成的车、
## 玩家丢下的载具）。判据只有一条：它还在场上、而且没被玩家开走（`captured`）。
##
## 存的是**模块行本身**（`PlayerFleet.snapshot_modules(asm, true)`，含每块 hp/状态），
## 不用蓝图/预制件重建——所以玩家在装配间改装过的车、被打到半血/残骸的车，重进时原样回来。
static func _loose(res: Dictionary) -> Array:
	var out: Array = []
	for rec in res.get("loose", []):
		if not (rec is Dictionary):
			continue
		if bool(rec.get("captured", false)):
			continue  # 被玩家开走（配对接管）：从这一格的副本里剔除，进舰队账本
		var asm = rec.get("asm", null)
		if not is_instance_valid(asm):
			continue  # 被打掉了：不再写回，下次不会出现
		out.append(loose_snapshot(asm, rec))
	return out


## 一台"无主载具"在副本里的样子：身份（kind/base）+ 位置朝向 + 全部模块行。
## `raw` 是 `level_load.loose` 里那条登记（带 `fleet_id` / `kind` / `npc` / `blueprint`）——
## 撤离时舰队账本那条可能已经被删掉了，所以身份必须随登记一起带着，不能回头去账本查。
static func loose_snapshot(asm, raw: Dictionary) -> Dictionary:
	var kind := String(raw.get("kind", "npc"))
	var out := {
		"kind": kind,
		"base": String(raw.get("base", "")),
		"npc": String(raw.get("npc", "")),
		"blueprint": String(raw.get("blueprint", "")),
		"fleet_id": String(raw.get("fleet_id", "")),
		# 阵营要留住：丢下的母舰重进时仍是玩家配色、能被再次配对开走，而不是变成敌人。
		"faction": int(raw.get("faction", Types.Faction.PLAYER)),
		"pos": [asm.global_position.x, asm.global_position.y],
		"rot": rad_to_deg(asm.rotation),
		"modules": PlayerFleet.snapshot_modules(asm, true),
	}
	return out


## 已经**析构**的模块下标（结构血量打光、机制全关）：重建时直接不装，
## 而不是给它 restore 一个 DESTROYED 状态——那样玩家会看到一块"装着却不能用"的残件。
##
## 不能只看"还在列表里的 DESTROYED 模块"：真打起来模块会被 `handle_module_destroyed`
## **从 `modules` 里摘掉**（后面的下标全部前移）。所以按"原始规格块数 - 当前还在的块"求差集。
static func module_missing(asm) -> Array:
	var total := int(asm.get_meta(&"level_spec_count", asm.modules.size()))
	var present := {}
	for i in asm.modules.size():
		if int(asm.modules[i].state) == int(Types.State.DESTROYED):
			continue
		present[_spec_index(asm, i)] = true
	var out: Array = []
	for k in total:
		if not present.has(k):
			out.append(k)
	return out


## 当前模块下标 → **原始出生规格**下标（出生时写在模块 meta 上）。
## 装配体被炸掉过模块后，当前下标是连续错位的，持久化必须写原始下标。
static func _spec_index(asm, i: int) -> int:
	if i >= 0 and i < asm.modules.size():
		var m = asm.modules[i]
		if m.has_meta(&"spec_index"):
			return int(m.get_meta(&"spec_index"))
	# 默认值不能传 null：Godot 的 `get_meta(name, null)` 等于"没有默认值"，缺键会报错。
	var mp = asm.get_meta(&"level_spec_map", [])
	if mp is Array and i >= 0 and i < mp.size():
		return int(mp[i])
	return i


## 已经触发过的一次性事件（区域索引按过滤后的新表换算）。
static func _fired_events(res: Dictionary, remap: Dictionary) -> Array:
	var out: Array = []
	var by_index: Dictionary = res.get("events_by_index", {})
	for old in by_index.keys():
		var ev = by_index[old]
		if not is_instance_valid(ev) or not remap.has(old):
			continue
		if String(ev.get("event_id")) == "evac":
			continue  # 撤离点是出口：不持久化，每次进来都要能用
		if bool(ev.get("_fired")):
			out.append(remap[old])
	out.sort()
	return out


## 每块模块的损伤记录：**只记不再是"出厂满血 + ACTIVE"的模块**。
## 已析构（DESTROYED）的模块不在这里——它们由 `missing` 记，重建时直接不装。
## `fleet.gd` 记录被捕获的载具时也走这一条（同一套"损伤怎么写"的口径）。
static func module_damage(asm) -> Array:
	var out: Array = []
	for i in asm.modules.size():
		var m = asm.modules[i]
		if int(m.state) == int(Types.State.DESTROYED):
			continue
		if float(m.hp) >= float(m.hp_max) - 0.01 and int(m.state) == int(Types.State.ACTIVE):
			continue
		out.append({
			"i": _spec_index(asm, i),
			"d": String(m.def.id),
			"hp": float(m.hp),
			"st": int(m.state),
			"wk": float(m.wreck_hp),
		})
	return out


static func _read_doc(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text)
	return parsed if parsed is Dictionary else {}
