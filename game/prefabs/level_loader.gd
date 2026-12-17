extends RefCounted

## 关卡加载器（数据层）：`map.json` + `npcs.json` + `level.json` → 场上的墙、NPC、玩家出生点。
##
## 加载顺序就是关卡的定义顺序：
##   1. 读关卡，找到它用的地图；
##   2. 按地图铺地形（墙 / 矮障碍 / 标记），顺手记下出生点标记；
##   3. 按 NPC 表摆 NPC（载具 + AI 枚举 + 与玩家的关系）；
##   4. 地图上有 player 出生点 → 把玩家放到它的正中；该模式下要"拆"的出生点随即析构；
##   5. 返回本关清单，物理帧循环由引擎自己跑（内容层只负责摆场 + 每帧 tick）。
##
## `host` = game 节点（与 `levels/*.gd` 的约定一致），本文件只读它的公开面：
## `bake` / `assemblies` / `controllers` / `players` / `player_assembly` / `nature_rects()`。
##
## AI 是**预制代码里的枚举**：JSON 只能从 `AI_KINDS` 里挑一个，不能凭空造行为。

## 相对内容根（`content/`）的路径：外部同名文件优先，由 ContentResolver 决定从哪读。
const MAP_PATH := "data/world/maps.json"
const NPC_PATH := "data/units/npcs.json"
const LEVEL_PATH := "data/levels.json"
## 单关文件目录：`data/levels/<id>.json`，整个文件就是一关（不套 levels 数组）。
const LEVEL_DIR := "data/levels"

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifestScript = preload("res://game/framework/content_manifest.gd")

