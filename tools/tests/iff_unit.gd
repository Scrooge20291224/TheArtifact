extends Node2D

## 【测试工装 · 不属于引擎】敌我识别（IFF）单测（用户 2026-12-19 定）。
##
## 规则：**只有核心模块带 IFF**；NPC 打不打一台装配体，看它"含有"的那块
## 逻辑链路根模块（Parent = 自己）的 IFF 是否敌对。
## Player ↔ Hostile 互相敌对；Neutral 谁都不打，谁也不打它。
##
## 测六条：
##   1) `Types.hostile` 真值表（中立全免）；
##   2) 模块级：活核 IFF = 自己的阵营；非核心没有 IFF；核打残后归中立；
##   3) 装配体级：IFF 沿链路根取值；含敌核 → 敌对；中立核谁都不打；
##   4) 无核无人机：没有 IFF（谁都恨不起来）；配上敌对遥控端后整台变成敌对；断链复原；
##   5) 哨戒雷达：只锁敌对装配体（最近的中立核也不锁），中立炮台谁也锁不到；
##   6) 追击 AI：目标是"最近的敌对装配体"，不再固定是玩家。
##
## 用法：godot --headless --path . res://tools/tests/iff_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const BakeServiceScript = preload("res://engine/sim/body/bake_service.gd")
const LifecycleScript = preload("res://engine/sim/rules/lifecycle_service.gd")
const EventBusScript = preload("res://engine/core/event_bus.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const VisionAIScript = preload("res://game/ai/vision_ai.gd")
const DemoDefs = preload("res://game/prefabs/demo_defs.gd")

var _pass := 0
var _fail := 0
var _bake = null


func _ready() -> void:
	print("[test] 敌我识别（IFF）· 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	var bus = EventBusScript.new()
	var life = LifecycleScript.new()
	_bake = BakeServiceScript.new(self)
	_bake.bus = bus
	_bake.lifecycle = life
	life.bake_ref = weakref(_bake)

	_t_hostile_table()
	_t_module_iff()
	_t_assembly_iff()
	await _t_drone()
	await _t_radar()
	await _t_vision_ai()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## ① 关系表：只有 Player ↔ Hostile。
func _t_hostile_table() -> void:
	var P := Types.Faction.PLAYER
	var H := Types.Faction.HOSTILE
	var N := Types.Faction.NEUTRAL
	_ok(Types.hostile(P, H) and Types.hostile(H, P), "Player ↔ Hostile 互相敌对")
	for pair in [[P, P], [H, H], [N, N], [P, N], [N, P], [H, N], [N, H]]:
		_ok(not Types.hostile(pair[0], pair[1]),
			"不敌对：%d 对 %d" % [pair[0], pair[1]])


## ② 模块级：IFF 只长在活核上。
func _t_module_iff() -> void:
	var v = _vehicle(Types.Faction.PLAYER)
	var core = v.modules[0]
	var plate = v.modules[1]
	_ok(core.def.is_core and core.iff() == Types.Faction.PLAYER, "活核的 IFF = 自己的阵营")
	_ok(not plate.def.is_core and plate.iff() == Types.Faction.NEUTRAL,
		"非核心模块没有 IFF（一律中立）")
	core.state = Types.State.WRECK
	_ok(core.iff() == Types.Faction.NEUTRAL, "核被打成残骸 → IFF 归中立")
	v.free()


## ③ 装配体级：判据是"含不含敌对 IFF 的根核"。
func _t_assembly_iff() -> void:
	var p = _vehicle(Types.Faction.PLAYER)
	var h = _vehicle(Types.Faction.HOSTILE)
	var n = _vehicle(Types.Faction.NEUTRAL)
	_ok(AssemblyBody.iff_of(p.modules[1]) == Types.Faction.PLAYER,
		"链路根是核：非核心模块跟着根算 IFF")
	_ok(AssemblyBody.iff_of(n.modules[0]) == Types.Faction.NEUTRAL, "中立核 = 中立")
	_ok(p.own_iff() == Types.Faction.PLAYER and h.own_iff() == Types.Faction.HOSTILE,
		"own_iff 取自己的根核")
	_ok(h.is_hostile_to(Types.Faction.PLAYER), "含敌对核（HOSTILE）→ 对 Player 敌对")
	_ok(p.is_hostile_to(Types.Faction.HOSTILE), "含敌对核（PLAYER）→ 对 Hostile 敌对")
	_ok(not p.is_hostile_to(Types.Faction.PLAYER), "自己人不打自己人")
	_ok(not n.is_hostile_to(Types.Faction.PLAYER) and not n.is_hostile_to(Types.Faction.HOSTILE),
		"中立核谁都不打")
	p.free()
	h.free()
	n.free()


## ④ 无核无人机：IFF 来自遥控端的根核。
func _t_drone() -> void:
	var drone = _bake.spawn_component([{
		"def": DemoDefs.wireless(1), "xform": Transform2D.IDENTITY,
		"faction": Types.Faction.HOSTILE}])
	_ok(drone.own_iff() == Types.Faction.NEUTRAL, "无核无人机没有 IFF")
	_ok(not drone.is_hostile_to(Types.Faction.PLAYER), "没配对的无人机：NPC 不打它")
	var foe = _vehicle(Types.Faction.HOSTILE)
	foe.global_position = Vector2(120.0, 0.0)
	drone.global_position = Vector2.ZERO
	await get_tree().physics_frame
	_ok(foe.pair_wireless(drone.wireless_module()), "配对成功（无线 → 无线）")
	_ok(AssemblyBody.iff_of(drone.modules[0]) == Types.Faction.HOSTILE,
		"链路的根跨到遥控端核心：无人机的 IFF 变成遥控者的")
	_ok(drone.is_hostile_to(Types.Faction.PLAYER), "配了对的无人机对玩家敌对")
	drone.unpair_wireless()
	_ok(not drone.is_hostile_to(Types.Faction.PLAYER), "断链后又没有 IFF（无主即中立）")
	drone.free()
	foe.free()


## ⑤ 哨戒雷达：只锁敌对装配体。
func _t_radar() -> void:
	var shooter = _vehicle(Types.Faction.PLAYER)
	var foe = _vehicle(Types.Faction.HOSTILE)
	var neutral = _vehicle(Types.Faction.NEUTRAL)
	shooter.global_position = Vector2.ZERO
	foe.global_position = Vector2(200.0, 0.0)
	# 中立核故意摆得更近：锁到它就说明还在用"阵营不等即敌"
	neutral.global_position = Vector2(120.0, 0.0)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var hit = AbilitiesScript.Radar.scan_for(shooter, shooter.modules[0], 480.0, 2.0)
	_ok(hit != null and hit.assembly == foe, "哨戒雷达只锁敌对装配体（不锁更近的中立核）")
	var none = AbilitiesScript.Radar.scan_for(neutral, neutral.modules[0], 480.0, 2.0)
	_ok(none == null, "中立炮台谁也锁不到（中立不参战）")
	shooter.free()
	foe.free()
	neutral.free()


## ⑥ 追击 AI：目标由 IFF 现选，不再固定是玩家。
func _t_vision_ai() -> void:
	var npc = _vehicle(Types.Faction.HOSTILE)
	var player = _vehicle(Types.Faction.PLAYER)
	var neutral = _vehicle(Types.Faction.NEUTRAL)
	npc.global_position = Vector2.ZERO
	player.global_position = Vector2(400.0, 0.0)
	neutral.global_position = Vector2(160.0, 0.0)
	await get_tree().physics_frame
	var ai = VisionAIScript.new()
	ai.setup(npc, null, [])
	ai._perceive()
	_ok(ai.target == player, "追击 AI 锁定最近的敌对装配体（跳过更近的中立）")
	_ok(ai.sees_target, "看见了敌对装配体")
	# 对方改成中立：NPC 就该失去目标，而不是"见到玩家就打"
	player.modules[0].faction = Types.Faction.NEUTRAL
	ai._perceive()
	_ok(ai.target == null and not ai.sees_target, "场上没有敌对 IFF → 不追")
	npc.free()
	player.free()
	neutral.free()


# ---------------------------------------------------------------- 工装

## 一台三件车：核 + 装甲板 + 无线模块（都要贴住，才会落在同一棵逻辑树上）。
func _vehicle(faction: int):
	return _bake.spawn_component([
		{"def": DemoDefs.spar_core(), "xform": Transform2D.IDENTITY, "faction": faction},
		{"def": DemoDefs.armor_plate(), "xform": Transform2D(0.0, Vector2(37.0, 0.0)),
			"faction": faction},
		{"def": DemoDefs.wireless(1), "xform": Transform2D(0.0, Vector2(0.0, 27.0)),
			"faction": faction},
	])


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
