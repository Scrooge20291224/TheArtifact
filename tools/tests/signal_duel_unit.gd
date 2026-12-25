extends Node2D

## 【测试工装 · 不属于引擎】右键夺防 / Scope / 算力分配 / D12 罚锁（0.0.6 阶段 41–53 定版）。
##
## 直接驱动 arena_view 的真实入口：`_try_right_click(pos)` / `_tap_intrusion()` / `_toggle_link()`，
## 再核对 sim 层的 `duels` 账本与 `capture_scope` 推进。
##
## 用法：godot --headless --path . res://tools/tests/signal_duel_unit.tscn

const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const IntrusionRules = preload("res://engine/sim/rules/intrusion_rules.gd")
const TypesScript = preload("res://engine/core/types.gd")

const FLAT := "res://tools/tests/signal/levels/e1_link.json"
const DT := 1.0 / 60.0
const FAR := Vector2(3200.0, 2400.0)

var _pass := 0
var _fail := 0
var _backup := ""
var _arena = null
var _atk = null   # 攻方（玩家车 A）：hull + hacker + wl（算力 1.8）
var _tgt = null   # 守方 B：hull + wl + aim（三块物理邻接，供 frontier 判据）
var _tgt_h = null # 守方 B′：hull + hacker + wl（回拽 1.4）
var _other = null # 另一台可入侵目标（用于两场并行均摊）
var _ship = null  # 锚点替身：hull + wl（与无人机的 wl 正常配对，跳板场景的终点；
                  # 2026-12-25 用户定音：大体量母舰不该被轻松夺取，测试终点用小体量单位）


func _ready() -> void:
	_backup = _read(PlayerFleet.PATH)
	PlayerFleet.clear()
	ContentResolver.set_level_file(FLAT)
	_arena = ArenaScene.instantiate()
	add_child(_arena)
	for _i in 20:
		await get_tree().physics_frame
	_build()
	if _atk == null or _tgt == null or _tgt_h == null or _other == null:
		_check(false, "测试车没造出来")
	else:
		_run()
	PlayerFleet.clear()
	_restore(PlayerFleet.PATH, _backup)
	print("[signal_duel] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _build() -> void:
	var hull = ModuleDefs.get_module(&"core:hull_track")
	var wl = ModuleDefs.get_module(&"core:wl1_link")
	var hack = ModuleDefs.get_module(&"core:hacker")
	var aim = ModuleDefs.get_module(&"core:s1_aim")
	_check(hull != null and wl != null and hack != null and aim != null,
		"内容件 core:hull_track / core:wl1_link / core:hacker / core:s1_aim 都在")
	if hull == null or wl == null or hack == null or aim == null:
		return
	_atk = _spawn([hull, hack, wl])
	_tgt = _spawn([hull, wl, aim])
	_tgt_h = _spawn([hull, hack, wl])
	_other = _spawn([hull, wl])
	_ship = _spawn([hull, wl])
	# 工装摆位是偏离的（为量链路距离），手动补物理邻接 links 供 D2′ frontier 与归属上溯判据
	for b in [_atk, _tgt, _tgt_h, _other, _ship]:
		for i in range(1, b.modules.size()):
			_arena.bake.link(b.modules[0], b.modules[i])
	for b in [_atk, _tgt, _tgt_h, _other]:
		b.freeze = true
	_arena.sim.player_assembly = _atk
	_check(absf(_atk.hack_capacity() - 1.8) < 0.001,
		"攻方算力 = 1.0 + 黑客 0.8 = %.2f" % _atk.hack_capacity())


func _run() -> void:
	_reset()
	_t1_u_builds_channel_and_scope()
	_reset()
	_t2_right_click_multiselect_and_k_opens()
	_reset()
	_t3_capacity_split_across_duels()
	_reset()
	_t4_right_click_defense_toggle()
	_reset()
	_t5_defender_hold_grants_lock()
	_reset()
	_t6_frontier_scope_after_capture()
	_reset()
	_t7_broken_link_restores_topology()
	_reset()
	_t8_springboard_chain_channel()


func _reset() -> void:
	_arena.sim.duels.clear()
	_arena.hijack_sel.clear()
	for b in [_atk, _tgt, _tgt_h, _other, _ship]:
		b.intrusions.clear()
		b.capture_scope.clear()
		for m in b.modules:
			m.state = TypesScript.State.ACTIVE
			m.hack_lock_remaining = 0.0
			m.hack_lock_core = null
		b.refresh_links()
	_place(_atk, Vector2(0.0, 0.0))
	_place(_tgt, Vector2(80.0, 0.0))
	_place(_tgt_h, Vector2(0.0, -80.0))
	_place(_other, Vector2(-80.0, 0.0))
	_place(_ship, Vector2(900.0, 0.0))


## ① U 只建渗透信道 + D2 起手点 scope=[wl]，不直接开打；K 才开第一场。
func _t1_u_builds_channel_and_scope() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt)
	_check(_tgt.intrusion_from(_atk) != null, "U 建立单向入侵关系（不直接开打）")
	_check(_atk.capture_scope == [wl], "D2 起手点：scope = [对方无线模块]")
	_check(_arena.sim.duels.duels.is_empty(), "U 不直接开拔河场，等 K")
	_check(_arena.hijack_sel == [wl], "起手点进入选中集，按 K 就能开打")


