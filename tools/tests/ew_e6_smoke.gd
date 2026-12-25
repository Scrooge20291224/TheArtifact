extends Node2D

## 【临时冒烟 · 验完即删】E6 跳板手测场加载冒烟：
## set_level_file 指向 e6 → 实例化 arena_view → 等 load_level 完成 →
## 断言：子机与锚点车就位、两者无线正常配对（peer 双向）、
## 子机在玩家直连量程内、锚点车在直连量程外。

const ArenaViewScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	ContentResolver.set_level_file(
		"res://tools/tests/signal/levels/e6_springboard_manual.json")
	var arena = ArenaViewScene.instantiate()
	add_child(arena)
	# 等 load_level 与首帧物理稳定
	for _i in 30:
		await get_tree().physics_frame
	var sim = arena.sim
	var npcs: Array = sim.get_meta(&"level_load", {}).get("npcs", [])
	_ok(npcs.size() == 2, "子机 + 锚点车就位（npcs=%d）" % npcs.size())
	if npcs.size() < 2:
		return _finish()
	var drone = npcs[0]["asm"]
	var anchor = npcs[1]["asm"]
	_ok(String(npcs[0]["npc"]) == "relay_drone" and String(npcs[1]["npc"]) == "pull_target",
		"子机 = relay_drone（无人机）· 锚点 = pull_target（有人敌车）")
	_ok(not drone.has_active_core() and anchor.has_active_core(),
		"子机无核（无人机口径）· 锚点有核（有人驾驶）：正常配对只连无核游离体，两端有核必须走黑客强制连接")
	var drone_wl = drone.wireless_module()
	var anchor_wl = anchor.wireless_module()
	_ok(drone_wl != null and anchor_wl != null, "两侧无线模块都在")
	_ok(drone_wl.get_state(&"peer", null) == anchor_wl
		and anchor_wl.get_state(&"peer", null) == drone_wl, "预配对 peer 双向成立")
	var p = sim.player_assembly
	_ok(is_instance_valid(p), "玩家车就位（build 回落 = %s）" % str(p.modules.size() > 0))
	# build 内容检查：出厂回落 player_demo 没装黑客模块（Hacker 能力不在 abilities 里）
	var has_hacker := false
	for e in p.abilities:
		if e["ability"] is AbilitiesScript.Hacker:
			has_hacker = true
	print("[e6_smoke] 玩家装了黑客模块 = %s（出厂回落没有，false 是预期）" % has_hacker)
	_ok(not has_hacker, "出厂回落 player_demo 无黑客模块（提示玩家带 build 进场）")
	# 几何：玩家 ↔ 子机 ≤ 620（能建链）；玩家天线 ↔ 锚点天线 ≤ 620（0.0.6 intrusion_live /
	# conducts 按天线算量程，超距时跳板夺下的模块 owner_root 判空、D2′ frontier 为空，
	# 核心就进不了候选集）；玩家车 ↔ 锚点车 > LINK_PICK_RANGE(260)（U 直连够不着，跳板是唯一路径）
	var d_drone: float = p.global_position.distance_to(drone.module_world_position(drone_wl))
	var d_anchor: float = p.global_position.distance_to(anchor.module_world_position(anchor_wl))
	var d_anchor_body: float = p.global_position.distance_to(anchor.global_position)
	_ok(d_drone <= 620.0, "玩家距子机 %.0f px ≤ 620（U 能建链）" % d_drone)
	_ok(d_anchor <= 620.0,
		"玩家天线距锚点天线 %.0f px ≤ 620（跳板夺取后主权与 frontier 可维系）" % d_anchor)
	_ok(d_anchor_body > 260.0,
		"玩家车距锚点车 %.0f px > 260（直连 U 够不着，跳板是唯一路径）" % d_anchor_body)
	# 物理腿在量程内：子机 ↔ 锚点 ≤ 620（D9′ 超距会解除配对）
	var d_leg: float = drone.module_world_position(drone_wl).distance_to(
		anchor.module_world_position(anchor_wl))
	_ok(d_leg <= 620.0, "子机距锚点 %.0f px ≤ 620（配对物理腿待在量程内）" % d_leg)
	# 拔河探针：锚点 wl 的子树规模决定守方回拽（0.0.6 线性：0.3 × 规模 / 1.8）
	var sub := _subtree_size(anchor_wl)
	var pull: float = (0.3 * float(sub)) / 1.8
	print("[e6_smoke] 探针：锚点 wl 子树 = %d · 守方回拽 ≈ %.2f/秒" % [sub, pull])
	_finish()


func _subtree_size(m) -> int:
	if not is_instance_valid(m):
		return 0
	var n := 1
	var asm = m.assembly
	if is_instance_valid(asm):
		for x in asm.modules:
			if x != m and x.connected_by == m:
				n += _subtree_size(x)
	return n


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("[e6_smoke] PASS  ", msg)
	else:
		_fail += 1
		print("[e6_smoke] FAIL  ", msg)


func _finish() -> void:
	print("[e6_smoke] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
