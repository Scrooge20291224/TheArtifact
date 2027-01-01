extends RefCounted

## 舰队账本（DESIGN §26）：玩家支配的**一切**收在这一个对象里。
##
## 分工要分清：
##   * `fleet.gd`（§25.17）只回答"这一局里哪些装配体归玩家了"——它是**入库入口**；
##   * 本文件是那本**账**：有哪些载具、每台的载荷/巡航速度、谁被谁运载、资源桶剩多少。
##   * 大地图能走多快、能带什么进关、死了丢什么，全部由这里算出来（P1 起接战略图）。
##
## 三个量别混（它们量纲都不一样）：
##   * **载荷** `payload`：这台车现在**还活着**的模块面积之和（px²）——"它有多大"；
##   * **运载容量** `carry_capacity`：运输载具的**可通行面积**（甲板，px²）——"能装多大"；
##   * **巡航速度** `cruise`：物理量推出来的速度（px/s）——**不吃载荷**，载荷只在运载里用。
##
## 速度口径（§26.2，用户 2026-12-16 定）：
##   a = (推进器总推力 − 摩擦权威) / 质量；巡航速度 = a × 60 秒；a ≤ 0 记 0。
##   px/s ÷ 3000 = 格/秒（3000 px = 一个战术关墙到墙的内沿，所以"一格 = 一个战术关"）。
##
##   **这是游戏口径，不是物理稳态速度**：真稳态还要被粘性阻尼除一遍
##   （`AssemblyBody.LINEAR_DRAG_K`），母舰只有约 120 px/s，大地图会慢到没法玩。
##   60 秒匀加速这条规则的作用是给出一个**排序与比例**（谁拖后腿），物理负责这个排序。
##
## 为什么模块表要存"物理列"（mass/thrust/grip…）而不是只存 def id：
## 母舰的履带、地板、墙都是**按蓝图现造的定义**（`mothership.build_specs`），
## 不在 `modules.json` 里，拿 id 反查根本查不回来。所以入库那一刻把物理量抄下来，
## 之后算速度、改模块（§26.6 P5）都只读这份快照，不再依赖场上的装配体。

## 落盘路径。**新档**从这里读；旧档（`fleet.json`）只在首次加载时**只读**迁移一次。
const ArenaSpace = preload("res://engine/sim/world/arena_space.gd")

const PATH := "user://strategy/player_fleet.json"
const LEGACY_PATH := "user://strategy/fleet.json"
const SCHEMA := 1

## 巡航速度的时间窗（秒）：从 0 满油门匀加速多久（§26.2）。
const CRUISE_WINDOW_S := 60.0
## 一个战术关 = 一格（长度真源在 `arena_space.gd`）。
const PX_PER_CELL := ArenaSpace.CELL
## 物理标定（都是已有设定的推论，不是新拍的数字）：
##   * 1 px = 1 cm = 0.01 m（子弹按 20 mm 弹头长、弹体 2 px，§26.2 绝对尺度锚点）；
##   * 1 质量单位 ≈ 1 t：质量 = 面积 × 密度 × MASS_PER_AREA_DENSITY(0.0002) × 0.6，
##     密度按"吨/米³量纲"登记（`artifact_materials.gd`），1 px² = 1e-4 m²，
##     于是 1 m² 装甲 ≈ 0.94 质量单位 ≈ 1 t/m² —— 与实际装甲密度同量级。
const M_PER_PX := 0.01
const METERS_PER_CELL := PX_PER_CELL * M_PER_PX   # 30 m：一格就是一个战术关
const KG_PER_MASS_UNIT := 1000.0
## 1 单位燃料 = 10 MJ（纯刻度，只为让数字好读，不影响任何比例）。
const FUEL_JOULES_PER_UNIT := 1.0e7
## 初始燃料桶（新档 / 重置战役）。用户还没给绝对值，先按"够玩家车跑约 130 格"设。
const STARTER_FUEL := 500.0
## 资源桶的键（顺序即界面顺序）。
## **不再有 `modules` 桶**（2026-12-18）：模块是**物件**不是标量，单独存 `_stock`（id → 件数）。
## 留一个"总件数"在这里只会变成第二份真相——装上去以后它该不该减？没人答得上来。
const RES_KINDS := [&"materials", &"parts", &"ammo", &"fuel"]