## ② 右键多选 + 取消 + K 同时开打并清空选中（0.0.6 阶段 42/53）。
func _t2_right_click_multiselect_and_k_opens() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt)          # 建链并把 wl 放进选中
	_arena._try_right_click(_arena.sim.player_assembly.global_position)  # 点自己 → 不消费
	_check(_arena.hijack_sel == [wl], "右键点自己的块不污染选中集")
	_arena._try_right_click(_tgt.module_world_position(wl))
	_check(_arena.hijack_sel.is_empty(), "右键同一个目标 = 取消选中")
	_arena._try_right_click(_tgt.module_world_position(wl))
	_check(_arena.hijack_sel == [wl], "再右键 = 重新选中")
	_arena._tap_intrusion()
	_check(_arena.sim.duels.duels.size() == 1 and _arena.hijack_sel.is_empty(),
		"K 开成场并清空选中（开打后与选中无关）")
	var dd = _arena.sim.duels.of_target(wl)
	_check(not dd.is_empty() and dd["attacker"] == _atk, "场挂在起手点无线模块上")


## ③ 黑客算力在多场拔河上按 1/n 主动均摊；守方停手退出分母。
func _t3_capacity_split_across_duels() -> void:
	var a = _arena.sim.duels
	var d1 = a.open(_atk, _tgt.wireless_module())
	var d2 = a.open(_atk, _other.wireless_module())
	_check(not d1.is_empty() and not d2.is_empty(), "同一攻方同时开两场")
	# 单场冲量 = 0.09 × 算力 1.8 × 1/2（连打不吃链路质量，0.0.6 口径）
	var want1: float = 0.09 * 1.8 * 0.5
	var want2: float = want1
	a.tap(_atk, d1["target"])
	a.tap(_atk, d2["target"])
	_check(absf(float(d1["progress"]) - want1) < 0.002 \
			and absf(float(d2["progress"]) - want2) < 0.002,
		"两场均摊：每场 %.3f（0.09 × 1.8 × 1/2，不吃质量）" % want1)
	# 回到单场：冲量恢复满额
	a.close(d2["target"])
	a.tap(_atk, d1["target"])
	_check(absf(float(d1["progress"]) - (want1 * 3.0)) < 0.002,
		"回到单场后冲量恢复 %.3f（+%.3f）" % [float(d1["progress"]), want1 * 2.0])


## ④ 右键正在守的模块 = 停手 / 接回，条子和进度都留着。
func _t4_right_click_defense_toggle() -> void:
	var a = _arena.sim.duels
	# 敌方攻我方无线模块：我是守方
	var d = a.open(_tgt_h, _atk.wireless_module())
	d["progress"] = 0.4
	var m = d["target"]
	_arena._try_right_click(_atk.module_world_position(m))
	_check(not bool(d["defending"]) and absf(float(d["progress"]) - 0.4) < 0.001,
		"右键守方模块 = 停手（进度 %.2f 留着）" % float(d["progress"]))
	_check(not a.tap(_atk, m), "停手后守方按 K 不生效")
	_arena._try_right_click(_atk.module_world_position(m))
	_check(bool(d["defending"]), "再右键 = 接回出力")
	_check(a.tap(_atk, m), "接回后守方按 K 生效")


