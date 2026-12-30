extends Node2D

## 【测试工装 · 不属于引擎】弹体 vs 墙：高度判挡与飞越（2026-12-22 第七码头实证）。
##
## 背景：第七码头的墙原本没写 height → 零高墙物理挡弹但瞄准预览按高度模型
## 画成"能越过去"——两边打架。修复 = 墙写满高（maps.json，随血量缩放）+
## 弹体对有高度的墙纳入与地形同款的射线判挡例外（assembly.wall_blockers）。
## 本测试在**正式 dock 地图**上验证整条链：
##   1. 墙高进高度模型（height_at = 100），墙不进车用通行区域；
##   2. 高抛榴弹（到墙时弹高 > 墙高）飞越墙顶，落在墙后；
##   3. 低伸榴弹（到墙时弹高 < 墙高）撞墙引爆，且撞击打伤墙砖。
##
## 用法：godot --headless --path . res://tools/tests/wall_ballistic_unit.tscn

const ArenaSimScript = preload("res://engine/sim/arena_sim.gd")
const ContentResolverScript = preload("res://game/framework/content_resolver.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")
const NatureBlockerScript = preload("res://engine/sim/world/nature_blocker.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")
## 正式第七码头地图（dock），无 NPC——真实墙数据回归
const LEVEL_FILE := "res://tools/tests/levels/wall_ballistic.json"
const LEVEL_ID := &"wall_ballistic"

## 第三堵墙（x∈[590,650] y∈[-150,150]）与检验点
const PAST_WALL := 660.0
const FLAT_Y := 0.0  # 弹道直线 y=0，正好穿过第三堵墙的 y 范围

var _pass := 0
var _fail := 0
var _record: Array = []       # 当前用例的死亡记录 [{pos, alt}]
var _seen := {}               # 撞墙死亡会双发 assembly_destroyed（lifecycle + bake 各一次），按 body 去重
var _crossed := false         # 当前用例是否有活弹越过 PAST_WALL


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[wall_ballistic] PASS  ", msg)
	else:
		_fail += 1
		print("[wall_ballistic] FAIL  ", msg)


func _on_death(body) -> void:
	if body != null and body.get("is_ballistic") == true and not _seen.has(body):
		_seen[body] = true
		_record.append({"pos": body.global_position, "alt": body.altitude})


func _begin_case(sim) -> void:
	_record = []
	_seen = {}
	_crossed = false
	sim.bus.assembly_destroyed.connect(_on_death)


func _end_case(sim) -> void:
	sim.bus.assembly_destroyed.disconnect(_on_death)


func _step(sim, frames: int, dt: float) -> void:
	for _f in frames:
		await get_tree().physics_frame
		for a in sim.assemblies:
			if not is_instance_valid(a) or a.get("is_ballistic") != true:
				continue
			if a.global_position.x > PAST_WALL:
				_crossed = true
			a.step_physics(dt)


func _ready() -> void:
	ContentResolverScript.set_level_file(LEVEL_FILE)
	var sim = ArenaSimScript.new()
	add_child(sim)
	sim.load_level(LEVEL_ID)
	var grenade = ModuleDefsScript.get_module(&"core:grenade")
	# 硬编码物理步长（headless 下 delta 异常大，见 projectile_life 同款陷阱）
	var dt := 1.0 / 60.0

	# ---- 1) 高度模型与登记 ----
	var h_wall: float = TerrainRulesScript.height_at(sim.nature, Vector2(620.0, FLAT_Y))
	_ok(absf(h_wall - 100.0) < 0.001,
		"墙顶高度进高度模型：height_at((620,0)) = %.1f（期望 100）" % h_wall)
	var h_ground: float = TerrainRulesScript.height_at(sim.nature, Vector2(700.0, FLAT_Y))
	_ok(h_ground == 0.0, "墙后地面高度仍为 0（%.1f）" % h_ground)
	# 墙=地形子类（2026-12-22；2026-12-29 可爬统一）：可破坏砖是**可爬**通行
	# 区域——车与地形同一套邻差门控（成对例外，与弹体判挡互不干扰）；
	# 弹体射线判挡照常消费本区域（墙高进高度模型）。
	var reg_wall = sim.nature.region_at(Vector2(620.0, FLAT_Y))
	_ok(reg_wall != null and not reg_wall.no_climb and reg_wall.brick != null,
		"可破坏墙砖进通行区域且可爬（不标 no_climb，带 brick 局部更新锚点）")
	var wall = null
	for c in sim.get_children():
		if c is NatureBlockerScript and (c as NatureBlockerScript).rect.has_point(Vector2(620.0, FLAT_Y)):
			wall = c
			break
	_ok(wall != null and reg_wall != null and reg_wall.body == wall,
		"墙砖通行区域的 body = 砖块 NatureBlocker 本体（无双碰撞体）")
	if wall != null:
		_ok(absf(wall.current_height() - 100.0) < 0.001,
			"墙砖当前高度 = %.1f（满高 100，随血量缩放口径）" % wall.current_height())

	# ---- 2) 高抛榴弹越墙：v_a=700 → 顶点 306，到墙 (x=590) 时 alt≈224 > 100 ----
	_begin_case(sim)
	sim.combat.spawn_bullet(Vector2(-500.0, FLAT_Y), Vector2.RIGHT, 820.0,
		grenade, TypesScript.Faction.PLAYER, null, 700.0)
	await _step(sim, 220, dt)
	_end_case(sim)
	_ok(_crossed, "高抛榴弹（顶点 306）活着越过墙顶（x > %.0f）" % PAST_WALL)
	_ok(_record.size() == 1 and _record[0]["pos"].x > 800.0,
		"越墙榴弹落在墙后（落点 x=%.0f，无墙前夭折）"
			% (_record[0]["pos"].x if _record.size() > 0 else -1.0))

	# ---- 3) 低伸榴弹撞墙：v_a=560 → 到墙时 alt≈42 < 100 → 判挡 → 撞墙引爆 ----
	var wall_hp0: float = wall.hp if wall != null else -1.0
	_begin_case(sim)
	sim.combat.spawn_bullet(Vector2(-500.0, FLAT_Y), Vector2.RIGHT, 820.0,
		grenade, TypesScript.Faction.PLAYER, null, 560.0)
	await _step(sim, 220, dt)
	_end_case(sim)
	_ok(_record.size() == 1, "低伸榴弹在墙前被拦截引爆（1 次死亡，实测 %d）" % _record.size())
	if _record.size() > 0:
		var dp: Vector2 = _record[0]["pos"]
		var da: float = _record[0]["alt"]
		_ok(dp.x >= 500.0 and dp.x < PAST_WALL,
			"撞墙引爆点在墙面上（x=%.0f ∈ [500, %.0f)）" % [dp.x, PAST_WALL])
		_ok(da < 100.0, "引爆时弹高 %.0f < 墙高 100（高度判挡口径）" % da)
	if wall != null:
		_ok(wall.hp < wall_hp0,
			"撞墙结算打伤墙砖（%.1f → %.1f）" % [wall_hp0, wall.hp])

	print("[wall_ballistic] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
