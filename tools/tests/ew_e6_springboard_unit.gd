extends Node2D

## 【E6 跳板全链回归】从 0.0.6 原文入口驱动，验 2026-12-26 用户手测反馈：
## "demo_hull 的子模块被夺取后，demo_hull 无法被选中为夺取目标，预期能够夺取并在成功后 disable"。
##
## 2026-12-26 用户定音：距离只管建链/配对与干扰，夺取（网络战）纯看逻辑/物理链路。
## 锚点 [640,0] 下玩家天线↔锚点天线 784px > 620，但已落盘的入侵关系不因距离失效，
## 跳板夺下子模块后 `owner_root` 仍归玩家 → `_capture_frontier` 沿 links 把原 parent 链
## 逐格带进 scope → demo_hull 进 scope、可选、打满攻根 DISABLED。
## 车距 640 > LINK_PICK_RANGE(260)（U 直连够不着，跳板仍是唯一路径）。
##
## 用法：godot --headless --path . res://tools/tests/ew_e6_springboard_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")

const FLAT := "res://game/data/levels/e6_springboard_manual.json"
const DT := 1.0 / 60.0

var _pass := 0
var _fail := 0


func _ready() -> void:
	ContentResolver.set_level_file(FLAT)
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 30:
		await get_tree().physics_frame
	var sim = arena.sim
	var npcs: Array = sim.get_meta(&"level_load", {}).get("npcs", [])
	_check(npcs.size() == 2, "子机 + 锚点车就位")
	if npcs.size() < 2:
		return _finish()
	var drone = npcs[0]["asm"]
	var anchor = npcs[1]["asm"]
	var player = sim.player_assembly
	var drone_wl = drone.wireless_module()
	var anchor_wl = anchor.wireless_module()
	var hull = anchor.control_core()
	_check(drone_wl.get_state(&"peer", null) == anchor_wl
		and anchor_wl.get_state(&"peer", null) == drone_wl, "预配对 peer 双向成立")

	# 工装：E6 手测要求带黑客 build；手工给出厂回落车装一块并接进核心树
	var hack = sim.bake.make_module(ModuleDefs.get_module(&"core:hacker"))
	hack.local_xform = Transform2D(0.0, Vector2(0.0, -40.0))
	player.modules.append(hack)
	player.bake(player.modules)
	sim.bake.link(hack, player.control_core())
	player.bake(player.modules)
	player.controller_module = player.control_core()

	var host_wl = player.wireless_module()
	var d_anchor: float = player.module_world_position(host_wl).distance_to(
		anchor.module_world_position(anchor_wl))
	var d_anchor_body: float = player.global_position.distance_to(anchor.global_position)
	_check(d_anchor > 620.0, "玩家天线距锚点天线 %.0f px > 620（夺取纯拓扑，不受距离约束）" % d_anchor)
	_check(d_anchor_body > 260.0, "玩家车距锚点车 %.0f px > 260（直连 U 够不着）" % d_anchor_body)

	# ① U 直连锚点被拒（跳板是唯一路径）
	arena._toggle_link_with(anchor, host_wl)
	_check(anchor.intrusion_from(player) == null, "U 直连锚点被 LINK_PICK_RANGE 拒绝")

	# ② U 对子机建链 + 右键选中 + K 连打夺下子机无线
	arena._toggle_link_with(drone, host_wl)
	_check(drone.intrusion_from(player) != null and player.capture_scope.has(drone_wl),
		"U 对子机建入侵链 + scope=[子机无线]")
	arena._try_right_click(drone.module_world_position(drone_wl))
	_check(arena.hijack_sel.has(drone_wl), "右键选中子机无线")
	_hammer_to_capture(arena, drone_wl, drone, player)
	_check(drone.owner_root(drone_wl) == player.controller_module, "子机无线归属转移")
	_check(arena._springboard_reachable(anchor_wl), "跳板通道成立（锚点无线可通过子机打到）")

	# ③ 右键锚点无线 + K 连打（_ensure_attack_channel 固化直接入侵）
	arena._try_right_click(anchor.module_world_position(anchor_wl))
	_check(arena.hijack_sel.has(anchor_wl), "右键选中锚点车的无线模块")
	_hammer_to_capture(arena, anchor_wl, anchor, player)
	_check(anchor.owner_root(anchor_wl) == player.controller_module,
		"跳板夺下锚点无线后归属仍归玩家（超距不影响纯拓扑夺取）")
	_check(anchor.has_intrusion_from(player), "落盘的直接入侵关系仍活")

	# ④ D2′ frontier 逐格推进，直到核心进 scope
	for _step in 20:
		if player.capture_scope.has(hull):
			break
		var next_m = null
		for m in player.capture_scope:
			if is_instance_valid(m) and m != hull:
				next_m = m
				break
		if next_m == null:
			break
		arena.hijack_sel = [next_m]
		_hammer_to_capture(arena, next_m, anchor, player)
	_check(player.capture_scope.has(hull), "逐格夺取后 demo_hull 核心进 scope")
	_check(arena._is_hijackable(hull), "demo_hull 核心可选为夺取目标")

	# ⑤ 右键核心 + K 打满 → 攻根 DISABLED
	# （§28.8 乘子 L3-1：跳板端到端质量 < 1，敲满次数按质量折算，上限放宽）
	arena._try_right_click(anchor.module_world_position(hull))
	_check(arena.hijack_sel.has(hull), "右键选中 demo_hull 核心")
	for _i in 600:
		if arena._duel_on(hull) == null and hull.state == TypesScript.State.DISABLED:
			break
		# 全力连打（每帧都敲）：q≈0.15 的弱通道下根级回拽很强，
		# 隔帧敲的净速率是负的——弱通道夺根必须全力，这正是 §28.8 乘子的游戏性。
		arena._hijack_step(DT, true)
		arena._hijack_step(DT, true)
	_check(hull.state == TypesScript.State.DISABLED, "打满后 demo_hull 被禁用（攻根）")
	# 0.0.6 原义：攻根摘核后 has_control_source 失 → intrusion_live 假 → owner_root 判 null；
	# D6 的"固化"在拓扑层 connected_by（_rebuild_connected_by 按 intrusion_from != null 保留夺取边）。
	_check(anchor_wl.connected_by == arena._live_hacker_module(player) and anchor.intrusion_from(player) != null,
		"攻根后已夺模块的夺取边保留（D6 拓扑固化）")
	_finish()


func _hammer_to_capture(arena, m, target_body, player) -> void:
	for _i in 200:
		if arena._duel_on(m) == null and target_body.owner_root(m) == player.controller_module:
			break
		arena._hijack_step(DT, true)
		arena._hijack_step(DT, false)


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[e6_springboard] PASS  ", what)
	else:
		_fail += 1
		print("[e6_springboard] FAIL  ", what)


func _finish() -> void:
	print("[e6_springboard] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