## ⑤ 守方反推满（条子被顶到 −1）→ D12 子树锁 3 秒 + 攻方关系断开；锁到期清核心引用。
func _t5_defender_hold_grants_lock() -> void:
	var a = _arena.sim.duels
	var m = _tgt_h.wireless_module()
	var d = a.open(_atk, m)
	d["progress"] = 0.3
	# 守方回拽 0.211/秒（叶 0.167 + 黑客 0.044）：0.3 → −1 约 6.2 秒
	for _i in 420:
		a.tick(DT)
	_check(a.of_target(m).is_empty(), "守方反推满 → 这一场散场")
	_check(float(m.hack_lock_remaining) > 2.0 and a.is_locked(m),
		"D12 目标锁写入（%.2fs，子树级 is_locked）" % float(m.hack_lock_remaining))
	_check(m.hack_lock_core == _tgt_h.control_core(), "锁带守方核心引用")
	_check(_tgt_h.intrusion_from(_atk) == null, "守方守住 → 攻方入侵关系断开")
	_arena._toggle_link_with(_tgt_h)
	_check(not _arena.hijack_sel.has(m), "锁期间该模块不可选（U 不会把它放进选中集）")
	for _i in 190:
		a.tick(DT)
	_check(float(m.hack_lock_remaining) <= 0.0 and m.hack_lock_core == null,
		"锁到期自动释放并清核心引用")


## ⑥ 0.0.6 体验：夺下无线模块 → 归属转移、链路不断、D2′ 逐格推进。
func _t6_frontier_scope_after_capture() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt)
	var d = _arena.sim.duels.open(_atk, wl, IntrusionRules.CHANNEL_WIRELESS)
	d["progress"] = 0.9
	# 连打过顶即结算（0.0.6：冲量 + 回拽合起来看输赢）
	_arena.sim.duels.tap(_atk, wl)
	for _i in 10:
		_arena.sim.duels.tick(DT)
	_check(wl.state == TypesScript.State.ACTIVE, "读条打满 → 无线模块仍 ACTIVE（不制服）")
	_check(_tgt.owner_root(wl) == _atk.control_core(), "D4 归属转移：wl 改挂攻方锚点")
	_check(_tgt.intrusion_from(_atk) != null and _tgt.has_intrusion_from(_atk),
		"夺取完成 → 入侵链路不断（关系保留）")
	var frontier: Array = _atk.capture_scope
	_check(not frontier.is_empty() and not frontier.has(wl),
		"D2′ 打满后 scope 推进到 physical frontier（%d 块，不含已夺的 wl）" % frontier.size())
	# 接着打第二格，验证 0.0.6 的逐格推进体验
	var next_m = frontier[0]
	var d2 = _arena.sim.duels.open(_atk, next_m, IntrusionRules.CHANNEL_WIRELESS)
	_check(not d2.is_empty(), "第二格可开拔河场（链路未断）")
	d2["progress"] = 0.9
	_arena.sim.duels.tap(_atk, next_m)
	for _i in 10:
		_arena.sim.duels.tick(DT)
	_check(next_m.state == TypesScript.State.DISABLED, "攻根：核心被制服（DISABLED）")
	_check(_tgt.intrusion_from(_atk) != null, "攻根后入侵链路仍保留")
	_check(_tgt.owner_root(wl) == _atk.control_core(),
		"攻根后已夺模块仍归攻方（D6，owner_root=%s）" % str(_tgt.owner_root(wl)))


## ⑦ 链路自然失效（超距）→ 已夺模块回原主（D8/D11.3 断链自愈）。
func _t7_broken_link_restores_topology() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt)
	var d = _arena.sim.duels.open(_atk, wl, IntrusionRules.CHANNEL_WIRELESS)
	d["progress"] = 0.9
	_arena.sim.duels.tap(_atk, wl)
	for _i in 10:
		_arena.sim.duels.tick(DT)
	_check(_tgt.owner_root(wl) == _atk.control_core(), "夺下后 wl 归攻方")
	_place(_tgt, Vector2(900.0, 0.0))
	_tgt._tick_intrusion(0.0)
	_check(_tgt.intrusion_from(_atk) == null, "超距 → 入侵关系自然失效")
	_check(_tgt.owner_root(wl) == _tgt.control_core(), "断链回原主：wl 重归守方核心")