const NatureMaterialsScript = preload("res://game/prefabs/nature_materials.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const VehiclePrefabsScript = preload("res://game/prefabs/vehicles.gd")
const MothershipScript = preload("res://game/prefabs/mothership.gd")
const VisionAIScript = preload("res://game/ai/vision_ai.gd")
const NatureMarkerScript = preload("res://engine/sim/world/nature_marker.gd")
## 玩家出生点标记：**只有位置**。生不生成玩家、生成后拆不拆，是引擎的事。
const PlayerSpawnNatureScript = preload("res://game/prefabs/player_spawn_nature.gd")
## 事件区的注册表（DESIGN §25.13）：数据里写 `kind=event, event=<id>`，这里决定建哪个子类。
## 加新事件（占领 / 补给 / 伏击）= 写一个 `EventNature` 子类 + 这里加一行，加载器不用改。
const EvacPointScript = preload("res://game/prefabs/evac_point.gd")
const EVENT_KINDS := {
	&"evac": EvacPointScript,
}
## 战役进出口（DESIGN §25.16）：四边自动生成，同一种口不分进出。
const EntryExitNatureScript = preload("res://game/prefabs/entry_exit_nature.gd")
const CampaignPlan = preload("res://engine/strategy/campaign_plan.gd")
const StrategyLevelForge = preload("res://engine/strategy/level_forge.gd")
## 无主载具的模块行 → specs（`loose` 条目整份存的是 `PlayerFleet` 的快照形状）。
const PlayerFleetScript = preload("res://engine/strategy/player_fleet.gd")
## 绘制层级表：运输舰（甲板）要压在载具下面，见文件头说明。
const DrawLayers = preload("res://engine/view/draw_layers.gd")

## 可用的 AI 行为（预制枚举）。`hunter` = 看见玩家才追、车头开车、炮塔独立打；
## `static` = 不挂控制器，只有炮塔自己转（哨戒/炮台）；`idle` = 什么都不做（摆件/友军）。
const AI_KINDS := [&"hunter", &"static", &"idle"]

static var _maps: Dictionary = {}
static var _npcs: Dictionary = {}
static var _levels: Dictionary = {}
static var _loaded := false


static func map_ids() -> Array:
	_ensure()
	return _maps.keys()


static func npc_ids() -> Array:
	_ensure()
	return _npcs.keys()


static func level_ids() -> Array:
	_ensure()
	return _levels.keys()


## 单关文件的位置（相对 `content/`）。`data/levels/<id>.json` = 一关，
## 地图 / NPC / 载具 / 模块全部照旧从各自的表里查 —— 所以"加一关"只是多一个文件。
static func level_path(level_id: StringName) -> String:
	return "%s/%s.json" % [LEVEL_DIR, String(level_id)]


## 这一关的定义：**先看这一局选的关卡文件**（任意文件夹，整个文件就是一关），
## 再看单关文件 `data/levels/<id>.json`，都没有才回 `level.json` 的 `levels` 表里查。
static func level_def(level_id: StringName) -> Dictionary:
	_ensure()
	var active := ContentResolver.level_file()
	if not active.is_empty():
		return _parse_active(active)
	var key := String(level_id)
	var rel := level_path(level_id)
	if not ContentResolver.source_of(rel).is_empty():
		var text := ContentResolver.read_text(rel)
		var parsed = JSON.parse_string(text) if not text.is_empty() else null
		if not (parsed is Dictionary):
			push_error("[level] %s 不是合法 JSON 对象" % rel)
			return {}
		if String(parsed.get("id", "")) != key:
			push_error("[level] %s 的 id=%s 与文件名对不上（应为 %s）"
				% [rel, String(parsed.get("id", "")), key])
			return {}
		return parsed
	return _levels.get(key, {})


## 读"这一局选的"关卡文件。它不在任何内容根里也没关系——是用户点名的那个文件。
static func _parse_active(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		push_error("[level] 打不开关卡文件 %s（错误码 %d）" % [path, FileAccess.get_open_error()])
		return {}
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("[level] 关卡文件 %s 不是合法 JSON 对象" % path)
		return {}
	return parsed


## 载入一关。mode 留空则用 level.json 里写的 `mode`。
## 返回：
##   level / mode / spawn / spawn_consumed / spawns
##   walls / low_obstacles / markers  → 建了多少块（自检用）
##   npcs                            → 每个 NPC 的记录 {npc, asm, ai, controller, faction}
##   hunters / hunter_asms           → 其中带追击 AI 的那些（关卡脚本要它们算胜负）
static func load_level(host, level_id: StringName, mode := "") -> Dictionary:
	# 先走一遍内容清单：缺文件 / 断引用时能给出**祖先链**（谁引用了它），
	# 比逐个 loader 各报一句更好定位；清单本身也留给联机做内容差集。
	var manifest := ContentManifestScript.build(level_id)
	ContentManifestScript.report(manifest)
	_ensure()
	var key := String(level_id)
	var out := {
		"level": key, "mode": mode, "spawn": null, "spawn_consumed": false, "spawns": {},
		"walls": 0, "low_obstacles": 0, "markers": 0, "events": 0,
		"npcs": [], "hunters": [], "hunter_asms": [], "hulls": [], "loose": [],
		"wall_bodies": {}, "regions": [], "events_by_index": {},
		"manifest": manifest,
	}
	var lv: Dictionary = level_def(level_id)
	if lv.is_empty():
		push_error("[level] 没有可用的关卡 id=%s（%s 或 %s）" % [key, LEVEL_PATH, level_path(level_id)])
		return out
	if mode.is_empty():
		mode = String(lv.get("mode", "story"))
	out["mode"] = mode
	# 这一关是从哪个文件读出来的：离开战术图时按它回写副本（撤离点会先清掉"当前关卡"，
	# 所以不能到那时再去问 ContentResolver 要路径）。
	out["source_path"] = ContentResolver.level_file()
	# 关卡文件里带 `regions` 时**以它为准**：那是这一格被持久化过的地形快照
	# （炸塌的墙已经不在里面了），只有还没落过快照的关卡才回退去读 `maps.json`。
	var map_res := _build_map(host, String(lv.get("map", "")), lv.get("regions", null))
	out["walls"] = map_res["walls"]
	out["low_obstacles"] = map_res["low_obstacles"]
	out["markers"] = map_res["markers"]
	out["events"] = map_res["events"]
	out["spawns"] = map_res["spawns"]
	out["wall_bodies"] = map_res["wall_bodies"]
	out["regions"] = map_res["regions"]
	out["events_by_index"] = map_res["events_by_index"]
	out["boundary_bodies"] = map_res["boundary_bodies"]
	if int(out["events"]) > 0:
		print("[level] 事件区 %d 块（不影响物理）" % int(out["events"]))
	# 战役：四边自动生成进出口（玩家进出都走它，不用 PlayerSpawnNature）。
	if _is_campaign():
		_add_entry_zones(host, out["regions"], out)
	_restore_event_states(out, lv)
	_restore_wall_hp(out, lv)

	# 大型载具（母舰）：关卡只说"哪一型蓝图、摆哪儿"，几何全在母舰蓝图表里。
	# 放在 NPC 之后、玩家出生之前：船先就位，玩家落点才有东西可看。
	for p in lv.get("hulls", []):
		if not (p is Dictionary):
			continue
		var hull_rec := _spawn_hull(host, p)
		if not hull_rec.is_empty():
			out["hulls"].append(hull_rec)
			_exempt_boundary(hull_rec["asm"], out["boundary_bodies"])

	# 「无主载具」（DESIGN §25.15 / §26.12）：从外面带进这一格、模板里没有的装配体——
	# 出击编队随队生成的车、玩家上一趟丢下的载具。它们存的是**模块行本身**，
	# 所以改装/损伤原样回来；这类东西不生成就会"凭空消失"（用户 2026-12-17 报的 bug）。
	for p in lv.get("loose", []):
		if not (p is Dictionary):
			continue
		var loose_rec := _spawn_loose(host, p)
		if not loose_rec.is_empty():
			out["loose"].append(loose_rec)

	for p in lv.get("npcs", []):
		if not (p is Dictionary):
			continue
		var rec := _spawn_npc(host, p)
		if rec.is_empty():
			continue
		out["npcs"].append(rec)
		if rec["ai"] != null:
			out["hunters"].append(rec["ai"])
			out["hunter_asms"].append(rec["asm"])

	_respawn_player(host, lv, map_res["spawns"], mode, out)
	# 把这次加载的现场记录挂在 host 上：离开战术图时持久化要按它回写副本
	# （哪面墙对应哪条区域、哪些事件已经触发过、哪些装配体是谁生的）。
	host.set_meta(&"level_load", out)
	return out


## 允许驶出地图的大型载具（刚体 meta `out_of_bounds`，由母舰蓝图自己打）与场地边界免碰撞。
##
## 为什么必须免碰撞，而不是"把船抬起来"：母舰 1800 见方，玩家把车停在舰体中后部时，
## 舰体前半截已经越过边界墙一大截——那时船必须还能往前开，直到玩家的车开进进出口 Nature。
## 只豁免**边界**（nature_materials 里 boundary=true 的那圈墙）：场内的墙、掩体照旧挡船。
static func _exempt_boundary(body, boundary_bodies) -> void:
	if not is_instance_valid(body) or not bool(body.get_meta(&"out_of_bounds", false)):
		return
	if not (boundary_bodies is Array):
		return
	var n := 0
	for b in boundary_bodies:
		if not is_instance_valid(b):
			continue
		body.add_collision_exception_with(b)
		n += 1
	if n > 0:
		print("[level] 出界许可：%d 块模块的船体与 %d 面场地边界免碰撞" % [body.modules.size(), n])


## 摆一艘大型载具。`{blueprint, pos, rot, faction}`：
## `blueprint` 是 `data/hulls.json` 的 hulls id，几何与炮位全在蓝图里；
## 关卡只决定**位置与朝向**——同一型船可以在不同关卡摆出好几艘。
static func _spawn_hull(host, placement: Dictionary) -> Dictionary:
	var id := StringName(String(placement.get("blueprint", "")))
	var lay: Dictionary = MothershipScript.blueprint(id)
	if lay.is_empty():
		return {}
	if host == null or not ("bake" in host) or host.bake == null:
		push_error("[level] 没有 bake，船体 %s 没生成" % String(id))
		return {}
	var body = MothershipScript.spawn(host.bake, lay, placement.get("missing", []))
	if body == null:
		return {}
	body.global_position = _vec2(placement.get("pos"), Vector2.ZERO)
	body.rotation = deg_to_rad(float(placement.get("rot", 0.0)))
	_apply_module_damage(body, placement)
	# 进主循环的装配体表：§25.17 起母舰能被开动，不在 `assemblies` 里就永远不会 step，
	# 推力、控制权刷新、支撑关系全都停在开场那一刻（同时它也就进不了 U 的候选表）。
	if host.assemblies != null and not host.assemblies.has(body):
		host.assemblies.append(body)
	print("[level] 船体 %s 就位：%d 块模块 · 质量 %.1f · 位置 %s" % [
		String(lay.get("id", String(id))), body.modules.size(), body.mass,
		str(body.global_position)])
	return {"blueprint": String(lay.get("id", String(id))), "asm": body, "placement": placement}


## 摆一台**无主载具**（`loose` 条目，DESIGN §25.15 / §26.12）。
##
## 与 `_spawn_hull` / `_spawn_npc` 的根本区别：那两种只能按**蓝图/预制件**重建（改装件会丢），
## 这里存的是**模块行本身**，所以玩家改装过的车、被打到半残的车都原样回来。
## 条目形状 = `{kind, base, npc, blueprint, fleet_id, faction, pos, rot, modules:[行...]}`，
## 正好是 `PlayerFleet.to_specs()` 认的那一份（`kind/base` 取源规格、`modules` 给位姿）。
##
## 损伤逐块还原：`to_specs` 会跳过已析构的行，所以先按 `alive` 过滤一遍行，才能和
## `asm.modules` 一一对齐（不然中间少一块，后面全部对错位）。
static func _spawn_loose(host, placement: Dictionary) -> Dictionary:
	if host == null or not ("bake" in host) or host.bake == null:
		return {}
	var specs: Array = PlayerFleetScript.to_specs(placement)
	if specs.is_empty():
		push_error("[level] 无主载具摊不出规格（kind=%s base=%s），跳过" % [
			String(placement.get("kind", "")), String(placement.get("base", ""))])
		return {}
	var faction := int(placement.get("faction", int(Types.Faction.PLAYER)))
	for s in specs:
		if s is Dictionary:
			(s as Dictionary)["faction"] = faction
	var asm = host.bake.spawn_component(specs)
	if asm == null:
		return {}
	asm.global_position = _vec2(placement.get("pos", []), Vector2.ZERO)
	asm.rotation = deg_to_rad(float(placement.get("rot", 0.0)))
	# 运输舰是甲板：按层级表压到载具下面。**这一条不能漏**——重进这一格时，
	# 无主母舰是在玩家车之后生成的，光靠"谁先 add_child"就会正好盖住玩家（实测踩过）。
	if String(placement.get("kind", "")) == "hull":
		DrawLayers.apply(asm, DrawLayers.HULL)
		# 船级许可（§25.17）：这条路径只按模块行摊开、不走 `Mothership.spawn`，
		# 不补 drivable / vision_radius，母舰就配不上对、舰桥接管不了、**滚轮缩放失效**。
		MothershipScript.apply_meta_by_id(asm, String(placement.get("base", "")))
	var rows: Array = placement.get("modules", [])
	var alive_rows: Array = []
	for r in rows:
		if r is Dictionary and bool((r as Dictionary).get("alive", true)):
			alive_rows.append(r)
	for i in mini(alive_rows.size(), asm.modules.size()):
		var r: Dictionary = alive_rows[i]
		var m = asm.modules[i]
		if r.has("hp"):
			m.hp = clampf(float(r["hp"]), 0.0, m.hp_max)
		if r.has("st"):
			m.state = int(r["st"])
		if r.has("wk"):
			m.wreck_hp = maxf(float(r["wk"]), 0.0)
	asm.refresh_after_damage()
	if host.assemblies != null and not host.assemblies.has(asm):
		host.assemblies.append(asm)
	var rec := {
		"fleet_id": String(placement.get("fleet_id", "")),
		"kind": String(placement.get("kind", "npc")),
		"base": String(placement.get("base", "")),
		"npc": String(placement.get("npc", "")),
		"blueprint": String(placement.get("blueprint", "")),
		"faction": faction,
		"asm": asm,
	}
	print("[level] 无主载具就位：%s · %d 块 · 位置 %s" % [
		String(placement.get("base", "")), asm.modules.size(), str(asm.global_position)])
	return rec


## 按持久化的损伤记录恢复模块（`damage`：只含不再完好的模块）。
##
## 为什么不能只存 `hp`：功能血归零的模块会进 `WRECK`（残骸）——机制全关、画成灰色，
## 只把 hp 存回来而不存状态，下次进关它就是个"1 点血的正常模块"，看上去等于修好了。
## 记录里同时带 `d`（模块 id）：万一装配体被炸裂后模块下标变了，还能按 id 回退匹配。
static func _apply_module_damage(asm, placement: Dictionary, idx_map := {}) -> void:
	if asm == null:
		return
	var dmg = placement.get("damage", null)
	if dmg is Array:
		for e in dmg:
			if not (e is Dictionary):
				continue
			var i := int(e.get("i", -1))
			if not idx_map.is_empty():
				i = int(idx_map.get(i, -1))
				if i < 0:
					continue  # 这块已经析构，这次没装
			var m = _match_module(asm, i, String(e.get("d", "")))
			if m == null:
				continue
			m.hp = clampf(float(e.get("hp", m.hp)), 0.0, m.hp_max)
			m.wreck_hp = maxf(float(e.get("wk", m.wreck_hp)), 0.0)
			m.state = int(e.get("st", int(m.state)))
		asm.refresh_after_damage()
		return
	# 旧格式（只有 hp 数组）：第一次落地时写出的副本可能还有这个字段
	var raw = placement.get("hp", [])
	if not (raw is Array):
		return
	for i in mini(raw.size(), asm.modules.size()):
		var m = asm.modules[i]
		m.hp = clampf(float(raw[i]), 0.0, m.hp_max)
	asm.refresh_after_damage()


## 按 `missing`（已析构模块的原始下标）过滤出生规格。
## 返回 `{specs: 过滤后的规格, map: 原始下标 → 新下标}`；没剔除时 map 为空。
static func _filter_missing(specs: Array, missing) -> Dictionary:
	if not (missing is Array) or missing.is_empty():
		return {"specs": specs, "map": {}}
	# JSON 读回来是浮点（2.0），`Array.has(2)` 不认——先归一成 int 再比。
	var drop := {}
	for v in missing:
		drop[int(v)] = true
	var kept: Array = []
	var remap := {}
	for i in specs.size():
		if drop.has(i):
			continue
		remap[i] = kept.size()
		kept.append(specs[i])
	return {"specs": kept, "map": remap}


## 原始下标 → 新下标 反过来：新下标 → 原始下标（数组）。
static func _invert_map(remap: Dictionary) -> Array:
	var out: Array = []
	if remap.is_empty():
		return out
	for k in remap.keys():
		var v := int(remap[k])
		while out.size() <= v:
			out.append(-1)
		out[v] = int(k)
	for i in out.size():
		if int(out[i]) < 0:
			out[i] = i
	return out


## 给装配体的每块模块记下"原始出生规格下标"和总块数。
static func _tag_specs(asm, total: int, inv: Array) -> void:
	if asm == null:
		return
	asm.set_meta(&"level_spec_count", total)
	for j in asm.modules.size():
		var orig: int = j
		if j < inv.size():
			orig = int(inv[j])
		asm.modules[j].set_meta(&"spec_index", orig)


## 按"下标 + 模块 id"找模块：下标对得上且 id 一致就用它，否则按 id 顺序找第一块。
static func _match_module(asm, idx: int, did: String):
	if idx >= 0 and idx < asm.modules.size():
		var m = asm.modules[idx]
		if did.is_empty() or String(m.def.id) == did:
			return m
	if did.is_empty():
		return null
	for m in asm.modules:
		if String(m.def.id) == did:
			return m
	return null


## 玩家出生：地图上有 player 出生点就站到正中。
## **标记只给位置**：生不生成玩家由引擎决定（战略打击视角压根不生成），
## 只有"确实在这里生成了"之后，引擎才按模式决定要不要把标记拆掉。
## 没有出生点时玩家留在原位（引擎已经把他生成在世界原点）。
static func _respawn_player(host, lv: Dictionary, spawns: Dictionary, mode: String, out: Dictionary) -> void:
	# 战役：玩家出生不走 PlayerSpawnNature，而是"最近那条边"的进出口区里随机一点。
	# 战略武器（观瞄 / 打击）没有玩家，这里自然不进来。
	if _is_campaign() and CampaignPlan.is_player():
		_spawn_player_in_entry(host, out)
		return
	var marker = spawns.get("player", null)
	if marker == null or not is_instance_valid(marker):
		return
	out["spawn"] = marker.position
	# 这一局不需要玩家（观瞄 / 观测打击）：引擎什么都不做，标记原样留着。
	# 标记不参与这个判断，也不会自己析构。
	if not is_instance_valid(host.player_assembly):
		return
	host.player_assembly.global_position = marker.position
	host.player_assembly.rotation = deg_to_rad(float(lv.get("player_rot", 0.0)))
	# 真的在标记处生成了，引擎再按模式决定拆不拆这块标记。
	if NatureMaterialsScript.consumes_spawn(marker.material_id, mode):
		marker.queue_free()
		out["spawn_consumed"] = true


## 这一关是不是"战役副本"（战略图生成的那一份）。自由任务 / 联机不满足。
static func _is_campaign() -> bool:
	return ContentResolver.level_file().begins_with(StrategyLevelForge.OUT_DIR + "/")


## 战役：在场地四条边上自动生成进出口区（同一个类，只是描的边不同）。
## 出生与离场都按 `out["entry_zones"]`（边 → Nature）。
static func _add_entry_zones(host, regions: Array, out: Dictionary) -> void:
	var bounds := Rect2()
	var has := false
	for r in regions:
		if not (r is Dictionary):
			continue
		var rect := _rect(r.get("rect", []))
		if rect.size.x <= 0.0 or rect.size.y <= 0.0:
			continue
		bounds = rect if not has else bounds.merge(rect)
		has = true
	if not has:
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
static func _spawn_player_in_entry(host, out: Dictionary) -> void:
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


# ---------------------------------------------------------------- 地图

## 摆地形。`inline_regions` 非空时用它（关卡文件里的持久化快照），否则按 `map` 去查地图表。
static func _build_map(host, map_id: String, inline_regions = null) -> Dictionary:
	var out := {
		"walls": 0, "low_obstacles": 0, "markers": 0, "events": 0, "spawns": {},
		"wall_bodies": {}, "regions": [], "events_by_index": {}, "boundary_bodies": [],
	}
	var regions = null
	var label := map_id
	if inline_regions is Array:
		regions = inline_regions
		label = "关卡快照"
	elif _maps.has(map_id):
		regions = _maps[map_id].get("regions", [])
	if not (regions is Array):
		push_error("[level] 没有地形：地图 id=%s 未登记，关卡也没有 regions 快照（%s）" % [map_id, MAP_PATH])
		return out
	# 记下这次实际用的地形清单：持久化时按它回写（含被炸塌的墙要从里面删掉）。
	out["regions"] = regions.duplicate(true)
	for i in regions.size():
		var r = regions[i]
		if not (r is Dictionary):
			push_error("[level] %s 第 %d 块区域不是对象，跳过" % [label, i])
			continue
		var mat := StringName(String(r.get("material", "")))
		if not NatureMaterialsScript.has(mat):
			push_error("[level] %s 第 %d 块区域用了未登记的材质 %s（跳过）"
				% [label, i, String(mat)])
			continue
		var rect := _rect(r.get("rect", []))
		if rect.size.x <= 0.0 or rect.size.y <= 0.0:
			push_error("[level] %s 第 %d 块区域的 rect 必须给正尺寸（跳过）" % [label, i])
			continue
		match NatureMaterialsScript.kind(mat):
			&"wall":
				var blocker = host._add_wall(rect.get_center(), rect.size,
					NatureMaterialsScript.armor(mat), NatureMaterialsScript.hp(mat))
				# 区域索引：持久化时靠它判断"这面墙还在不在"（塌了就从副本里删掉这条区域）
				if blocker != null:
					blocker.set_meta(&"region", i)
					out["wall_bodies"][i] = blocker
				# 地图外沿：允许驶出地图的大型载具（§25.17）要和它免碰撞，这里单独记一份
				if blocker != null and NatureMaterialsScript.is_boundary(mat):
					blocker.set_meta(&"boundary", true)
					out["boundary_bodies"].append(blocker)
				out["walls"] = int(out["walls"]) + 1
			&"low_obstacle":
				host._add_low_obstacle(rect.get_center(), rect.size)
				out["low_obstacles"] = int(out["low_obstacles"]) + 1
			&"marker":
				var tag := NatureMaterialsScript.spawn_tag(mat)
				var m = null
				if tag == "player":
					# 玩家出生点是**专用标记**：只管位置，不生成玩家，也不会自己析构。
					m = PlayerSpawnNatureScript.new()
				else:
					m = NatureMarkerScript.new()
				m.setup(rect, NatureMaterialsScript.visual(mat), tag, mat)
				host.add_child(m)
				out["markers"] = int(out["markers"]) + 1
				if not tag.is_empty():
					out["spawns"][tag] = m
			&"event":
				# 事件区：只判定"谁进来了"，没有碰撞、不进 NatureStack、不挡视线与子弹。
				var ev_id := NatureMaterialsScript.event_id(mat)
				# 战役的出场只走四边进出口（要记录"哪条边 + 比例"回战略图）；
				# 地图里老的撤离点只在自由任务 / 联机里保留。
				if _is_campaign() and ev_id == &"evac":
					continue
				var ev_script = EVENT_KINDS.get(ev_id, null)
				if ev_script == null:
					push_error("[level] %s 第 %d 块区域的事件 %s 没有登记（跳过）"
						% [label, i, String(ev_id)])
					continue
				var ev = ev_script.new()
				ev.setup(host, rect, NatureMaterialsScript.visual(mat), ev_id,
					NatureMaterialsScript.label(mat),
					NatureMaterialsScript.event_target(mat),
					NatureMaterialsScript.event_repeatable(mat))
				ev.set_meta(&"region", i)
				host.add_child(ev)
				out["events"] = int(out["events"]) + 1
				out["events_by_index"][i] = ev
			_:
				# ground：场地地面由引擎统一铺贴图，这里只登记区域，不建任何东西。
				pass
	return out


## 恢复还活着的可破坏墙的剩余耐久（`wall_hp`：区域索引 → 血量）。
static func _restore_wall_hp(out: Dictionary, lv: Dictionary) -> void:
	var raw = lv.get("wall_hp", {})
	if not (raw is Dictionary):
		return
	for key in raw.keys():
		var body = out["wall_bodies"].get(int(key), null)
		if not is_instance_valid(body) or not body.destructible():
			continue
		body.hp = clampf(float(raw[key]), 1.0, body.max_hp)
		body.queue_redraw()


## 恢复"已经触发过"的事件。撤离点**不算**：它是离场出口，
## 每次进来都得能用，否则玩家会被关在这一格里。
static func _restore_event_states(out: Dictionary, lv: Dictionary) -> void:
	var fired = lv.get("event_fired", [])
	if not (fired is Array):
		return
	for raw in fired:
		var i := int(raw)
		var ev = out["events_by_index"].get(i, null)
		if ev == null or not is_instance_valid(ev):
			continue
		if String(ev.get("event_id")) == "evac":
			continue
		ev.set("_fired", true)


# ---------------------------------------------------------------- NPC

static func _spawn_npc(host, placement: Dictionary) -> Dictionary:
	var npc_id := String(placement.get("npc", ""))
	if not _npcs.has(npc_id):
		push_error("[level] 没有登记 NPC id=%s（%s）" % [npc_id, NPC_PATH])
		return {}
	var a: Dictionary = _npcs[npc_id]
	var relation := String(a.get("relation", "hostile"))
	var faction := _faction(relation)
	var ai_kind := StringName(String(a.get("ai", "idle")))
	if not AI_KINDS.has(ai_kind):
		push_error("[npc] %s 的 ai=%s 不在 %s 内（跳过）" % [npc_id, String(ai_kind), str(AI_KINDS)])
		return {}
	if ai_kind == &"hunter" and relation != "hostile":
		push_error("[npc] %s 的 hunter AI 只会追玩家，非敌对关系请用 idle（已改为 idle）" % npc_id)
		ai_kind = &"idle"

	var asm = null
	var prefab_ai := {}
	## 原始模块下标 → 实际装上的下标（被打成"已析构"的模块会被剔除）
	var idx_map := {}
	var vehicle_id := String(a.get("vehicle", ""))
	if vehicle_id.is_empty():
		# 没有载具：单模块 NPC（炮台/摆件）。模块 id 直接写在 NPC 表里。
		var def: ModuleDef = ModuleDefsScript.get_module(
			StringName(String(a.get("module", ""))), {}, faction)
		if def == null:
			push_error("[npc] %s 既没有 vehicle 也没有合法 module（跳过）" % npc_id)
			return {}
		asm = host.bake.spawn_component([{
			"def": def, "xform": Transform2D.IDENTITY, "faction": faction,
		}])
	else:
		var prefab: Dictionary = VehiclePrefabsScript.get_prefab(StringName(vehicle_id), faction)
		if prefab.is_empty():
			push_error("[npc] %s 的载具 %s 造不出来（跳过）" % [npc_id, vehicle_id])
			return {}
		# 上一局被打成"已析构"的模块，这次**直接不装**（不是装上去再标成 DESTROYED）。
		var filtered: Dictionary = _filter_missing(prefab["specs"], placement.get("missing", []))
		if not (placement.get("missing", []) as Array).is_empty():
			print("[level] %s 跳过已析构模块 %s：%d → %d 块" % [npc_id,
				str(placement.get("missing", [])), (prefab["specs"] as Array).size(),
				(filtered["specs"] as Array).size()])
		asm = host.bake.spawn_component(filtered["specs"])
		prefab_ai = prefab["ai"]
		idx_map = filtered["map"]
		if asm != null:
			# 给每块模块挂"原始规格下标"。持久化算 missing / damage 都按它，
			# 不能用当前下标：模块一旦被打成 DESTROYED，`handle_module_destroyed`
			# 会把它从 `modules` 里摘掉，后面的下标全部前移，一存就错位。
			_tag_specs(asm, (prefab["specs"] as Array).size(), _invert_map(idx_map))
			var hi := int(prefab["hull_index"])
			if not idx_map.is_empty():
				hi = int(idx_map.get(hi, -1))
			if hi < 0 or hi >= asm.modules.size():
				hi = 0
			asm.controller_module = asm.modules[hi]
	if asm == null:
		push_error("[npc] %s 烘焙失败（跳过）" % npc_id)
		return {}

	var pos := _vec2(placement.get("pos", []), Vector2.ZERO)
	asm.position = pos
	asm.rotation = _face_rot(placement, pos)
	host.assemblies.append(asm)
	if asm.controller_module == null:
		asm.controller_module = asm.modules[0]

	var rec := {"npc": npc_id, "asm": asm, "ai": null, "controller": null, "faction": faction,
		"placement": placement}
	_apply_module_damage(asm, placement, idx_map)
	if ai_kind == &"hunter":
		var ai = VisionAIScript.new()
		ai.setup(asm, host.player_assembly, host.nature_rects())
		# 车体只负责"往哪开"，所有火力从炮塔出：车头自带的炮不再扣扳机。
		ai.can_fire = false
		ai.radius = float(prefab_ai.get("vision", 1400.0))
		ai.stop_distance = float(prefab_ai.get("stop", 340.0))
		ai.brake_band = float(prefab_ai.get("brake", 170.0))
		var turret = VehiclePrefabsScript.turret_of(asm, _turret_index_of(asm))
		if turret != null:
			ai.add_turret(turret)
		var ctrl := Controller.new()
		ctrl.slot = host.players.claim_slot()
		ctrl.players = host.players
		ctrl.source = ai
		ctrl.assemblies = [asm]
		host.controllers.append(ctrl)
		rec["ai"] = ai
		rec["controller"] = ctrl
	return rec


## 炮塔在装配体里的下标：按"这块模块带 turret_mount 的 TurretAI"找，
## 不再依赖关卡脚本记住下标——载具的模块清单改了也不会错位。
static func _turret_index_of(asm) -> int:
	for i in asm.modules.size():
		for ab in asm.modules[i].def.abilities:
			if ab is Abilities.TurretAI and ab.turret_mount:
				return i
	return -1


## 朝向：`face: "center"` 让车头（+X）对着世界原点，否则读 `rot`（度）。
static func _face_rot(placement: Dictionary, pos: Vector2) -> float:
	if String(placement.get("face", "")) == "center":
		return (Vector2.ZERO - pos).angle()
	return deg_to_rad(float(placement.get("rot", 0.0)))


static func _faction(relation: String) -> int:
	match relation:
		"friendly", "ally":
			return Types.Faction.PLAYER
		"neutral", "trader":
			return Types.Faction.NEUTRAL
	return Types.Faction.HOSTILE


# ---------------------------------------------------------------- 取值

## [x, y, w, h] → Rect2（左上角 + 尺寸）。
static func _rect(raw) -> Rect2:
	if raw is Array and raw.size() >= 4:
		return Rect2(float(raw[0]), float(raw[1]), float(raw[2]), float(raw[3]))
	return Rect2()


static func _vec2(raw, fallback: Vector2) -> Vector2:
	if raw is Array and raw.size() >= 2:
		return Vector2(float(raw[0]), float(raw[1]))
	return fallback


# ---------------------------------------------------------------- 加载与校验

static func _ensure() -> void:
	if _loaded:
		return
	_loaded = true
	_load_table(MAP_PATH, "maps", _maps, _validate_map)
	_load_table(NPC_PATH, "npcs", _npcs, _validate_npc)
	_load_table(LEVEL_PATH, "levels", _levels, _validate_level)


## 三张表骨架一样：{ "<key>": [ {id, ...}, … ] }。逐条校验，坏条目只跳过自己。
static func _load_table(path: String, key: String, into: Dictionary, validator: Callable) -> void:
	var text := ContentResolver.read_text(path)
	if text.is_empty():
		push_error("[level] 所有内容根里都没有 %s" % path)
		return
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("[level] %s 不是合法 JSON 对象" % path)
		return
	var arr = parsed.get(key, [])
	if not (arr is Array):
		push_error("[level] %s 缺 %s 数组" % [path, key])
		return
	for i in arr.size():
		var e = arr[i]
		if not (e is Dictionary):
			push_error("[level] %s 第 %d 条不是对象，跳过" % [path, i])
			continue
		var id := String(e.get("id", ""))
		if id.is_empty():
			push_error("[level] %s 第 %d 条缺 id，跳过" % [path, i])
			continue
		if into.has(id):
			push_error("[level] %s 的 id=%s 重复，跳过后一条" % [path, id])
			continue
		var err: String = validator.call(e)
		if not err.is_empty():
			push_error("[level] %s 的 %s 不合法：%s（已跳过）" % [path, id, err])
			continue
		into[id] = e


static func _validate_map(e: Dictionary) -> String:
	var regions = e.get("regions", [])
	if not (regions is Array) or regions.is_empty():
		return "regions 必须是非空数组"
	for r in regions:
		if not (r is Dictionary):
			return "regions 里有不是对象的条目"
		var mat := StringName(String(r.get("material", "")))
		if not NatureMaterialsScript.has(mat):
			return "引用了未登记的 Nature 材质 %s" % String(mat)
		if _rect(r.get("rect", [])).size.x <= 0.0:
			return "rect 必须是 [x, y, 宽, 高] 且宽高为正"
	return ""


static func _validate_npc(e: Dictionary) -> String:
	var ai := StringName(String(e.get("ai", "")))
	if not AI_KINDS.has(ai):
		return "ai=%s 不在 %s 内" % [String(ai), str(AI_KINDS)]
	var vehicle := String(e.get("vehicle", ""))
	if not vehicle.is_empty():
		if not VehiclePrefabsScript.ids().has(StringName(vehicle)):
			return "载具 %s 没登记" % vehicle
	elif String(e.get("module", "")).is_empty():
		return "需要 vehicle 或 module 二者之一"
	return ""


static func _validate_level(e: Dictionary) -> String:
	var map_id := String(e.get("map", ""))
	if map_id.is_empty():
		return "缺 map"
	if not _maps.has(map_id):
		return "引用了未登记的地图 %s" % map_id
	var placements = e.get("npcs", [])
	if not (placements is Array):
		return "npcs 必须是数组"
	for p in placements:
		if not (p is Dictionary):
			return "npcs 里有不是对象的条目"
		var npc_id := String(p.get("npc", ""))
		if not _npcs.has(npc_id):
			return "引用了未登记的 NPC %s" % npc_id
	var hulls = e.get("hulls", [])
	if not (hulls is Array):
		return "hulls 必须是数组"
	for p in hulls:
		if not (p is Dictionary):
			return "hulls 里有不是对象的条目"
		if String(p.get("blueprint", "")).is_empty():
			return "hulls 里的条目缺 blueprint"
	return ""