const Mothership = preload("res://game/prefabs/mothership.gd")
const Vehicles = preload("res://game/prefabs/vehicles.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
## 资源代价的唯一定价口（修理 / 生产都问它，见 DESIGN §25.11 ⑤）。
const CostModel = preload("res://engine/sim/rules/cost_model.gd")
## 模块身份键（`def@x,y`）。账本的行配对与"原生体是哪几块"共用同一条，见 `key_of`。
const EvolutionRulesScript = preload("res://engine/sim/rules/evolution_rules.gd")
## 模块表（`modules.json`）：账本里"出厂清单里没有的模块"（加装件 / 改装件）靠它按 id 重建。
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
## 进化形态表（`evolutions.json`）与学习型 AI 的读取口。
## 账本不认识具体形态：它只问"这台车现在是什么形态 / 这一形态能长成哪几种"。
const Evolutions = preload("res://game/prefabs/evolutions.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
## 材质的显示名（进化界面写"缺 装甲 1"而不是"缺 armor 1"）。
const Materials = preload("res://game/prefabs/artifact_materials.gd")

const NPC_PATH := "data/units/npcs.json"

static var _vehicles: Array = []
static var _res: Dictionary = {}
## 模块库存（用户 2026-12-18 定）：**账本里唯一一份"我有哪些件"的记录**。
## 键 = 模块 id（带命名空间），值 = 件数；0 件不留键。
## 不记镜像轴：镜像件是运行时派生（§23.8），翻哪个轴在装上那一刻由插座法线算。
static var _stock: Dictionary = {}
static var _loaded := false
## 初始载具发过没有。**只发一次**：玩家把车全丢了不会白送第二台；
## `clear()`（重置战役）会把它复位。
static var _starter_given := false


# ---------------------------------------------------------------- 查询

## 载具清单（深拷贝：调用方改它不会污染内存里的这份）。
static func vehicles() -> Array:
	_ensure()
	return _vehicles.duplicate(true)


static func count() -> int:
	_ensure()
	return _vehicles.size()


## 按 id 找一台（返回**内存里那一份**，改它等于改账本；只读用途请自己 duplicate）。
static func find(id: String) -> Dictionary:
	_ensure()
	for v in _vehicles:
		if String(v.get("id", "")) == id:
			return v
	return {}


## 资源桶（拷贝）。
static func resources() -> Dictionary:
	_ensure()
	return _res.duplicate()


# ---------------------------------------------------------------- 资源桶

## 加减一种资源。拒绝未知类型、拒绝扣成负数（扣不动就整笔不做，不静默截断）。
## `save = false` 用于逐帧扣燃料这类高频调用：只改内存，由调用方在自己挑的时机 `save()` 落盘，
## 否则每帧一次磁盘写（战略图上移动 60 次/秒）。
static func add_resource(kind: StringName, delta: float, save := true) -> Dictionary:
	_ensure()
	if not RES_KINDS.has(kind):
		return {"ok": false, "reason": "没有这种资源：%s（只有 %s）" % [String(kind), str(RES_KINDS)],
			"value": 0.0}
	var cur := float(_res.get(String(kind), 0.0))
	var next := cur + delta
	if next < -0.0001:
		return {"ok": false, "reason": "%s 只剩 %.2f，扣不了 %.2f" % [String(kind), cur, -delta],
			"value": cur}
	_res[String(kind)] = maxf(next, 0.0)
	if save:
		_write()
	return {"ok": true, "reason": "", "value": float(_res[String(kind)])}


# ---------------------------------------------------------------- 模块库存与生产（§26.13）

## 库存拷贝（id → 件数）。界面只读它，改库存必须走 `add_module_stock` / `take_module_stock`。
static func module_stock() -> Dictionary:
	_ensure()
	return _stock.duplicate()


static func stock_count(id: StringName) -> int:
	_ensure()
	return int(_stock.get(String(ModuleDefs.qualify(id)), 0))


## 库存加/减件数。`n` 为负就是取件；取不出就**整笔不做**（与 `add_resource` 同一条：
## 不静默截断，让调用方拿到原因）。
static func add_module_stock(id: StringName, n := 1, save := true) -> Dictionary:
	_ensure()
	var key := String(ModuleDefs.qualify(id))
	if not ModuleDefs.has(key):
		return {"ok": false, "reason": "没有登记模块 %s" % key, "count": 0}
	var delta := int(n)
	var cur := int(_stock.get(key, 0))
	var next := cur + delta
	if next < 0:
		return {"ok": false, "reason": "%s 库存只有 %d 件，取不出 %d 件" % [key, cur, -delta],
			"count": cur}
	if next == 0:
		_stock.erase(key)
	else:
		_stock[key] = next
	if save:
		_write()
	return {"ok": true, "reason": "", "count": next}


static func take_module_stock(id: StringName, n := 1, save := true) -> Dictionary:
	return add_module_stock(id, -int(n), save)


## 生产 `n` 件模块 → 进库存。`DEBUG_UNLIMITED` 打开时**照常报代价、不真扣**（与修理一致）。
##
## 代价只问 `CostModel`（面积 × 材质），这里不写死任何数字。先查后扣：任一种资源不够就整笔不做。
## 拒绝弹种：弹种是打出去的消耗品（`ammo` 桶），不是能装到车上的件。
static func produce_module(id: StringName, n := 1) -> Dictionary:
	_ensure()
	var key := StringName(ModuleDefs.qualify(id))
	var def = ModuleDefs.get_module(key)
	if def == null:
		return {"ok": false, "reason": "没有登记模块 %s" % String(key), "cost": {}}
	if def.ballistic:
		return {"ok": false, "reason": "%s 是弹种，不进模块库存（弹药走 ammo 桶）" % String(key),
			"cost": {}}
	var count := maxi(int(n), 1)
	var cost := CostModel.kind_costs_of(CostModel.OP_PRODUCE,
		{"area": def.area(), "material": String(def.material)})
	for k in cost.keys():
		cost[k] = int(cost[k]) * count
	if not CostModel.DEBUG_UNLIMITED:
		for k in cost.keys():
			if float(_res.get(k, 0.0)) < float(cost[k]):
				return {"ok": false, "reason": "缺 %s %d（现有 %.0f）" % [
					k, int(cost[k]), float(_res.get(k, 0.0))], "cost": cost}
		for k in cost.keys():
			add_resource(StringName(k), -float(cost[k]), false)
	add_module_stock(key, count, false)
	_write()
	return {"ok": true, "reason": "", "cost": cost, "count": stock_count(key)}


## 一件模块的**生产报价**（界面显示用，不扣钱）。
static func produce_quote(id: StringName) -> Dictionary:
	var def = ModuleDefs.get_module(StringName(ModuleDefs.qualify(id)))
	if def == null:
		return {"ok": false, "reason": "没有登记模块 %s" % String(id), "cost": {}}
	return {"ok": true, "reason": "", "cost": CostModel.kind_costs_of(
		CostModel.OP_PRODUCE, {"area": def.area(), "material": String(def.material)})}


## 新建一台载具：**从一颗核心起步**（用户 2026-12-18 定）。
## 账本里只写这一行核心，其余件在装配间里往上加（`set_rows`）。
## `name` 空 = 自动起名「新建载具#n」；重名自动加后缀，不静默覆盖。
static func create_vehicle(name: String, core_id: StringName) -> Dictionary:
	_ensure()
	var key := StringName(ModuleDefs.qualify(core_id))
	var def = ModuleDefs.get_module(key)
	if def == null:
		return {"ok": false, "reason": "没有登记模块 %s" % String(key), "id": ""}
	if not def.is_core:
		return {"ok": false, "reason": "%s 不是核心件：新载具必须从一颗核心起步"
			% ModuleDefs.label(key), "id": ""}
	def.apply_physical_model()
	var id := _unique_vehicle_id(name)
	_vehicles.append({
		"id": id,
		"kind": "npc",
		"base": "",
		"npc": "",
		"blueprint": "",
		"cell": [0, 0],
		"recorded_at": Time.get_datetime_string_from_system(true),
		"placement": {},
		"carrier": "",
		"modules": [_row_of(def, Transform2D.IDENTITY, def.no_collision, true)],
		"built": true,
	})
	_write()
	return {"ok": true, "reason": "", "id": id}


## 新载具的 id：名字原样用（玩家看得懂），重名加 `#2`、`#3`…
static func _unique_vehicle_id(name: String) -> String:
	var base := name.strip_edges()
	if base.is_empty():
		base = "新建载具"
	var id := base
	var n := 2
	while not find(id).is_empty():
		id = "%s#%d" % [base, n]
		n += 1
	return id


## 用一组模块行**整体替换**一台载具的构成（装配间加装 / 拆除的提交口，§26.13）。
##
## 为什么整份替换而不是"加一块 / 减一块"：装配间改的是同一个列表，提交时那份列表就是
## 新的真相；逐块打补丁会多出一套"哪一块是新增的"状态，而分裂 / 重建都只认整份行。
## 行里的字段原样保留（`spec` / `hp` / `disabled` / `ai`），这里只保证三件事：
##   ① 每一行都能按 id 查回模块；② 带核的那块排第一位（与 `as_prefab` 同口径）；
## ③ 至少有一行（空列表 = 把车拆没了，拒绝）。
static func set_rows(id: String, rows: Array) -> Dictionary:
	_ensure()
	var rec := find(id)
	if rec.is_empty():
		return {"ok": false, "reason": "舰队里没有 %s" % id, "modules": 0}
	if not (rows is Array) or (rows as Array).is_empty():
		return {"ok": false, "reason": "至少留一块模块（空列表等于把车拆没了）", "modules": 0}
	var kept: Array = []
	for r in rows:
		if not (r is Dictionary):
			return {"ok": false, "reason": "模块行必须是对象", "modules": 0}
		var did := String((r as Dictionary).get("def", ""))
		if not ModuleDefs.has(StringName(did)):
			return {"ok": false, "reason": "引用了没登记的模块 %s" % did, "modules": 0}
		kept.append((r as Dictionary).duplicate(true))
	var core_at := -1
	for i in kept.size():
		if bool((kept[i] as Dictionary).get("core", false)):
			core_at = i
			break
	if core_at > 0:
		var c = kept[core_at]
		kept.remove_at(core_at)
		kept.insert(0, c)
	rec["modules"] = kept
	rec["recorded_at"] = Time.get_datetime_string_from_system(true)
	rec.erase("needs_measure")
	_write()
	return {"ok": true, "reason": "", "modules": kept.size()}


## 对接的账本那一半：把 `other_id` 整台并进 `keep_id`（模块行由调用方按端口配对算好）。
## 对方那条记录删除，被它运载的载具解除搭载（`remove` 里已经做了）。
## 与 `split_record` 正好相反：那边是"一台 → 两台"，这里是"两台 → 一台"。
static func merge_records(keep_id: String, other_id: String, rows: Array) -> Dictionary:
	_ensure()
	if keep_id == other_id:
		return {"ok": false, "reason": "不能和自己对接", "id": ""}
	if find(keep_id).is_empty():
		return {"ok": false, "reason": "舰队里没有 %s" % keep_id, "id": ""}
	if find(other_id).is_empty():
		return {"ok": false, "reason": "舰队里没有 %s" % other_id, "id": ""}
	var r := set_rows(keep_id, rows)
	if not bool(r["ok"]):
		return {"ok": false, "reason": String(r["reason"]), "id": ""}
	remove(other_id)
	return {"ok": true, "reason": "", "id": keep_id, "modules": int(r["modules"])}


# ---------------------------------------------------------------- 物理量（纯函数）

## 一台载具的物理汇总（全是**存活模块**的口径，destroyed 不算）。
##
## 摩擦权威与 `AssemblyBody._rebuild_friction` 同口径：
## 有抓地模块时取最大抓地，一个都没有就用兜底摩擦；然后乘所有模块的 `grip_scale`。
##
## 随机进化的**永久加成**（§4.14，`variant_bonus`）在这里乘上派生量：账本里的推力、
## 摩擦都是"从模块定义算出来的"，所以加成就地乘一次即可，绝不写回 `ModuleDef`
## （定义被多个实例共享，写回去会串成一份）。加成本身原样带在 `bonus` 里给界面用。
static func stats(v: Dictionary) -> Dictionary:
	var mass := 0.0
	var thrust := 0.0
	var grip := 0.0
	var fallback := 0.0
	var scale := 1.0
	var payload := 0.0
	var deck := 0.0
	var cores := 0
	var wireless := 0
	for r in v.get("modules", []):
		if not (r is Dictionary) or not bool(r.get("alive", true)):
			continue
		mass += float(r.get("mass", 0.0))
		thrust += float(r.get("thrust", 0.0))
		grip = maxf(grip, float(r.get("grip", 0.0)))
		fallback = maxf(fallback, float(r.get("fallback", 0.0)))
		scale *= float(r.get("grip_scale", 1.0))
		var area := float(r.get("area", 0.0))
		payload += area
		if bool(r.get("passable", false)):
			deck += area
		if bool(r.get("core", false)):
			cores += 1
		if bool(r.get("wireless", false)):
			wireless += 1
	var bonus := _bonus_of_rows(v)
	return {
		"mass": mass,
		# 推力是唯一能直接落在账本量上的加成项（质量不在加成池里：变重是惩罚）。
		# 装甲 / 耐久 / 火力 / 视野的加成不在这里乘——它们只在战斗里的施加点生效。
		"thrust": thrust * float(bonus.get("thrust", 1.0)),
		"friction": (grip if grip > 0.0 else fallback) * scale,
		"payload": payload,
		"deck_area": deck,
		# 活核数：界面据此标"这台没核 / 核心被禁用，开不了"（§26.10）。
		# 注意 DISABLED / WRECK 的核心在快照里 `alive = false`，所以这里算的是**能产生控制权**的核。
		"cores": cores,
		# 活无线模块数：无核但能遥控的载具（母舰、无人机）靠它出击（§26.12）。
		"wireless": wireless,
		# 随机进化的永久加成（`{属性: 倍率}`，定向进化为空）。界面直接显示它。
		"bonus": bonus,
	}


## 随机进化的永久加成（§4.14）。整台车只有一份：它挂在带学习型 AI 的那一行上，
## 不是每块模块各乘一遍（否则进化过的车会按模块数被放大）。
static func _bonus_of_rows(v: Dictionary) -> Dictionary:
	for r in v.get("modules", []):
		if not (r is Dictionary) or not bool(r.get("alive", true)):
			continue
		var ai = (r as Dictionary).get("ai", null)
		if ai is Dictionary and (ai as Dictionary).get("variant_bonus") is Dictionary:
			return (ai as Dictionary)["variant_bonus"]
	return {}


## 这台车有没有活核（能产生控制权的那颗）。§26.10：到手 ≠ 能开。
static func has_core(v: Dictionary) -> bool:
	return int(stats(v)["cores"]) > 0


## 快照里有没有 `core` / `wireless` 这两列（§26.8 之前的老档没有）。
## 两列全缺时一律**放行**：不能拿"字段缺失"把整支舰队判成开不动 / 不能出击。
static func _has_drive_columns(v: Dictionary) -> bool:
	for r in v.get("modules", []):
		if not (r is Dictionary):
			continue
		if (r as Dictionary).has("core") or (r as Dictionary).has("wireless"):
			return true
	return false


## 这台车**能不能被开动**（= 算不算进舰队巡航速度）：活核（有人驾驶）或活无线模块（遥控）。
## 与"能不能出击"分开：无线载具开得动，但只能当僚机（要跟队长一起走，见 `deploy_state`）。
static func can_move(v: Dictionary) -> bool:
	if not _has_drive_columns(v):
		return true
	var st := stats(v)
	return int(st["cores"]) > 0 or int(st["wireless"]) > 0


## 出击资格：编队只有两种角色（用户 2026-12-18 定，DESIGN §26.12）：
##   **队长** = 玩家**亲自驾驶**的那台 → 必须有活核（控制根）。整趟出击**只能有一台**。
##   **僚机** = 无人驾驶、靠无线链路遥控 → 必须**没有活核**、且**有活无线模块**
##             （`wireless`，即 Wireless.bank_size > 0 的那种，如 `core:wl1_link`）。
##             带核的车自己就是一台控制根，**不能再被配对**（一个核心只能有一个操控者），
##             所以"有核"直接把它从僚机里划掉——只能当队长。
## 两样都没有 = 开不动也连不上，不能出击。
##
## 返回 `{leader, escort, carried, ok, reason}`。`ok` 只表示"这台车有资格上飞机"，
## 编队层面配不配得齐看 `deploy_plan()`。
static func deploy_state(v: Dictionary) -> Dictionary:
	# 被运输载具装着（§26.3）：它是货——跟着运输载具走，不需要自己有核或无线，
	# 也不占队长位。这一条必须早于下面的判据，否则"装上去的裸块"会被判成不能出击。
	var carrier := String(v.get("carrier", ""))
	if not carrier.is_empty():
		return {"leader": false, "escort": false, "carried": true, "ok": true,
			"reason": "由 %s 运载，跟着它出击" % carrier}
	if not _has_drive_columns(v):
		# 老快照：不知道有没有核/无线，不拦（放行当作带核，能当队长）
		return {"leader": true, "escort": false, "carried": false, "ok": true, "reason": ""}
	var st := stats(v)
	var cores := int(st["cores"])
	var wireless := int(st["wireless"]) > 0
	var leader := cores > 0
	# 有核 = 自带操控者，不能被遥控配对 → 当不了僚机（用户 2026-12-18 第二次修订）
	var escort := (cores == 0) and wireless
	var out := {"leader": leader, "escort": escort, "carried": false,
		"ok": leader or escort, "reason": ""}
	if not bool(out["ok"]):
		out["reason"] = "没有活核也没有活无线模块：开不动、也连不上（补一颗核当队长，或补一块无线模块当僚机）"
	elif leader and wireless:
		out["reason"] = "有核心：只能当队长（带核的车自己就是控制根，不能被遥控配对）"
	elif leader:
		out["reason"] = "有核心、没无线：只能当队长（玩家驾驶，一趟只能有一台）"
	else:
		out["reason"] = "没有核心：只能当僚机（要跟一台带核的队长一起出击）"
	return out


## 这台车身上有没有**活的无线模块**（遥控链路 / 配对源）。老快照没有这两列 → 当作有（不拦）。
static func has_wireless(v: Dictionary) -> bool:
	if not _has_drive_columns(v):
		return true
	return int(stats(v)["wireless"]) > 0


## 默认队长：优先"带活核 + 有无线模块"的那台（这样僚机才带得出去），
## 没有就退回第一台带活核的。都没有返回 ""。界面拿它当初始选中；**不写任何状态**。
static func default_leader() -> String:
	_ensure()
	var fallback := ""
	for v in vehicles():
		if not bool(deploy_state(v)["leader"]):
			continue
		if fallback.is_empty():
			fallback = String((v as Dictionary).get("id", ""))
		if has_wireless(v):
			return String((v as Dictionary).get("id", ""))
	return fallback


## 编队检查（队长 / 僚机）：`leader` = 队长 id，`escorts` = 僚机 id 列表。四条规则：
##   ① 队长唯一，且必须带活核（玩家亲自驾驶的那台）；
##   ② 僚机必须**无核**且有活无线模块（带核的不能被配对；进关不预连，玩家自己配对，§16 U）；
##   ③ 队长身上必须有无线模块——遥控链路挂在队长上，没链路就**一台僚机都带不了**；
##   ④ 被运载的货跟着走，不需要自己有核/无线。
## 返回 `{ok, reason, leader, escorts, blocked, missing, ids}`，
## `ids` = `[leader] + escorts`（顺序即进场顺序：arena 拿 `deploy_ids[0]` 当玩家主控车）。
static func deploy_plan(leader: String, escorts: Array = []) -> Dictionary:
	_ensure()
	var out := {"ok": false, "reason": "", "leader": "", "escorts": [], "blocked": [],
		"missing": [], "ids": []}
	var blocked: Array = []
	var blocked_why: Array = []
	var missing: Array = []
	var lid := String(leader)
	if lid.is_empty():
		out["reason"] = "没指定队长：队长 = 玩家亲自驾驶的那台，必须带活核"
	else:
		var lv: Dictionary = find(lid)
		if lv.is_empty():
			missing.append(lid)
		else:
			var ls: Dictionary = deploy_state(lv)
			if bool(ls["leader"]):
				out["leader"] = lid
				(out["ids"] as Array).append(lid)
			else:
				blocked.append(lid)
				blocked_why.append("%s 当不了队长（%s）" % [lid, String(ls["reason"])])
	# 队长身上没无线 = 没有遥控链路：僚机一律带不了（原因比"某台当不了僚机"更根本，先判）
	var linkless := false
	if not String(out["leader"]).is_empty():
		linkless = not has_wireless(find(String(out["leader"])))
	for raw in escorts:
		var id := String(raw)
		if id == lid:
			continue   # 队长自己不出现在僚机里（它已经在上面的位子上）
		var v := find(id)
		if v.is_empty():
			missing.append(id)
			continue
		var st := deploy_state(v)
		if linkless:
			blocked.append(id)
			continue
		if bool(st["escort"]) or bool(st["carried"]):
			(out["escorts"] as Array).append(id)
			(out["ids"] as Array).append(id)
		else:
			blocked.append(id)
			blocked_why.append("%s 当不了僚机（%s）" % [id, String(st["reason"])])
	out["blocked"] = blocked
	out["missing"] = missing
	if not missing.is_empty():
		out["reason"] = "舰队里没有：%s" % ", ".join(missing)
		return out
	if linkless and not blocked.is_empty():
		out["reason"] = "队长没有无线模块：带不了僚机（遥控链路挂在队长身上，去装配间补一块）"
		return out
	if not blocked.is_empty():
		out["reason"] = "；".join(blocked_why)
		return out
	if String(out["leader"]).is_empty():
		return out   # 原因上面已经写好（没指定队长）
	out["ok"] = true
	out["reason"] = "队长 %s · 僚机 %d 台" % [String(out["leader"]),
		(out["escorts"] as Array).size()]
	return out


static func payload_of(v: Dictionary) -> float:
	return float(stats(v)["payload"])


## 运载容量 = 可通行面积（甲板）。没有甲板的载具是 0，不能当运输载具。
static func carry_capacity(v: Dictionary) -> float:
	return float(stats(v)["deck_area"])


## 一台载具的巡航速度（§26.2）。
## 返回 `{known, accel, mass, thrust, friction, px_per_s, cells_per_s, stuck}`。
## `known = false` 表示这台车**没有模块快照**（老存档迁移时没测过），不能当成 0 速。
static func cruise_of(v: Dictionary) -> Dictionary:
	var st := stats(v)
	var known := not (v.get("modules", []) as Array).is_empty()
	var accel := 0.0
	if float(st["mass"]) > 0.0 and float(st["thrust"]) > 0.0:
		accel = (float(st["thrust"]) - float(st["friction"])) / float(st["mass"])
	var px := maxf(accel, 0.0) * CRUISE_WINDOW_S
	return {
		"known": known,
		"accel": accel,
		"mass": float(st["mass"]),
		"thrust": float(st["thrust"]),
		"friction": float(st["friction"]),
		"px_per_s": px,
		"cells_per_s": px / PX_PER_CELL,
		# 走不动（推力顶不掉摩擦）：界面标红"这台拖后腿"，不偷偷垫地板速度（§26.7）。
		"stuck": known and accel <= 0.0,
	}


## 舰队巡航速度 = 所有"自己走"（`carrier` 为空）**且开得动**的载具里**最慢**的那台。
## 返回 `{known, px_per_s, cells_per_s, bottleneck, reason, carried, disabled}`。
##
## "开得动" = 有活核或有活无线模块（`can_move`）。无核无无线的裸块不参与：
## 它根本动不了，算进瓶颈就等于让一块装甲拖慢整支舰队。
static func fleet_cruise() -> Dictionary:
	_ensure()
	var slowest := INF
	var who := ""
	var carried := 0
	var walkers := 0
	var disabled := 0
	var unknown: Array = []
	for v in _vehicles:
		if not String(v.get("carrier", "")).is_empty():
			carried += 1
			continue
		if not can_move(v):
			disabled += 1
			continue
		walkers += 1
		var c := cruise_of(v)
		if not bool(c["known"]):
			unknown.append(String(v.get("id", "")))
			continue
		if float(c["px_per_s"]) < slowest:
			slowest = float(c["px_per_s"])
			who = String(v.get("id", ""))
	var out := {"known": true, "px_per_s": 0.0, "cells_per_s": 0.0, "bottleneck": who,
		"reason": "", "carried": carried, "disabled": disabled}
	if _vehicles.is_empty():
		out["known"] = false
		out["reason"] = "舰队里还没有载具"
		out["bottleneck"] = ""
		return out
	if walkers == 0:
		out["known"] = false
		if disabled > 0:
			out["reason"] = "%d 台载具开不动（无核也无无线）" % disabled
		else:
			out["reason"] = "全部 %d 台载具都在被运载（没有一台能自己走）" % carried
		out["bottleneck"] = ""
		return out
	if not unknown.is_empty():
		out["known"] = false
		out["reason"] = "%d 台载具还没有测速数据：%s" % [unknown.size(), ", ".join(unknown)]
		return out
	if not is_finite(slowest):
		slowest = 0.0
	out["px_per_s"] = slowest
	out["cells_per_s"] = slowest / PX_PER_CELL
	return out


# ---------------------------------------------------------------- 运载

## 某台运输载具**已经被占用**的运载力（`exclude` 用来"换绑时先把自己那份让出来"）。
static func used_capacity(carrier_id: String, exclude: String = "") -> float:
	_ensure()
	var sum := 0.0
	for v in _vehicles:
		if String(v.get("id", "")) == exclude:
			continue
		if String(v.get("carrier", "")) == carrier_id:
			sum += payload_of(v)
	return sum


## 指定运载关系。`carrier_id` 为空 = 取消运载（容量当场还回去）。
## 容量不够、运输载具不存在 / 没甲板 / 自己也在被运载 / 它上面还载着别人 —— 全部**拒绝并给原因**。
static func set_carrier(id: String, carrier_id: String) -> Dictionary:
	_ensure()
	var v := find(id)
	if v.is_empty():
		return {"ok": false, "reason": "舰队里没有 %s" % id}
	if carrier_id.is_empty():
		v["carrier"] = ""
		_write()
		return {"ok": true, "reason": ""}
	if carrier_id == id:
		return {"ok": false, "reason": "不能自己运自己"}
	var carrier := find(carrier_id)
	if carrier.is_empty():
		return {"ok": false, "reason": "舰队里没有运输载具 %s" % carrier_id}
	if not String(carrier.get("carrier", "")).is_empty():
		return {"ok": false, "reason": "%s 自己正被 %s 运载（不做链式运载）"
			% [carrier_id, String(carrier.get("carrier", ""))]}
	if used_capacity(id) > 0.0001:
		return {"ok": false, "reason": "%s 上面还载着别的载具，不能再被运载" % id}
	var cap := carry_capacity(carrier)
	if cap <= 0.0:
		return {"ok": false, "reason": "%s 没有运载力（没有可通行甲板）" % carrier_id}
	var need := payload_of(v)
	var left := cap - used_capacity(carrier_id, id)
	if need > left + 0.0001:
		return {"ok": false, "reason": "运载力不够：%s 需要 %.0f px²，%s 只剩 %.0f px²（共 %.0f）"
			% [id, need, carrier_id, left, cap]}
	v["carrier"] = carrier_id
	_write()
	return {"ok": true, "reason": "", "used": used_capacity(carrier_id), "capacity": cap}


## 进战术关前解除运载（§26.4）：容量当场还给运载者，活着回来也**不自动装回**。
static func release(id: String) -> Dictionary:
	return set_carrier(id, "")


# ---------------------------------------------------------------- 入库

## 捕获入库（`fleet.gd` 的记录就是入库单）。重复 id 不会重复记。
##
## 模块表来源优先级：活的装配体（最准，含损伤） → 记录里带的 `modules`（工具/测试用）
## → 按蓝图重建（老存档迁移）。三条都拿不到就标 `needs_measure`，不许当成 0 速。
static func import_ship(ship: Dictionary, asm = null) -> Dictionary:
	_ensure()
	var kind := String(ship.get("kind", "npc"))
	var base := String(ship.get("blueprint", "")) if kind == "hull" \
		else String(ship.get("npc", ""))
	var cell: Array = ship.get("cell", [0, 0])
	var id := String(ship.get("id", ""))
	if id.is_empty():
		id = "%s:%s@%d,%d" % [kind, base, int(cell[0]), int(cell[1])]
	if not find(id).is_empty():
		return {"ok": true, "reason": "已经在舰队里", "id": id, "modules": 0}

	var rows: Array = []
	if is_instance_valid(asm):
		rows = snapshot_modules(asm)
	if rows.is_empty() and ship.get("modules") is Array:
		rows = (ship["modules"] as Array).duplicate(true)
	if rows.is_empty():
		rows = _rows_from_placement(kind, base, ship.get("placement", {}))

	var v := {
		"id": id,
		"kind": kind,
		"base": base,
		"npc": String(ship.get("npc", "")),
		"blueprint": String(ship.get("blueprint", "")),
		"cell": [int(cell[0]), int(cell[1])],
		"recorded_at": String(ship.get("recorded_at", "")),
		"placement": (ship.get("placement", {}) as Dictionary).duplicate(true),
		"carrier": "",
		"modules": rows,
		# 发动机省油系数（buff，不是物理）：母舰这类运载载具从蓝图 drive 读，其它 1.0
		"fuel_scale": _fuel_scale_of(kind, base),
	}
	if v["recorded_at"] == "":
		v["recorded_at"] = Time.get_datetime_string_from_system(true)
	if rows.is_empty():
		v["needs_measure"] = true
	_vehicles.append(v)
	_write()
	return {"ok": true, "reason": "", "id": id, "modules": rows.size()}


## 用一台**活的**装配体刷新账本里那条记录（§25.15 / §26.12）。
##
## 为什么需要：玩家自己那台车**不进捕获流程**（`fleet.gd` 只记"从别人那儿拿到的"），
## 它账本里的快照停在出厂那一刻——关卡里内容层加装的模块（概念示例关的车尾近防塔）、
## 战斗中拆下/焊上的件，账本一无所知。而"舰队配置界面"和"下一关的玩家车"
## （`arena._fleet_prefab` → `as_prefab`）都是**按账本重建**的，于是表现成
## "关卡里明明车尾有近防炮，配置界面里却少一块"。
##
## 与 `import_ship` 的分工：那是**入库**（没有就记、有就跳过）；这里是**刷新**（账本里必须有）。
## 只刷新模块行与时间戳：位置 / 损伤归关卡副本（`level_state`），账本只回答"这台车由哪些块构成"。
static func resync(id: String, asm) -> Dictionary:
	if id.is_empty() or not is_instance_valid(asm):
		return {"ok": false, "reason": "没有 id 或装配体", "modules": 0}
	_ensure()
	var rec := find(id)
	if rec.is_empty():
		return {"ok": false, "reason": "账本里没有 %s" % id, "modules": 0}
	var rows := snapshot_modules(asm)
	if rows.is_empty():
		return {"ok": false, "reason": "装配体没有可用模块", "modules": 0}
	rec["modules"] = rows
	rec["recorded_at"] = Time.get_datetime_string_from_system(true)
	# 之前按蓝图重建失败留下的"待测"标记，现在有真快照了就该撤掉
	rec.erase("needs_measure")
	_write()
	return {"ok": true, "reason": "", "id": id, "modules": rows.size()}


## 载具的**发动机省油系数**：只有运载载具（母舰蓝图）在 `drive.fuel_scale` 里登记，
## 其余一律 1.0。它只影响烧多少油，不影响速度 / 载荷。
static func _fuel_scale_of(kind: String, base: String) -> float:
	if kind == "hull":
		var lay: Dictionary = Mothership.blueprint(StringName(base))
		if not lay.is_empty():
			return Mothership.fuel_scale_of(lay)
	return 1.0


## 从一台**活的**装配体抄模块快照（物理列一起抄，理由见文件头）。
##
## `with_health = true` 时额外抄 hp / 状态 / 残骸耐久，并把"已析构"的模块标成 `alive = false`。
## 这条口径是给**关卡副本里的无主载具**用的（`level_state.loose_snapshot`）：
## 那种条目没有 `damage`/`missing` 两套表，必须让行自己带上损伤，重进时才不会"修好"。
##
## `with_health = false` 是**舰队账本口径**（用户 2026-12-17 定）：
##   * `DESTROYED`（残骸耐久也归零）= 这块**永远没了** → 行根本不写，
##     重建时不生成、装配界面不画；
##   * `WRECK` / `DISABLED`（打瘫 / 被拿下）= 行写 `disabled = true` + 残骸耐久 `wk`
##     → 装配界面**变暗**、可以修，修好之前一直是这样；
##   * `ACTIVE` = 好的 → 也写**当前功能血量**（见下条），回舰队**不会**替玩家把缺口补上。
##
## **回舰队的两条恢复（用户 2026-12-17 定，替代"未瘫痪自动满血"）**：
##   1. **功能血量不补**：缺口原样留在账本里，要满必须花钱修——否则"修理收费"是白收
##      （出去一趟回来就满，等于免费修理）；
##   2. **结构血量（残骸耐久）免费补满**：所以账本**一行都不存 `wk`**——存了反而会和
##      "一修即满 / 回港即满"打架。装配界面上因此永远看不到"结构没满"的模块。
static func snapshot_modules(asm, with_health := false) -> Array:
	var rows: Array = []
	if not is_instance_valid(asm):
		return rows
	for m in asm.modules:
		if m == null or not is_instance_valid(m) or m.def == null:
			continue
		var state := int(m.state)
		if not with_health and state == int(Types.State.DESTROYED):
			continue  # 打没的永久没了，账本里不留位置
		# 行里的 `alive` 含义是**这块还在不在**，不是"能不能动"：
		# 打瘫的模块照样是车上的一件东西（`disabled`），只是不产生机制。
		# 把它写成 `is_active()` 会让 `to_specs` 把残骸当成"已经打没"直接跳过。
		var row := _row_of(m.def, m.local_xform, m.is_passable(), true)
		# 能力自己的跨关状态（目前只有带 `LearningAI` 的块会给出非空字典）。
		# 账本不认识任何具体能力：它只问一遍"你要存什么"，把结果原样写进行里。
		var ai := _persist_of(m, asm)
		if not ai.is_empty():
			row["ai"] = ai
		if with_health:
			row["hp"] = float(m.hp)
			row["st"] = state
			row["wk"] = float(m.wreck_hp)
			# 析构掉的模块重进时直接不装（与 `level_loader` 的 missing 同口径）；
			# 残骸 / 被关掉的模块要留下来，否则会凭空消失或复活成满血常态件。
			row["alive"] = state != int(Types.State.DESTROYED)
		else:
			# 功能血量**一律记**（含好的模块）：这是"回港不补"的凭据
			row["hp"] = float(m.hp)
			if state != int(Types.State.ACTIVE):
				# 只认"结构状态"，不认 EMP 干扰条：干扰是暂时的，不该被记成永久瘫
				row["disabled"] = true
		rows.append(row)
	return rows


## 把模块行的**状态**落到一台刚生成的装配体上（行与模块按"定义 + 位姿"配对）。
##
## 为什么按位姿配对而不是按下标：`as_prefab()` 会把带核那块挪到第一位（arena 用
## `modules[0]` 当控制器），行序与场上模块序从此不一致；按 def + 坐标配对才不怕重排。
##
## 与 `snapshot_modules` 对称：
##   * 每行都按 `hp` 还原**功能血量**——回港不补，所以缺口会一直带下去，直到花钱修满；
##   * `disabled` 行落成 WRECK（可修、画暗）；
##   * **结构血量**默认按定义补满（回港即满）；只有关卡副本的无主载具会带 `wk`，那时按它还原；
##   * `alive = false` 的行直接跳过（永久没了）；
##   * 行里的 `ai`（能力自己声明的跨关状态）在第二遍还原（见下）。
static func apply_rows(asm, rows: Array) -> void:
	if not is_instance_valid(asm) or rows.is_empty():
		return
	var index := {}
	for r in rows:
		if not (r is Dictionary) or not bool((r as Dictionary).get("alive", true)):
			continue
		index[_row_key(r)] = r
	if index.is_empty():
		return
	var pairs: Array = []
	for m in asm.modules:
		if m == null or m.def == null:
			continue
		var r = index.get(_module_key(m), null)
		if r == null:
			continue
		# 结构血量：账本不存它 = 回港自动补满；带 `wk` 的（关卡副本）按它还原
		var full_wreck: float = m.def.hp_wreck if m.def.hp_wreck > 0.0 else m.def.hp * 2.0
		m.wreck_hp = float(r.get("wk", full_wreck))
		pairs.append([m, r])
		if bool(r.get("disabled", false)):
			# 打瘫 / 被拿下：功能停摆但件还在（`_module_draw_color` 会画成暗色）
			m.state = int(Types.State.WRECK)
			m.hp = clampf(float(r.get("hp", 0.0)), 0.0, m.hp_max)
			continue
		if r.has("hp"):
			m.hp = clampf(float(r["hp"]), 0.0, m.hp_max)
		if r.has("st"):
			m.state = int(r["st"])
		if r.has("wk"):
			m.wreck_hp = maxf(float(r["wk"]), 0.0)
	# 能力状态放在**第二遍**：还原原生体清单要按整车的块反查，所以得等所有行都落完。
	for pair in pairs:
		var m = pair[0]
		var r: Dictionary = pair[1]
		var ai = r.get("ai", null)
		if not (ai is Dictionary) or (ai as Dictionary).is_empty():
			continue
		for ab in m.def.abilities:
			ab.restore_state(m, ai, asm)


## 行 / 模块的配对键：定义 id + 局部原点（取整到 0.1 px，够区分同型件的不同位置）。
static func _row_key(r: Dictionary) -> String:
	return EvolutionRulesScript.key_of(
		StringName(String(r.get("def", ""))), _row_xform(r))


static func _module_key(m) -> String:
	return EvolutionRulesScript.key_of(m.def.id, m.local_xform)


## 把记录摊成 `vehicles.json` 的 prefab 形状（`specs` / `wiring` / `hull_index` / 可选 `vision`），
## 供 arena 生成**玩家主控车**（§26.12 P4）。
##
## **带核的那块排第一位**：arena 用 `asm.modules[0]` 当控制器，核心不在第一位就开不动。
## 记录里没有接线信息（快照只存模块与位姿），接线交给 `spawn_component` 的"构建即对接"。
## 没有核心的记录返回 `{}`——它只能随队，不能当主控车。
static func as_prefab(id: String) -> Dictionary:
	var rec := find(id)
	if rec.is_empty():
		return {}
	var specs := to_specs(rec)
	if specs.is_empty():
		return {}
	var hull := -1
	for i in specs.size():
		if (specs[i]["def"] as ModuleDef).is_core:
			hull = i
			break
	if hull < 0:
		return {}
	if hull != 0:
		var core_spec = specs[hull]
		specs.remove_at(hull)
		specs.insert(0, core_spec)
	var out := {"specs": specs, "wiring": [], "hull_index": 0}
	# 账本行**原样带出去**：specs 只描述"怎么造"，而行里的 `disabled` 才是"这块现在是什么状态"。
	# 调用方生成完装配体后要 `apply_rows()` 落一次，否则打瘫的模块进关卡又变成好的。
	out["rows"] = rec.get("modules", [])
	if rec.has("vision"):
		out["vision"] = float(rec["vision"])
	return out


## 这台车的**占地半径**（外接圆）：所有模块多边形顶点到装配体原点的最远距离。
## 进关卡时按它排开（§26.12 P4：编队一起放下来，不叠放），保证两车圆心距 ≥ 半径和就不会压住。
## 没有多边形列的老记录退回"按面积当圆"（√(area/π)），量级够用。
static func footprint_radius(v: Dictionary) -> float:
	var best := 0.0
	var area := 0.0
	for r in v.get("modules", []):
		if not (r is Dictionary) or not bool(r.get("alive", true)):
			continue
		area += float(r.get("area", 0.0))
		var poly = r.get("polygon", [])
		if not (poly is Array) or (poly as Array).is_empty():
			continue
		var pos: Array = r.get("pos", [0.0, 0.0])
		var xf := Transform2D(float(r.get("rot", 0.0)),
			Vector2(float(pos[0]), float(pos[1])))
		for p in poly:
			if p is Array and (p as Array).size() >= 2:
				best = maxf(best, (xf * Vector2(float(p[0]), float(p[1]))).length())
	if best > 0.0:
		return best
	return sqrt(maxf(area, 0.0) / PI)


## 巡航动能（焦耳）：E = ½ m v²（用户 2026-12-17 口径：巡航速度是"从 0 匀加速 60 s"得到的，
## 这段推进给出的动能除以 60 s 就是执行器的平均功率）。质量、速度都换算到 SI。
static func cruise_energy_joules(v: Dictionary) -> float:
	var c := cruise_of(v)
	if not bool(c["known"]):
		return 0.0
	var speed_ms := float(c["px_per_s"]) * M_PER_PX
	var mass_kg := float(c["mass"]) * KG_PER_MASS_UNIT
	return 0.5 * mass_kg * speed_ms * speed_ms


## 跑完一个格（30 m）要烧多少燃料 = 一次巡航加速的动能 ½mv² ÷ 1 格，**再乘发动机的省油系数**。
##   * 被运载（`carrier` 非空）→ 0：它不烧油（§26.3）；
##   * 净推力 ≤ 0（推不动）→ 0：不动就没做功；
##   * 省油系数是**发动机 buff**（记录上的 `fuel_scale`，默认 1）：母舰这类运载载具的发动机
##     在同等能耗下只烧 0.01 / 0.001（用户 2026-12-17 定，数值在 `hulls.json` 的 drive 里）。
##     它是数据属性，不是"重的车省油"这种物理推论。
static func fuel_per_cell(v: Dictionary) -> float:
	if not String(v.get("carrier", "")).is_empty():
		return 0.0
	var st := stats(v)
	if float(st["thrust"]) - float(st["friction"]) <= 0.0:
		return 0.0
	var e := cruise_energy_joules(v) * float(v.get("fuel_scale", 1.0))
	return e / FUEL_JOULES_PER_UNIT


## 走 1 px 要烧多少燃料。**消耗按轨迹长度累计**（用户 2026-12-17 定）：
## 不满一格、斜着走都按实际路程扣，不是整格计费。
static func fuel_per_px(v: Dictionary) -> float:
	return fuel_per_cell(v) / PX_PER_CELL


## 整支舰队走一格要烧多少燃料 = 所有"自己走"的载具之和（被搭载的计 0）。
static func fleet_fuel_per_cell() -> float:
	_ensure()
	var sum := 0.0
	for v in _vehicles:
		sum += fuel_per_cell(v)
	return sum


## 这台车的**包围盒**（装配体局部坐标，AABB）。
## 进关卡排开、空投落点判定都用它，而不是外接圆：母舰是 1800×1800 的**空心框**，
## 外接圆半径 1273 px 会把整个 3000 px 场地占满，任何小车都"塞不下"；
## 包围盒才是它真正占的地方。没有多边形列的老记录退回"按面积当正方形"。
static func footprint_box(v: Dictionary) -> Rect2:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for r in v.get("modules", []):
		if not (r is Dictionary) or not bool(r.get("alive", true)):
			continue
		var pts := _poly_points(r.get("polygon", []))
		if pts.is_empty():
			continue
		var pos: Array = r.get("pos", [0.0, 0.0])
		var xf := Transform2D(float(r.get("rot", 0.0)),
			Vector2(float(pos[0]), float(pos[1])))
		for p in pts:
			var q: Vector2 = xf * Vector2(p)
			lo = lo.min(q)
			hi = hi.max(q)
	if not (lo.is_finite() and hi.is_finite()):
		var side := sqrt(maxf(payload_of(v), 1.0))
		return Rect2(Vector2(-side, -side) * 0.5, Vector2(side, side))
	return Rect2(lo, hi - lo)


## 记录里的 `polygon` 列是**扁平浮点数组**（`[x0,y0,x1,y1,…]`，见 `_row_of`）。
## 老记录 / 手写记录写的是点数组，两种都认——只认一种的话，
## 真实记录会一个顶点都读不到、整条包围盒退化成"按面积当正方形"。
static func _poly_points(poly) -> Array:
	if not (poly is Array) or (poly as Array).is_empty():
		return []
	var out: Array = []
	if (poly as Array)[0] is Array:
		for p in poly:
			if p is Array and (p as Array).size() >= 2:
				out.append(Vector2(float(p[0]), float(p[1])))
		return out
	var i := 0
	while i + 1 < (poly as Array).size():
		out.append(Vector2(float(poly[i]), float(poly[i + 1])))
		i += 2
	return out


## 把一组包围盒排进场界 `bounds`，返回每台的**中心点**（与输入同序）。
## `origin` 是扫描起点（默认场界中心）——**必须传玩家进场点**：从码头左侧进场时，
## 把编队排到场地中心，玩家在左侧根本看不到队友（实测"航母没出现"就是这个）。
## `reserved` 是已经占住的盒子（主控车——它就该待在进场点，不参与重排）。
## `ghosts` 是**不挡别人的盒子**：运输舰的甲板本来就是给别人（包括敌人）活动的地方，
## 拿它的 AABB 去排斥小车，等于把队友全推到船外。ghost 自己仍要避开 `reserved` / 已占位。
## 两条实测教训（§26.12 P4）：
##   1) **面积大的先摆**：母舰 1800×1800 必须先落位，否则小车把附近占满，它只能被挤到墙外；
##   2) 每个盒子都必须 `bounds.encloses()`：贴边生成会被边界墙挤压，物理一推就飞出视野。
## 排不下（场地比盒子还小）就各摆放起点，宁可挤也不扔到场外看不见。
static func layout_boxes(bounds: Rect2, boxes: Array, origin := Vector2.INF,
		reserved: Array = [], ghosts: Array = []) -> Array:
	var order: Array = []
	for i in boxes.size():
		order.append(i)
	order.sort_custom(func(a, b):
		return (boxes[a] as Rect2).get_area() > (boxes[b] as Rect2).get_area())
	var out: Array = []
	out.resize(boxes.size())
	var placed: Array = []
	for p in reserved:
		placed.append(p)
	var centre := origin if origin.is_finite() else bounds.get_center()
	var step := 100.0
	var rings := int(ceil(maxf(bounds.size.x, bounds.size.y) / step)) + 1
	for i in order:
		var box: Rect2 = boxes[i]
		var half := box.size * 0.5
		# **超大件（宽或高超过场地一半）忽略起点、直接找场心**：母舰 1800 在 3120 的场地里
		# 无论怎么贴边都只剩几十 px 空隙，跟着进场点扫只会紧贴玩家（实测"又盖在我载具上"）。
		# 场心 + 玩家留在进场点 = 母舰左缘离玩家约 400 px，既看得见又不压人。
		var start := centre
		if box.size.x > bounds.size.x * 0.5 or box.size.y > bounds.size.y * 0.5:
			start = bounds.get_center()
		var pick := start
		if bounds.size.x >= box.size.x and bounds.size.y >= box.size.y:
			for ring in range(0, rings):
				var found := false
				for iy in range(-ring, ring + 1):
					for ix in range(-ring, ring + 1):
						if maxi(absi(ix), absi(iy)) != ring:
							continue
						var c: Vector2 = start + Vector2(float(ix), float(iy)) * step
						var r := Rect2(c - half, box.size)
						if not bounds.encloses(r):
							continue
						var ok := true
						for p in placed:
							if (p as Rect2).grow(30.0).intersects(r):
								ok = false
								break
						if ok:
							pick = c
							found = true
							break
					if found:
						break
				if found:
					break
		out[i] = pick
		# ghost（运输舰甲板）不占位：别的车可以停/开在它上面
		if not ghosts.has(box):
			placed.append(Rect2(pick - half, box.size))
	return out


## 把载具从舰队里删掉（阵亡 / 拆解）。
static func remove(id: String) -> bool:
	_ensure()
	for i in _vehicles.size():
		if String((_vehicles[i] as Dictionary).get("id", "")) == id:
			_vehicles.remove_at(i)
			for v in _vehicles:
				if String(v.get("carrier", "")) == id:
					v["carrier"] = ""
			_write()
			return true
	return false


## 开局把**玩家自己的默认载具**发进账本（只发一次）。
##
## 为什么要这一步：默认载具（`vehicles.json` 的 `player_demo`）是**每关由 arena 现造**的，
## 从来没走过 `fleet.gd::record()`，所以账本里一直是空的——舰队速度退回"步行"、
## 装配间没东西可拆。这台车是玩家本来就有的资产，本来就该在账本里。
##
## 模块行直接按 prefab 的 specs 抄（`_rows_from_specs` 会补 `spec` 下标与物理列），
## 所以之后实例化 / 分裂 / 改装都走与捕获船完全同一条路。
## 发不出去（载具表里没有这个 id）就把标记退回去，下次还能发。
static func ensure_starter(prefab := "player_demo", cell := Vector2i.ZERO) -> Dictionary:
	_ensure()
	var nope := {"ok": false, "reason": "", "id": ""}
	if _starter_given:
		nope["reason"] = "初始载具已经发过了"
		return nope
	if not _vehicles.is_empty():
		_starter_given = true
		_write()
		nope["reason"] = "舰队里已经有载具了"
		return nope
	var pre: Dictionary = Vehicles.get_prefab(StringName(prefab), Types.Faction.PLAYER)
	if pre.is_empty():
		nope["reason"] = "载具表里没有 %s" % prefab
		return nope
	var rows := _rows_from_specs(pre.get("specs", []), [])
	if rows.is_empty():
		nope["reason"] = "%s 没有可用模块" % prefab
		return nope
	var id := "npc:%s@%d,%d" % [prefab, cell.x, cell.y]
	_starter_given = true
	_vehicles.append({
		"id": id,
		"kind": "npc",
		"base": prefab,
		"npc": prefab,
		"blueprint": "",
		"cell": [cell.x, cell.y],
		"recorded_at": Time.get_datetime_string_from_system(true),
		"placement": {},
		"carrier": "",
		"modules": rows,
		# 标记一下它从哪来（不是捕获的）：以后想做"初始车不能被拆"之类的规则有据可依
		"starter": true,
	})
	_write()
	return {"ok": true, "reason": "", "id": id}


## 清空（重置战役进度 / 解散舰队）。
static func clear() -> void:
	_vehicles = []
	_res = _default_res()
	_stock = {}
	_starter_given = false
	_loaded = true
	_write()


# ---------------------------------------------------------------- 分裂结算（装配间）

## 一台融合体 → 两台独立载具（DESIGN §26.12，引擎侧 `BakeService.split_at` 的账本那一半）。
##
## `keep_body` / `other_body` 就是 `split_at().bodies` 里那两块，顺序无关：
## **含原控制核心的那一块**沿用原 id（舰队里那台车还是同一台，只是敌车被切走了），
## 另一块拿 `原 id#n` 当新 id（同格多台的唯一化后缀，`#2`、`#3`…）。
##
## 为什么主块不换 id：id 是"这台车"的身份（运载关系、战役位置都挂在它上面），
## 能不变就不变；设计稿说的"原融合体记录删除"指的是**融合体那台怪车不再是成员**，
## 而它切开后的主块正好接替这个位置。
##
## 返回 `{ok, reason, ids}`（ids = [主块 id, 副块 id]）。
static func split_record(id: String, keep_body, other_body) -> Dictionary:
	_ensure()
	var v := find(id)
	if v.is_empty():
		return {"ok": false, "reason": "舰队里没有 %s" % id, "ids": []}
	if not is_instance_valid(keep_body) or not is_instance_valid(other_body):
		return {"ok": false, "reason": "分裂的两块都得是活装配体", "ids": []}
	var rows_keep := snapshot_modules(keep_body)
	var rows_other := snapshot_modules(other_body)
	if rows_keep.is_empty() or rows_other.is_empty():
		return {"ok": false, "reason": "有一块没有模块快照", "ids": []}

	var other_id := _unique_id(id)
	v["modules"] = rows_keep
	# 副块的战役摆位：照抄主块的 placement，只把 x 挪开 200 px——
	# 两台在同格同点出兵会直接叠在一起（P4 出击）。摆位以后仍可改。
	var other := {
		"id": other_id,
		"kind": String(v.get("kind", "npc")),
		"base": String(v.get("base", "")),
		"npc": String(v.get("npc", "")),
		"blueprint": String(v.get("blueprint", "")),
		"cell": (v.get("cell", [0, 0]) as Array).duplicate(),
		"recorded_at": Time.get_datetime_string_from_system(true),
		"placement": _shifted_placement(v.get("placement", {})),
		"carrier": "",
		"modules": rows_other,
	}
	_vehicles.append(other)
	_write()
	return {"ok": true, "reason": "", "ids": [id, other_id]}


## `base_id#2`、`#3`… 里第一个没被占用的。分裂可以反复做，所以不能写死 `#2`。
static func _unique_id(base_id: String) -> String:
	var n := 2
	while not find("%s#%d" % [base_id, n]).is_empty():
		n += 1
	return "%s#%d" % [base_id, n]


## placement 深拷贝，`pos` 横移 200 px（只给分裂出来的副块用）。
static func _shifted_placement(placement) -> Dictionary:
	var out: Dictionary = {}
	if placement is Dictionary:
		out = (placement as Dictionary).duplicate(true)
	if out.get("pos") is Array and (out["pos"] as Array).size() >= 2:
		out["pos"] = [float(out["pos"][0]) + 200.0, float(out["pos"][1])]
	return out


# ---------------------------------------------------------------- 进化（养成型无人机）

## 这台载具**现在是什么形态**。真源只有一处：带 `LearningAI` 的那一行上写的 `form`；
## 没进化过时它是空的 → 退回记录里的 `base`。
## 形态 id 与载具 prefab id 同名（初型 = `drone_v1`），所以不需要第二张对照表。
static func current_form_of(rec: Dictionary) -> String:
	for r in rec.get("modules", []):
		if not (r is Dictionary):
			continue
		var ai = (r as Dictionary).get("ai", null)
		if not (ai is Dictionary):
			continue
		var f := String((ai as Dictionary).get("form", ""))
		if not f.is_empty():
			return f
	return String(rec.get("base", ""))


## 进化选项（**账本口径**，不建装配体）：当前形态能长成哪几种、各自还缺什么。
##
## 返回 `{ok, reason, form, form_label, materials, branches, random}`：
##   branches[i] = `{id, label, specialty, requires, missing, ready, reason}`
##   random      = `{ready, forms, bonus}`——只给"有几种可能"，**不给会变成哪一种**（§4.13）。
##
## 素材判定与执行进化同一份（`EvolutionRules.missing_materials`），差别只在行从哪来：
## 这里读账本行（`def` 是 id、材质在 `material` 列），执行时读活装配体行。
static func evolve_options(id: String) -> Dictionary:
	_ensure()
	var nope := {"ok": false, "reason": "", "form": "", "form_label": "",
		"materials": {}, "branches": [], "random": {"ready": false, "forms": [],
		"labels": [], "bonus": 0.0}}
	var rec := find(id)
	if rec.is_empty():
		nope["reason"] = "舰队里没有 %s" % id
		return nope
	var form := current_form_of(rec)
	if form.is_empty():
		nope["reason"] = "%s 没有形态记录（不是养成型载具）" % id
		return nope
	nope["form"] = form
	nope["form_label"] = Evolutions.label(StringName(form))
	var branches: Array = Evolutions.branches_of(StringName(form))
	if branches.is_empty():
		nope["reason"] = "形态「%s」没有进化分支（只进不退：这条线走到头了）" % nope["form_label"]
		return nope
	var counts := ext_material_counts(rec)
	var out: Array = []
	var ready_forms: Array = []
	var ready_labels: Array = []
	for b in branches:
		var miss: Dictionary = EvolutionRulesScript.missing_materials(b, counts)
		var ready: bool = (miss as Dictionary).is_empty()
		if ready:
			ready_forms.append(String(b["form"]))
			ready_labels.append(String(b["label"]))
		out.append({
			"id": String(b["id"]),
			"label": String(b["label"]),
			"specialty": (b["specialty"] as Array).duplicate(),
			"requires": (b["requires"] as Dictionary).duplicate(),
			"missing": miss,
			"ready": ready,
			"reason": "" if ready else "缺 %s" % _materials_text(miss),
		})
	return {"ok": true, "reason": "", "form": form,
		"form_label": String(nope["form_label"]), "materials": counts,
		"branches": out,
		"random": {"ready": not ready_forms.is_empty(), "forms": ready_forms,
			"labels": ready_labels, "bonus": EvolutionRulesScript.BONUS_BUDGET}}


## 外挂件的材质计数（账本口径）。原生体不算"玩家交出去的代价"，
## 判据与执行进化时同一条：带 `LearningAI` 的那一行记着原生体的身份键清单
## （`ai.native_uids`，见 `LearningAI.persistent_state`）；没记过 = 只有它自己。
static func ext_material_counts(rec: Dictionary) -> Dictionary:
	var rows: Array = rec.get("modules", [])
	var native := {}
	var ai_row := -1
	for i in rows.size():
		if not (rows[i] is Dictionary) or not bool((rows[i] as Dictionary).get("alive", true)):
			continue
		var ai = (rows[i] as Dictionary).get("ai", null)
		if not (ai is Dictionary):
			continue
		ai_row = i
		var keys = (ai as Dictionary).get("native_uids", [])
		if keys is Array:
			for k in keys:
				native[String(k)] = true
		break
	var out := {}
	for i in rows.size():
		if not (rows[i] is Dictionary):
			continue
		var r: Dictionary = rows[i]
		if not bool(r.get("alive", true)):
			continue
		if ai_row >= 0:
			var is_native: bool = native.has(_row_key(r))
			if i == ai_row and native.is_empty():
				# 还没进化过：原生体清单没有落盘，默认就是学习主体自己
				is_native = true
			if is_native:
				continue
		var mat := String(r.get("material", ""))
		if mat.is_empty():
			continue
		out[StringName(mat)] = int(out.get(StringName(mat), 0)) + 1
	return out


## 执行进化（`bake.evolve` + 账本回写）。
##
## `branch_id`：
##   * 空 或 `"random"` → 在**已满足素材条件**的分支里随机抽一条，并给新形态带一份
##     永久加成（§4.13：定向 100% 基准 / 随机 1.1~1.2×，§4.14 的算法在 `EvolutionRules`）；
##   * 具体分支 id → 定向进化，不带加成。
##
## `rng` 只为测试与回放留口：传同一个种子就得到同一次随机（联机对局不需要，各端各自算）。
##
## 返回 `{ok, reason, branch, form, random, bonus, consumed, result, ledger}`。
static func evolve(id: String, body, bake, branch_id := "", rng = null) -> Dictionary:
	if not is_instance_valid(body) or bake == null:
		return {"ok": false, "reason": "没有装配体或烘焙服务", "branch": "", "form": ""}
	_ensure()
	var rec := find(id)
	if rec.is_empty():
		return {"ok": false, "reason": "舰队里没有 %s" % id, "branch": "", "form": ""}
	var entry: Dictionary = AbilitiesScript.LearningAI.of(body.modules)
	if entry.is_empty():
		return {"ok": false, "reason": "这台车上没有学习型 AI：只有养成型载具能进化",
			"branch": "", "form": ""}
	var ai = entry["ability"]
	var ai_mod = entry["module"]
	var form := String(ai_mod.get_state(ai.form_key, ""))
	if form.is_empty():
		form = String(rec.get("base", ""))
	var branches: Array = Evolutions.branches_of(StringName(form))
	if branches.is_empty():
		return {"ok": false, "reason": "形态「%s」没有进化分支"
			% Evolutions.label(StringName(form)), "branch": "", "form": form}
	# 行与素材池：原生体 = 学习型 AI 自己记的那一份（没记过 = 只有它自己）
	var rows: Array = []
	for m in body.modules:
		rows.append({"def": m.def, "xform": m.local_xform, "uid": m.uid})
	var natives: Array = ai.native_uids_of(ai_mod)
	var ext: Array = []
	for i in rows.size():
		if not natives.has(int(rows[i]["uid"])):
			ext.append(i)
	var ready_idx: Array = EvolutionRulesScript.branches_ready(branches, rows, ext)
	var random := branch_id.is_empty() or branch_id == "random"
	var gen = rng if rng is RandomNumberGenerator else null
	if gen == null:
		gen = RandomNumberGenerator.new()
		gen.randomize()
	var pick := -1
	if random:
		if ready_idx.is_empty():
			return {"ok": false, "reason": "没有满足素材条件的分支：先在车上挂够素材件",
				"branch": "", "form": form}
		pick = int(ready_idx[gen.randi_range(0, ready_idx.size() - 1)])
	else:
		for i in branches.size():
			if String((branches[i] as Dictionary).get("id", "")) == branch_id:
				pick = i
				break
		if pick < 0:
			return {"ok": false, "reason": "没有这个分支：%s" % branch_id,
				"branch": "", "form": form}
		if not ready_idx.has(pick):
			var counts := EvolutionRulesScript.material_counts(rows, ext)
			var miss: Dictionary = EvolutionRulesScript.missing_materials(branches[pick], counts)
			return {"ok": false, "reason": "素材不够，拒绝进化（缺 %s）" % _materials_text(miss),
				"branch": branch_id, "form": form}
	var branch: Dictionary = branches[pick]
	var target := String(branch["form"])
	# `consume_of` 给的是**行下标**（它按 uid 排序挑件），`bake.evolve` 要的是 **uid**：
	# 两者只在"这一局刚生成"时偶然相等，直接传会吃错件（吃成谁全看 uid 计数器走到哪）。
	var eat_rows: Array = EvolutionRulesScript.consume_of(branch, rows, ext)
	var consume: Array = []
	for i in eat_rows:
		consume.append(int(rows[int(i)]["uid"]))
	if not (branch["requires"] as Dictionary).is_empty() and consume.is_empty():
		return {"ok": false, "reason": "素材件不够，拒绝进化（绝不部分吸收）",
			"branch": String(branch["id"]), "form": form}
	var faction: int = Types.Faction.PLAYER
	if body.controller_module != null:
		faction = int(body.controller_module.faction)
	var form_rows: Array = Evolutions.rows(StringName(target), faction)
	if form_rows.is_empty():
		return {"ok": false, "reason": "形态「%s」造不出来（内容表缺件）"
			% Evolutions.label(StringName(target)), "branch": String(branch["id"]), "form": form}
	var bonus := {}
	if random:
		bonus = EvolutionRulesScript.variant_bonus(branch["specialty"], gen)
	var res: Dictionary = bake.evolve(body, {
		"native_uids": natives,
		"form": form_rows,
		"consume": consume,
		"form_id": target,
		"variant_bonus": bonus,
	})
	if not bool(res.get("ok", false)):
		return {"ok": false, "reason": String(res.get("reason", "")),
			"branch": String(branch["id"]), "form": form}
	# 账本当场回写：下一关 / 装配间再看到的就是进化后的这台车（含形态与加成）
	var ledger: Dictionary = resync(id, body)
	return {"ok": true, "reason": "", "branch": String(branch["id"]), "form": target,
		"form_label": Evolutions.label(StringName(target)),
		"random": random, "bonus": bonus, "consumed": int(res.get("consumed", 0)),
		"result": res, "ledger": ledger}


## 材质的显示名（界面写"装甲"而不是"armor"）。
static func material_label(mat) -> String:
	return Materials.label(StringName(String(mat)))


## 一份 `{material: 件数}` 的中文说法（"装甲 1 · 武器 2"）。
static func _materials_text(miss: Dictionary) -> String:
	var parts := PackedStringArray()
	for mat in miss.keys():
		parts.append("%s %d" % [Materials.label(StringName(mat)), int(miss[mat])])
	return " · ".join(parts)


# ---------------------------------------------------------------- 模块行

## 一块模块上**能力声明的跨关状态**（`ModuleAbility.persistent_state`）。
##
## 账本不列任何具体能力的字段：它只挨个问一遍"你要存什么"，把返回的字典合在一行里。
## 于是新增一个带永久状态的能力（学习、进化、以后的科技）不需要改账本，
## 而富尔顿这种**纯场上临时量**的能力默认返回空字典，一个字节都不写。
static func _persist_of(m, asm) -> Dictionary:
	var out := {}
	for ab in m.def.abilities:
		var st = ab.persistent_state(m, asm)
		if st is Dictionary:
			for k in (st as Dictionary).keys():
				out[String(k)] = (st as Dictionary)[k]
	return out


## 一行模块：结构量（area / mass / 抓地）与"活着没"。
## `passable` 是**实例**语义（船体墙被打穿后就地变地板），所以问实例不问定义。
static func _row_of(def: ModuleDef, xform: Transform2D, passable: bool, alive: bool,
		spec := -1) -> Dictionary:
	var poly: Array = []
	for p in def.polygon:
		poly.append(p.x)
		poly.append(p.y)
	var out := {
		"def": String(def.id),
		# 出生规格下标：在 `Mothership.build_specs` / `Vehicles.get_prefab` 那份清单里的位置。
		# 装配间实例化（§26.12）靠它把**真定义**取回来——推进器、端口、装进墙里的炮都在定义上；
		# 母舰的履带、地板、墙是蓝图现造的，拿 def id 去 `modules.json` 查根本查不回来。
		"spec": spec,
		"pos": [xform.origin.x, xform.origin.y],
		"rot": rad_to_deg(xform.get_rotation()),
		# 兜底形状与材质：规格对不上时（蓝图改过 / 锻造件 / 老存档）至少还能摆出来看。
		"polygon": poly,
		"material": String(def.material),
		"area": def.area(),
		"mass": def.mass * (1.0 if def.ballistic else AssemblyBody.MASS_SCALE),
		"thrust": _forward_thrust(def),
		"grip": def.grip,
		"fallback": def.fallback_grip,
		"grip_scale": def.grip_scale,
		"passable": passable,
		"alive": alive,
		# 是不是核心。界面据此标"这台能不能开"（§26.10：核心被禁用 = 无核，是资产不是废铁）。
		"core": def.is_core,
		# 无线能力：`bank_size > 0` 就是无线模块（tx/rx 槽）。无核的载具靠它出击（§26.12）。
		"wireless": ModuleAbility.param_value(def, "bank_size") > 0,
	}
	# 镜像件只记轴（§23.8）：多边形已经翻过、定义不落盘，重建时按这个轴现场派生。
	# 不记的话，装到车底 / 右舷的那件重建回来会翻回原样（端口、炮管跟着错位）。
	if not String(def.mirror_axis).is_empty():
		out["mirror"] = String(def.mirror_axis)
	return out


## 满油门直行时这块模块出多少推力（牛顿）。
## 与 `AssemblyBody._apply_thrust` 的通道口径一致（油门 +1、舵量 0）：
## 差速 / 前进组 / 前进矢量点火；侧移轴为 0、倒车件与纯转向件不点火。
static func _forward_thrust(def: ModuleDef) -> float:
	var sum := 0.0
	for spec in def.thrusters:
		if spec.reverse:
			continue
		match spec.channel:
			ModuleDef.CH_STRAFE, ModuleDef.CH_TVC_REV, ModuleDef.CH_TURN:
				continue
		sum += spec.max_force
	return sum


## 按"蓝图 / 载具表"重建模块行（老存档迁移用：那时候只有 placement，没有活装配体）。
static func _rows_from_placement(kind: String, base: String, placement: Dictionary) -> Array:
	var specs: Array = []
	if kind == "hull":
		var lay: Dictionary = Mothership.blueprint(StringName(base))
		if lay.is_empty():
			return []
		specs = Mothership.build_specs(lay)
	else:
		var npc: Dictionary = _npc_entry(base)
		var pre: Dictionary = {}
		if not npc.is_empty():
			pre = Vehicles.get_prefab(
				StringName(String(npc.get("vehicle", ""))), Types.Faction.PLAYER)
		if pre.is_empty():
			# 载具 id 直连（初始载具 `player_demo` 不在 npcs.json 里）
			pre = Vehicles.get_prefab(StringName(base), Types.Faction.PLAYER)
		if pre.is_empty():
			return []
		specs = pre.get("specs", [])
	return _rows_from_specs(specs, placement.get("missing", []))


static func _rows_from_specs(specs: Array, missing) -> Array:
	var drop := {}
	if missing is Array:
		for i in missing:
			drop[int(i)] = true
	var rows: Array = []
	for i in specs.size():
		if drop.has(i):
			continue  # 上一局已经析构的模块：重建时直接不装（与 `level_loader` 同口径）
		var sp = specs[i]
		if not (sp is Dictionary):
			continue
		var d: ModuleDef = sp.get("def")
		if d == null:
			continue
		# 蓝图 / 载具表里的定义是**出厂态**：质量还是构造函数里的占位值 1.0，
		# 真正的质量要等 `bake_service.make_module` 调 `apply_physical_model()`。
		# 重建路径没有烘焙，所以在这里补一次（结构件幂等；抛射体 / 可通行件自动跳过）。
		d.apply_physical_model()
		var xf: Transform2D = sp.get("xform", Transform2D.IDENTITY)
		rows.append(_row_of(d, xf, d.no_collision, true, i))
	return rows


# ---------------------------------------------------------------- 实例化（装配间）

## 记录 → 真装配体的模块清单，格式就是 `BakeService.spawn_component` 要的 specs
## （装配间 P5/P9 的地基，DESIGN §26.12：没有真装配体就没有"接缝"可点）。
##
## 取定义的三条路，按优先级：
##   ① 行里记了 `spec`（出生规格下标）→ 取那份规格的**原样副本**（`forward` / `contain` 都在）。
##      母舰墙里装着的那门炮就是这样回来的——它在快照里没有自己的行，只活在规格里。
##   ② 没下标（从活装配体抄的快照走这条）→ 在规格清单里按 **def id 相同 + 位置最近** 一一配对。
##   ③ 两条都落空 → 用行里抄下的 polygon / 材质 / 物理列造一份**一次性兜底定义**：
##      能摆、能画、能算质量，但没有推进器与端口。它的用途只是"在装配间里占住这块形状"，
##      载荷与速度读的是记录本身，不受影响。
##
## 位姿一律取**记录里的**，不取规格里的：损伤、被撞歪、被拆过的布局都要能原样复原。
## 位姿是装配体局部坐标，调用方拿到 specs 后自己决定整台车摆哪儿。
static func to_specs(v: Dictionary) -> Array:
	var source := _source_specs(String(v.get("kind", "")), String(v.get("base", "")))
	var used := {}
	var out: Array = []
	for r in v.get("modules", []):
		if not (r is Dictionary) or not bool(r.get("alive", true)):
			continue  # 已经打没的模块不重建（快照本来只该有活着的，防御一下）
		var sp := _spec_for_row(r, source, used)
		sp["xform"] = _row_xform(r)
		if not sp.has("faction"):
			sp["faction"] = Types.Faction.PLAYER
		out.append(sp)
	return out


## 把一个载具记录实例化成真的装配体（返回 null = 这台车还没有模块快照）。
## **预览与实战同一条路**：造完就把行里的状态落上去，打瘫的模块在装配间里也是暗的，
## 而不是"装配间看着好的、进关卡才发现是残骸"。
static func instantiate(bake, id: String) -> AssemblyBody:
	if bake == null:
		return null
	var rec := find(id)
	var sp := to_specs(rec)
	if sp.is_empty():
		return null
	var asm: AssemblyBody = bake.spawn_component(sp)
	if asm == null:
		return null
	apply_rows(asm, rec.get("modules", []))
	asm.refresh_after_damage()
	return asm


## 出生规格清单（与入库时 `_rows_from_specs` 用的是**同一个顺序**，所以 `spec` 下标可比）。
## 查不到返回空数组——这时实例化只能走兜底定义。
static func _source_specs(kind: String, base: String) -> Array:
	# 没有出生模板的载具（装配间新建 / 纯手工拼的）没有规格清单：
	# 直接走 `_fallback_spec` 按内容表重建，不去载具表里查空 id（查询会报"未知载具"）。
	if base.strip_edges().is_empty():
		return []
	if kind == "hull":
		var lay: Dictionary = Mothership.blueprint(StringName(base))
		if lay.is_empty():
			return []
		return Mothership.build_specs(lay)
	var pre: Dictionary = {}
	var npc: Dictionary = _npc_entry(base)
	if not npc.is_empty():
		pre = Vehicles.get_prefab(
			StringName(String(npc.get("vehicle", ""))), Types.Faction.PLAYER)
	if pre.is_empty():
		# 不是 NPC 名，而是**载具 id 直连**（初始载具 `player_demo` 就是这种：它不在 npcs.json 里）
		pre = Vehicles.get_prefab(StringName(base), Types.Faction.PLAYER)
	if pre.is_empty():
		return []
	return pre.get("specs", [])


static func _spec_for_row(r: Dictionary, source: Array, used: Dictionary) -> Dictionary:
	# 镜像件：出生规格里那份定义是**未翻面的原件**，不能拿来顶替（会翻回去、端口错位）。
	# 镜像只记轴，按轴重新派生一份完整定义。
	if not String(ModuleDefs.mirror_axis_of(r.get("mirror", false))).is_empty():
		return _fallback_spec(r)
	var idx := int(r.get("spec", -1))
	if idx >= 0 and idx < source.size() and not used.has(idx):
		var sp = source[idx]
		if sp is Dictionary and sp.get("def") != null \
				and String((sp["def"] as ModuleDef).id) == String(r.get("def", "")):
			used[idx] = true
			return (sp as Dictionary).duplicate()
	# 没有下标 / 下标指错了（老存档、蓝图改过）：按 id + 位置最近配对，一对一消耗
	var want := String(r.get("def", ""))
	var pos := _row_xform(r).origin
	var best := -1
	var best_d := INF
	for i in source.size():
		if used.has(i):
			continue
		var sp = source[i]
		if not (sp is Dictionary) or sp.get("def") == null:
			continue
		if String((sp["def"] as ModuleDef).id) != want:
			continue
		var sx: Transform2D = sp.get("xform", Transform2D.IDENTITY)
		var dist := sx.origin.distance_to(pos)
		if dist < best_d:
			best_d = dist
			best = i
	if best >= 0:
		used[best] = true
		return (source[best] as Dictionary).duplicate()
	return _fallback_spec(r)


## 兜底定义：**先问内容表**（`modules.json` 里有这个 id 就按完整定义重建），
## 再退到"只有结构量"的形状件（老存档 / 内容表里已经删掉的 id）。
##
## 为什么要有第一档：账本里会出现"出厂清单里没有的模块"——关卡里加装的近防塔、
## 从别人车上拆下来焊上的件。只按形状重建会让它变成一块**没有炮塔、没有武器**的钢板：
## 配置界面里看着还在，实际进关卡却打不了（用户 2026-12-17 报的"近防炮画不出来"同一个根）。
static func _fallback_spec(r: Dictionary) -> Dictionary:
	var id := StringName(String(r.get("def", "")))
	var mirror := ModuleDefs.mirror_axis_of(r.get("mirror", false))
	if not String(id).is_empty() and ModuleDefs.has(id):
		var full := ModuleDefs.get_module(id, {}, int(r.get("faction", -1)), mirror)
		if full != null:
			return {"def": full}
	var d := ModuleDef.new()
	d.id = StringName(String(r.get("def", "core:unknown")))
	var flat = r.get("polygon", [])
	var pts := PackedVector2Array()
	if flat is Array:
		for i in range(0, (flat as Array).size() - 1, 2):
			pts.append(Vector2(float(flat[i]), float(flat[i + 1])))
	if pts.size() < 3:
		pts = ModuleDef.make_rect(20.0, 20.0)
	d.polygon = pts
	d.material = StringName(String(r.get("material", "armor")))
	d.mass = float(r.get("mass", 1.0))
	d.grip = float(r.get("grip", 0.0))
	d.fallback_grip = float(r.get("fallback", 150.0))
	d.grip_scale = float(r.get("grip_scale", 1.0))
	d.no_collision = bool(r.get("passable", false))
	# 核心标记必须带上：装配间"每侧至少一核"的判据读的是 `def.is_core`，
	# 兜底件丢了这一位，看起来合法的接缝会被判成"没核"。
	d.is_core = bool(r.get("core", false))
	return {"def": d}


## 一行记录 → 一份**只给界面摆件用**的模块定义（形状 / 端口 / 推进器都在）。
## 与重建同一条优先级（内容表含镜像轴 → 行里抄下的形状），但**不造物理**：
## 装配间画的是"这辆车现在长什么样"，真装配体仍由 `to_specs` + `instantiate` 造。
static func module_def_of_row(r: Dictionary, faction := -1) -> ModuleDef:
	if not (r is Dictionary):
		return null
	var row: Dictionary = (r as Dictionary).duplicate(true)
	if faction >= 0:
		row["faction"] = faction
	return _fallback_spec(row).get("def")


## 造一行记录（新件 / 拆分出来的件）。装配间不该自己拼行字段——那是账本的口径。
static func make_row(def: ModuleDef, xform: Transform2D) -> Dictionary:
	return _row_of(def, xform, def.no_collision, true)


## 行里的位姿（装配体局部坐标）。
static func _row_xform(r: Dictionary) -> Transform2D:
	var p = r.get("pos", [0.0, 0.0])
	var x := 0.0
	var y := 0.0
	if p is Array and (p as Array).size() >= 2:
		x = float(p[0])
		y = float(p[1])
	return Transform2D(deg_to_rad(float(r.get("rot", 0.0))), Vector2(x, y))


## npc id → npcs.json 里那一条（迁移时用它找"这个 NPC 开的是什么载具"）。
## 2026-12-30 分家：主表查不到再查 data/test/npcs_test.json（测试靶位）。
static func _npc_entry(npc_id: String) -> Dictionary:
	for path in [NPC_PATH, "data/test/npcs_test.json"]:
		var text := ContentResolver.read_text(path)
		if text.is_empty():
			continue
		var parsed = JSON.parse_string(text)
		if not (parsed is Dictionary):
			continue
		for e in parsed.get("npcs", []):
			if e is Dictionary and String(e.get("id", "")) == npc_id:
				return e
	return {}


# ---------------------------------------------------------------- 落盘

static func _default_res() -> Dictionary:
	var out := {}
	for k in RES_KINDS:
		out[String(k)] = 0.0
	# 燃料要有起步量，否则进战略图第一步就走不动（其余资源从 0 开始，靠打/拆获得）。
	out["fuel"] = STARTER_FUEL
	return out


static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	_vehicles = []
	_res = _default_res()
	_stock = {}
	_starter_given = false
	var doc := _read_json(PATH)
	if doc.is_empty():
		_migrate()
		return
	var arr = doc.get("vehicles", [])
	_vehicles = arr if arr is Array else []
	_starter_given = bool(doc.get("starter_given", false))
	# 模块库存：老档没有这一项就是空库存（不按资源桶猜——那个桶已经废弃）
	var stock = doc.get("module_stock", {})
	if stock is Dictionary:
		for k in (stock as Dictionary).keys():
			var n := int((stock as Dictionary)[k])
			if n > 0:
				_stock[String(k)] = n
	# 老档没有 `fuel_scale`：按蓝图补上（母舰是 0.01，其它 1.0），否则老档里的母舰会按 1 倍烧油。
	for v in _vehicles:
		if v is Dictionary and not (v as Dictionary).has("fuel_scale"):
			(v as Dictionary)["fuel_scale"] = _fuel_scale_of(
				String(v.get("kind", "")), String(v.get("base", "")))
	var res = doc.get("resources", {})
	if res is Dictionary:
		for k in RES_KINDS:
			_res[String(k)] = float((res as Dictionary).get(String(k), 0.0))
	# 老档没有燃料这一项（或刚好为 0）：补上起步量，否则一进战略图就走不动。
	if float(_res.get("fuel", 0.0)) <= 0.0:
		_res["fuel"] = STARTER_FUEL


## 重新从盘上读（测试与"外部改了存档"用）。
static func reload() -> void:
	_loaded = false
	_ensure()


static func save() -> bool:
	_ensure()
	return _write()


## 从旧档 `fleet.json` 只读迁移。旧文件**保留原样不再写**（§26.1）。
## 返回迁过来的台数。
static func _migrate() -> int:
	var doc := _read_json(LEGACY_PATH)
	if doc.is_empty():
		return 0
	var ships = doc.get("ships", [])
	if not (ships is Array):
		return 0
	var n := 0
	for ship in ships:
		if not (ship is Dictionary):
			continue
		var r := import_ship(ship)
		if bool(r.get("ok", false)):
			n += 1
	return n


static func _read_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text)
	return parsed if parsed is Dictionary else {}


static func _write() -> bool:
	var dir := PATH.get_base_dir()
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir)):
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(PATH, FileAccess.WRITE)
	if f == null:
		push_error("[fleet] 写不了 %s（错误码 %d）" % [PATH, FileAccess.get_open_error()])
		return false
	f.store_string(JSON.stringify({
		"schema": SCHEMA,
		"resources": _res,
		"module_stock": _stock,
		"vehicles": _vehicles,
		"starter_given": _starter_given,
	}, "\t", false) + "\n")
	f.close()
	return true