## ⑧ 跳板落盘（0.0.6 B3/D2′ `_ensure_attack_channel`）：夺下无人机的无线模块后，
## 锚点车无线模块（它的正常配对 peer、超出直连量程）经链式信道可选中、可开打、可夺取；
## 跳板断链 → 跳板场散场。
func _t8_springboard_chain_channel() -> void:
	var a = _arena.sim.duels
	var drone_wl = _tgt.wireless_module()
	var ship_wl = _ship.wireless_module()
	_check(not _ship.intrusion_live(_atk), "锚点车在直连量程外，直连链路不成立")
	_check(_tgt.pair_wireless(ship_wl), "无人机 wl ↔ 锚点车 wl 正常配对（跳板的物理腿）")
	# 先夺下无人机的无线模块（真实 K 流程：U 建链把 wl 放进选中集，K 开打并清空选中）
	_arena._toggle_link_with(_tgt)
	_arena._tap_intrusion()
	var d = a.of_target(drone_wl)
	_check(not d.is_empty(), "跳板链第一格：无人机 wl 开打")
	d["progress"] = 0.9
	a.tap(_atk, drone_wl)
	for _i in 10:
		a.tick(DT)
	_check(_tgt.owner_root(drone_wl) == _atk.control_core(), "跳板已夺下：无人机 wl 归攻方")
	_check(_atk.capture_scope.has(ship_wl), "D2′ frontier 含跳板对端（锚点车 wl）")
	# 右键选中母舰 wl + 按 K：链式信道固化成直接入侵并开打
	_arena._try_right_click(_ship.module_world_position(ship_wl))
	_check(_arena.hijack_sel == [ship_wl], "跳板目标可右键选中（reachability 含跳板）")
	_arena._tap_intrusion()
	var d2 = a.of_target(ship_wl)
	_check(not d2.is_empty(), "跳板场开成（check_open 放行链式信道）")
	_check(_ship.intrusion_from(_atk) != null,
		"0.0.6 _ensure_attack_channel：链式信道落盘成直接入侵")
	# 通道按跳板续活：连打推进、不会第一帧被散掉
	a.tap(_atk, ship_wl)
	_check(float(d2["progress"]) > 0.0, "跳板场连打推进（进度 %.3f）" % float(d2["progress"]))
	for _i in 5:
		a.tick(DT)
	_check(not a.of_target(ship_wl).is_empty(), "跳板场续活（0.0.6 _duel_channel_live）")
	# 打满结算：母舰 wl 归攻方
	d2["progress"] = 0.9
	a.tap(_atk, ship_wl)
	for _i in 10:
		a.tick(DT)
	_check(_ship.owner_root(ship_wl) == _atk.control_core(), "跳板夺取结算：锚点车 wl 归攻方")
	# 跳板断链（无人机超距 → 关系失效）→ 跳板场不再成立
	_place(_tgt, Vector2(900.0, 900.0))
	_tgt._tick_intrusion(0.0)
	for _i in 5:
		a.tick(DT)
	_check(a.of_target(ship_wl).is_empty(), "跳板断链 → 跳板场散场")


func _spawn(defs: Array):
	var specs: Array = [{"def": defs[0], "xform": Transform2D.IDENTITY}]
	var y := -34.0
	var bank_n := 0
	for i in range(1, defs.size()):
		# bank 模块沿 +x 一字排开（不重叠）：端点选普通无线后，右键要能点中每一块
		var at := Vector2(60.0, 44.0 * bank_n) if defs[i].bank_size > 0 \
			else Vector2(0.0, y)
		if defs[i].bank_size <= 0:
			y -= 40.0
		else:
			bank_n += 1
		specs.append({"def": defs[i], "xform": Transform2D(0.0, at)})
	var asm = _arena.bake.spawn_component(specs)
	if asm == null:
		return null
	_arena.assemblies.append(asm)
	return asm


func _place(asm, pos: Vector2) -> void:
	if asm == null:
		return
	asm.position = pos
	asm.rotation = 0.0


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[signal_duel] PASS  ", what)
	else:
		_fail += 1
		print("[signal_duel] FAIL  ", what)


func _read(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	var s = f.get_as_text()
	f.close()
	return s


func _restore(path: String, text: String) -> void:
	if text.is_empty():
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()
