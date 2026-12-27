extends Node2D

## 【测试工装 · 不属于引擎】电子战拔河全链（0.0.6 arena.gd 原文实现，2026-12-25 置换后重写）。
##
## 直接驱动 arena_view 的 0.0.6 真实入口：
##   U  = `_toggle_link_with(a, host_wl)`（建单向渗透信道 + D2 scope=[对方无线模块]）
##   右键 = `_try_right_click(pos)` → `_try_hijack_select`（多选 / 停手接回）
##   K  = `_hijack_step(DT, tapped)`（开场 / 连打推进 / 均摊；帧内同步调用，不受真实键盘影响）
## 账本 = `sim.duels`（普通数组，场对象 = arena_view.Duel：target/attacker/entry/progress/engaged/window）。
##
## 0.0.6 口径要点（判据全部由原文常数推出）：
##   冲量 = HIJACK_TAP(0.09) × 算力 / 场数；回拽 = (SHRUG(0.3)×子树 + 黑客×0.10) / 1.8 × 血量比；
##   每帧推进 = 冲量(仅 tapped) − 回拽×DT；攻场撒手 → 条子滑到 −1 → D12 目标锁 3 秒。
##
## 用法：godot --headless --path . res://tools/tests/signal_duel_unit.tscn
## 退出码 = 失败条数（0 = 全过）。会动账本：先备份、测完写回。

const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const PlayerFleet = preload("res://engine/strategy/player_fleet.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const TypesScript = preload("res://engine/core/types.gd")

const FLAT := "res://tools/tests/signal/levels/e1_link.json"
const DT := 1.0 / 60.0
## 0.0.6 原文常数（arena_view.gd 电子战常量区）
const TAP := 0.09
const TIME := 1.8
const SHRUG := 0.3
const RESK := 0.10
const KLOCK := 3.0

var _pass := 0
var _fail := 0
var _backup := ""
var _arena = null
var _atk = null   # 攻方（玩家车 A）：hull + hacker + wl（算力 1.8）
var _tgt = null   # 守方 B：hull + wl + aim（三块物理邻接，供 frontier 判据）
var _tgt_h = null # 守方 B′：hull + hacker + wl（回拽 0.211）
var _other = null # 另一台可入侵目标（用于两场并行均摊）
var _ship = null  # 锚点替身：hull + wl（与无人机的 wl 正常配对，跳板场景的终点）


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
		await _run()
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
	# 工装摆位是散开的（为量链路距离），手动补物理邻接 links 供 D2′ frontier 与归属上溯判据
	for b in [_atk, _tgt, _tgt_h, _other, _ship]:
		for i in range(1, b.modules.size()):
			_arena.sim.bake.link(b.modules[0], b.modules[i])
	for b in [_atk, _tgt, _tgt_h, _other]:
		b.freeze = true
	# 测试场必须显式指认控制核心（assembly.gd：TEST_FAKE_CONTROLLER=false，
	# 无核自动指认被禁止——否则 `_is_hijackable` 的 mine 判空直接拦掉全部目标）
	for b in [_atk, _tgt, _tgt_h, _other, _ship]:
		b.controller_module = b.modules[0]
	_ship.freeze = true
	_arena.sim.player_assembly = _atk
	# 0.0.6 口径：K 的总推进力 = 1.0 + 活黑客强度（`_hack_capacity` 原文）
	_check(absf(_arena._hack_capacity() - 1.8) < 0.001,
		"攻方算力 = 1.0 + 黑客 0.8 = %.2f（0.0.6 `_hack_capacity`）" % _arena._hack_capacity())


func _run() -> void:
	await _reset()
	_t0_pull_rates()
	await _reset()
	_t1_u_builds_channel_and_scope()
	await _reset()
	_t2_right_click_multiselect_and_k_opens()
	await _reset()
	_t3_capacity_split_across_duels()
	await _reset()
	_t4_right_click_defense_toggle()
	await _reset()
	_t5_defender_hold_grants_lock()
	await _reset()
	_t6_frontier_scope_after_capture()
	await _reset()
	_t7_broken_link_restores_topology()
	await _reset()
	_t8_springboard_chain_channel()
	await _reset()
	_t9_emp_unparent_then_readopt()
	await _reset()
	_t10_destroy_middle_orphan_adopt_or_null()


func _reset() -> void:
	_arena.sim.duels.clear()
	_arena.hijack_sel.clear()
	for b in [_atk, _tgt, _tgt_h, _other, _ship]:
		b.unpair_wireless()
		b.intrusions.clear()
		b.capture_scope.clear()
		for m in b.modules:
			m.state = TypesScript.State.ACTIVE
			m.hp = m.def.hp
			m.hack_lock_remaining = 0.0
			m.hack_lock_core = null
		b.refresh_links()
	_place(_atk, Vector2(0.0, 0.0))
	_place(_tgt, Vector2(80.0, 0.0))
	_place(_tgt_h, Vector2(0.0, -80.0))
	_place(_other, Vector2(-80.0, 0.0))
	_place(_ship, Vector2(900.0, 0.0))
	# 物理空间同一帧内不反映刚体传送，等一帧再让右键点查询能命中
	await get_tree().physics_frame


## ⓪ 0.0.6 回拽速率表（`_hijack_pull` 原文公式直接量）：
##    (0.3×子树 + 黑客×0.10) / 1.8 × 血量比。
func _t0_pull_rates() -> void:
	var wl = _tgt.wireless_module()
	var wl_h = _tgt_h.wireless_module()
	# 叶（子树 1，无黑客）：0.3/1.8 = 0.166667
	_check(absf(_arena._hijack_pull(wl, null) - 0.3 * 1.0 / TIME) < 0.0005,
		"叶回拽 = %.4f（0.3×1/1.8）" % _arena._hijack_pull(wl, null))
	# 叶 + 守方黑客 0.8：(0.3 + 0.08)/1.8 = 0.211111
	_check(absf(_arena._hijack_pull(wl_h, null) - (0.3 + 0.8 * RESK) / TIME) < 0.0005,
		"守方带黑客回拽 = %.4f（0.3+0.08 / 1.8）" % _arena._hijack_pull(wl_h, null))
	# 根（子树 3：hull+wl+aim）：0.9/1.8 = 0.5
	var hull = _tgt.modules[0]
	_check(absf(_arena._hijack_pull(hull, null) - 0.3 * 3.0 / TIME) < 0.0005,
		"根回拽 = %.4f（0.3×3/1.8，D3 子树规模）" % _arena._hijack_pull(hull, null))
	# 血量比：半血叶回拽减半
	wl.hp = wl.def.hp * 0.5
	_check(absf(_arena._hijack_pull(wl, null) - 0.3 / TIME * 0.5) < 0.0005,
		"半血叶回拽 = %.4f（×血量比 0.5）" % _arena._hijack_pull(wl, null))
	wl.hp = wl.def.hp
	# 被攻方夺走的黑客不再护树：把 B′ 的黑客改挂攻方 → 黑客项归零
	var hack_h = _tgt_h.modules[1]
	hack_h.connected_by = _atk.control_core()
	_check(absf(_arena._hijack_pull(wl_h, null) - 0.3 / TIME) < 0.0005,
		"黑客被夺后回拽回落 = %.4f（只剩规模项）" % _arena._hijack_pull(wl_h, null))


## ① U 只建渗透信道 + D2 起手点 scope=[wl]，不直接开打；选中靠右键。
func _t1_u_builds_channel_and_scope() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt, _atk.wireless_module())
	_check(_tgt.intrusion_from(_atk) != null, "U 建立单向入侵关系（不直接开打）")
	_check(_atk.capture_scope == [wl], "D2 起手点：scope = [对方无线模块]")
	_check(_arena.sim.duels.is_empty(), "U 不直接开拔河场，等 K")
	_check(_arena.hijack_sel.is_empty(), "0.0.6：U 不进选中集，选中靠右键")


## ② 右键多选 + 取消 + K 同时开打并清空选中（0.0.6 `_try_hijack_select`）。
func _t2_right_click_multiselect_and_k_opens() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt, _atk.wireless_module())
	_arena._try_right_click(_atk.global_position)  # 点自己 → 不消费
	_check(_arena.hijack_sel.is_empty(), "右键自己的块不污染选中集")
	_arena._try_right_click(_tgt.module_world_position(wl))
	_check(_arena.hijack_sel == [wl], "右键可夺目标 = 选中")
	_arena._try_right_click(_tgt.module_world_position(wl))
	_check(_arena.hijack_sel.is_empty(), "再右键同一块 = 取消选中")
	_arena._try_right_click(_tgt.module_world_position(wl))
	_check(_arena.hijack_sel == [wl], "再右键 = 重新选中")
	_arena._hijack_step(DT, true)
	_check(_arena.sim.duels.size() == 1 and _arena.hijack_sel.is_empty(),
		"K 开成场并清空选中（开打后与选中无关）")
	var d = _duel_on(wl)
	_check(d != null and d.is_attack() and d.target == wl, "场挂在起手点无线模块上（攻场）")
	# 首敲冲量：0.09 × 1.8 / 1 − 叶回拽×DT
	var want: float = TAP * 1.8 - 0.3 * 1.0 / TIME * DT
	_check(absf(d.progress - want) < 0.002,
		"首敲进度 %.4f（0.162 − 0.00278）" % d.progress)


## ③ 黑客算力在多场拔河上按 1/n 主动均摊（0.0.6 `_hijack_step` 的 n 分摊）。
func _t3_capacity_split_across_duels() -> void:
	var wl1 = _tgt.wireless_module()
	var wl2 = _other.wireless_module()
	# 两条信道都先建好（0.0.6：通道死的场当场散掉）
	_arena._toggle_link_with(_tgt, _atk.wireless_module())
	_arena._toggle_link_with(_other, _atk.wireless_module())
	# U 各自覆盖 scope，这里手工并起来（候选集语义不变）
	_atk.capture_scope = [wl1, wl2]
	_arena.hijack_sel = [wl1, wl2]
	_arena._hijack_step(DT, true)
	_check(_arena.sim.duels.size() == 2, "同一攻方同时开两场")
	var d1 = _duel_on(wl1)
	var d2 = _duel_on(wl2)
	_check(d1 != null and d2 != null, "两场都开着")
	# 单场冲量 = 0.09 × 1.8 × 1/2 × 通道质量 − 回拽×DT
	# （§28.8 攻方乘子 L3-1：冲量随攻方链路质量衰减，q 按 link_quality_to 实测）
	var q1: float = _atk.link_quality_to(_tgt)
	var q2: float = _atk.link_quality_to(_other)
	var want1: float = TAP * 1.8 * 0.5 * q1 - 0.3 * 1.0 / TIME * DT
	var want2b: float = TAP * 1.8 * 0.5 * q2 - 0.3 * 1.0 / TIME * DT
	_check(absf(d1.progress - want1) < 0.002 and absf(d2.progress - want2b) < 0.002,
		"两场均摊：%.4f/%.4f（0.09×1.8×1/2×q，q=%.3f/%.3f）" % [want1, want2b, q1, q2])
	# 回到单场：冲量恢复满额（再敲一下）
	_arena._close_duel(d2)
	_arena._hijack_step(DT, true)
	var want2: float = want1 + TAP * 1.8 * q1 - 0.3 * 1.0 / TIME * DT
	_check(absf(d1.progress - want2) < 0.002,
		"回到单场后冲量恢复 %.4f（+%.4f）" % [d1.progress, TAP * 1.8 * q1])


## ④ 右键正在守的模块 = 停手 / 接回，条子和进度都留着（0.0.6 `_toggle_defense`）。
func _t4_right_click_defense_toggle() -> void:
	# 敌方攻我方无线模块：我是守方（0.0.6 `_sync_defense_duels`：一条关系一场）
	var m = _atk.wireless_module()
	_atk.add_intrusion(_tgt_h, m, 1.0)
	_arena._sync_defense_duels()
	var d = _duel_on(m)
	_check(d != null and not d.is_attack() and d.attacker == _tgt_h,
		"守方场自动开在被打的那一块上（attacker = 敌车）")
	d.progress = 0.4
	_arena._try_right_click(_atk.module_world_position(m))
	_check(not d.engaged and absf(d.progress - 0.4) < 0.001,
		"右键守方模块 = 停手（进度 %.2f 留着）" % d.progress)
	# 停手后按 K：不吃敲击冲量，只掉对方的推进量
	_arena._hijack_step(DT, true)
	var foe_hz: float = 3.0 * 0.8 * 1.0  # REMOTE_TAP_PER_POWER × 黑客强度 × share
	_check(absf(d.progress - (0.4 - TAP * foe_hz * DT)) < 0.002,
		"停手后按 K 不生效（只掉敌方 %.4f/帧）" % (TAP * foe_hz * DT))
	_arena._try_right_click(_atk.module_world_position(m))
	_check(d.engaged, "再右键 = 接回出力")
	# 接回后按 K：吃敲击冲量
	var p0: float = d.progress
	_arena._hijack_step(DT, true)
	_check(absf(d.progress - (p0 + 0.3 * 1.0 / TIME * DT + TAP * 1.8 - TAP * foe_hz * DT)) < 0.002,
		"接回后按 K 生效（+冲量 +抵抗 −敌方推进）")


## ⑤ 攻场撒手 → 条子滑到 −1 → D12 目标锁 3 秒（0.0.6 `_duel_lose` 攻场分支）。
func _t5_defender_hold_grants_lock() -> void:
	var m = _tgt_h.wireless_module()
	_arena._toggle_link_with(_tgt_h, _atk.wireless_module())
	_atk.capture_scope = [m]
	_arena.hijack_sel = [m]
	_arena._hijack_step(DT, true)
	_check(_duel_on(m) != null, "攻场已开")
	# 守方回拽 0.211/秒（叶 0.167 + 黑客 0.044）：开场后条子在 +0.159，
	# 滑到 −1 要走 1.159/0.211 ≈ 330 帧（5.5 秒）
	for _i in 340:
		_arena._hijack_step(DT, false)
	_check(_duel_on(m) == null, "攻方撒手 → 条子被顶到 −1，这场散掉")
	_check(m.hack_lock_remaining > 2.0 and _arena._is_hack_locked(m),
		"D12 目标锁写入（%.2fs，子树级 is_locked）" % m.hack_lock_remaining)
	_check(m.hack_lock_core == _tgt_h.control_core(), "锁带守方核心引用")
	_check(_tgt_h.intrusion_from(_atk) != null,
		"0.0.6：进攻失败不撤信道（关系保留，U 再按才解除）")
	_arena._try_right_click(_tgt_h.module_world_position(m))
	_check(_arena.hijack_sel.is_empty(), "锁期间该模块不可选（右键选不中）")
	# 锁到期自动释放并清核心引用（3 秒 = 180 帧）
	for _i in 185:
		_arena._hijack_step(DT, false)
	_check(m.hack_lock_remaining <= 0.0 and m.hack_lock_core == null,
		"锁到期自动释放并清核心引用")


## ⑥ 夺下无线模块 → 归属转移、链路不断、D2′ 逐格推进、攻根 DISABLED。
func _t6_frontier_scope_after_capture() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt, _atk.wireless_module())
	_atk.capture_scope = [wl]
	_arena.hijack_sel = [wl]
	# 连打 7 下打满（每下净 +0.15922）：0.15922 × 7 = 1.1146 ≥ 1
	for _i in 7:
		_arena._hijack_step(DT, true)
	_check(wl.state == TypesScript.State.ACTIVE, "读条打满 → 无线模块仍 ACTIVE（不制服）")
	_check(_tgt.owner_root(wl) == _atk.control_core(),
		"D4 归属转移：wl 改挂攻方黑客模块，owner_root 上溯归攻方")
	_check(wl.connected_by == _arena._capture_anchor(wl) and wl.connected_by != _atk.control_core(),
		"D4 挂树：wl 的父 = 攻方黑客/捕获模块本身（不是核心）——它被从原逻辑树摘下、挂到入侵方名下")
	_check(_tgt.intrusion_from(_atk) != null, "夺取完成 → 入侵链路不断（关系保留）")
	var frontier: Array = _atk.capture_scope
	_check(not frontier.is_empty() and not frontier.has(wl),
		"D2′ 打满后 scope 推进到 physical frontier（%d 块，不含已夺的 wl）" % frontier.size())
	# 接着打第二格（frontier 里的敌方核心 hull），验证逐格推进 + 攻根
	var next_m = null
	for f in frontier:
		if f.def.is_core:
			next_m = f
			break
	_check(next_m != null, "frontier 含敌方核心（第二格目标存在）")
	_atk.capture_scope = [next_m]
	_arena.hijack_sel = [next_m]
	_arena._hijack_step(DT, true)
	_check(_duel_on(next_m) != null, "第二格可开拔河场（链路未断）")
	# 根子树 = 2（hull+aim，wl 已被夺走）：回拽 0.3×2/1.8 = 0.3333/秒
	for _i in 7:
		_arena._hijack_step(DT, true)
	_check(next_m.state == TypesScript.State.DISABLED, "攻根：核心被制服（DISABLED）")
	_check(_tgt.intrusion_from(_atk) != null, "攻根后入侵关系保留（摘核心不清关系）")
	# 0.0.6 D6 原义：已夺模块仍挂攻方锚点（connected_by 拓扑归属，重建按结构判断保留）。
	# owner_root 的导电检查要求被攻方有控制源（intrusion_live）——核心被摘后导电恒假，
	# 上溯判 null 是 0.0.6 原文行为，归属断言落在 connected_by 上。
	_tgt.refresh_links()
	_check(wl.connected_by == _arena._capture_anchor(wl),
		"攻根后已夺模块仍挂攻方锚点（D6 拓扑归属，重建不吐回守方）")


## ⑦ 物理链路失效（无线模块被打坏/EMP）→ 已夺模块脱管（D8/A4 自愈）。
## 2026-12-26 用户定音：距离不拆入侵关系，只有无线模块本体失效才算链路断了。
func _t7_broken_link_restores_topology() -> void:
	var wl = _tgt.wireless_module()
	_arena._toggle_link_with(_tgt, _atk.wireless_module())
	_atk.capture_scope = [wl]
	_arena.hijack_sel = [wl]
	for _i in 7:
		_arena._hijack_step(DT, true)
	_check(_tgt.owner_root(wl) == _atk.control_core(), "夺下后 wl 归攻方")
	# 距离拉开不拆关系（夺取纯拓扑）
	_place(_tgt, Vector2(900.0, 0.0))
	_tgt._tick_intrusion(0.0)
	_check(_tgt.intrusion_from(_atk) != null, "超距 → 入侵关系仍活（夺取纯拓扑）")
	# 无线模块本体失效 = 物理链路断了 → 关系自然失效
	# （hacker 也是 bank 模块，wireless_module() 取表序第一块，须把攻方 bank 全打坏）
	for m in _atk.modules:
		if m.def.bank_size > 0:
			m.state = TypesScript.State.DISABLED
	_tgt._tick_intrusion(0.0)
	_check(_tgt.intrusion_from(_atk) == null, "无线模块失效 → 入侵关系失效")
	# 0.0.6 口径：夺取边失去入侵依据 → 重建时清掉（_rebuild_connected_by），
	# wl 沿物理邻接 BFS 重新挂回守方核心树下（它仍焊在守方 hull 上）。
	_tgt.refresh_links()
	_check(_tgt.owner_root(wl) != _atk.control_core(), "断链后不再归攻方")
	_check(_tgt.owner_root(wl) == _tgt.control_core(),
		"断链后 wl 回归守方物理树（owner_root = 守方核心）")


## ⑧ 跳板落盘（0.0.6 B3/D2′ `_ensure_attack_channel`）：夺下无人机的无线模块后，
## 锚点车无线模块（它的正常配对 peer、超出直连量程）经链式信道可选中、可开打、可夺取；
## 落盘后跳板断链不影响已固化的直接入侵（0.0.6 固化语义）。
func _t8_springboard_chain_channel() -> void:
	var drone_wl = _tgt.wireless_module()
	var ship_wl = _ship.wireless_module()
	_check(_ship.intrusion_from(_atk) == null, "锚点车尚无入侵关系（需走跳板）")
	_check(_tgt.pair_wireless(ship_wl), "无人机 wl ↔ 锚点车 wl 正常配对（跳板的物理腿）")
	# 先夺下无人机的无线模块：U 建链 → 右键选中 → K 连打 7 下
	_arena._toggle_link_with(_tgt, _atk.wireless_module())
	_arena._try_right_click(_tgt.module_world_position(drone_wl))
	_check(_arena.hijack_sel == [drone_wl], "跳板链第一格：无人机 wl 选中")
	for _i in 7:
		_arena._hijack_step(DT, true)
	_check(_tgt.owner_root(drone_wl) == _atk.control_core(), "跳板已夺下：无人机 wl 归攻方")
	_check(_atk.capture_scope.has(ship_wl),
		"D2′ frontier 含跳板对端（被夺无线模块的正常配对 peer，B3）")
	# 右键选中锚点车 wl + 按 K：链式信道固化成直接入侵并开打
	_arena._try_right_click(_ship.module_world_position(ship_wl))
	_check(_arena.hijack_sel == [ship_wl], "跳板目标可右键选中（reachability 含跳板）")
	_arena._hijack_step(DT, true)
	var d2 = _duel_on(ship_wl)
	_check(d2 != null, "跳板场开成（`_ensure_attack_channel` 放行链式信道）")
	_check(_ship.intrusion_from(_atk) != null,
		"0.0.6 `_ensure_attack_channel`：链式信道落盘成直接入侵")
	_check(d2.progress > 0.0, "跳板场连打推进（进度 %.4f）" % d2.progress)
	# 打满结算：落盘条目让夺取边的 connected_by 能在 bake/重建里被结构判断保留。
	# 2026-12-26 定音：夺取纯拓扑，超距不再让 intrusion_live 判死。
	# §28.8 乘子（L3-1）：跳板端到端质量 < 1，敲满次数按质量折算——自适应敲到收场。
	for _i in 600:
		if _duel_on(ship_wl) == null:
			break
		_arena._hijack_step(DT, true)
	# 断跳板后归属不掉回守方（落盘的直接入侵关系仍在）
	_tgt.unpair_wireless()
	_ship.refresh_links()
	_check(ship_wl.connected_by == _arena._capture_anchor(ship_wl),
		"跳板夺取结算：锚点车 wl 改挂攻方黑客模块（D4 拓扑归属）")
	_check(_ship.intrusion_from(_atk) != null, "落盘的直接入侵条目保留（固化依据）")
	_check(_ship.owner_root(ship_wl) != ship_wl.assembly.modules[0],
		"跳板断链 + 重建：夺取边不掉回守方（0.0.6 固化语义）")


func _duel_on(m):
	for d in _arena.sim.duels:
		if d.target == m:
			return d
	return null


## 拆一条物理对接边（测试工装专用）：把星形链接改成链式 核心→A→B。
func _unlink(a, b) -> void:
	a.links = a.links.filter(func(w): return w.get_ref() != b)
	b.links = b.links.filter(func(w): return w.get_ref() != a)


## ⑨ EMP 去父（C1′）与归零认亲（0.0.6 已实现，2026-12-26 用户点名补钉）：
## 失去父节点的模块在干扰归零后要沿物理接缘认一次亲——认（有对接的）邻居当父；
## 树重建后子树重挂。机制必须游戏里看得到，不能只在测试账本里成立。
func _t9_emp_unparent_then_readopt() -> void:
	var hull = _tgt.modules[0]
	var a = _tgt.modules[1]
	var b = _tgt.modules[2]
	_unlink(hull, b)
	_arena.sim.bake.link(a, b)
	_check(hull.connected_by == null and a.connected_by == hull and b.connected_by == a,
		"链式树就位：核心(根) → A → B（物理对接边两条）")
	# EMP 打满 A：当场去父（C1′：写 null + 记标记），不触发重建、子树不动
	a.add_jam(1.0)
	_check(a.jam >= 1.0 and a.emp_effect != null, "EMP 打满：A 进入去父状态")
	_check(a.connected_by == null, "C1′ 去父：A 的父指针当场置空（游离树根）")
	_check(b.connected_by == a, "子树跟随：B 仍挂 A（EMP 只动被击中那一块的父）")
	_check(_tgt.owner_root(a) == null and _tgt.owner_root(b) == null,
		"导电断：A/B 上溯不到活核心 → 无写入者（游戏表现 = 这两块脱管）")
	# 干扰归零：_release_emp → assembly.refresh_links() → 沿物理接缘认一次亲
	# （jam_hold 0.6s 静默 + 0.45/s 回落，逐步喂到清零）
	for _i in 10:
		if a.jam <= 0.0:
			break
		a.tick_jam(1.0)
	_check(a.jam <= 0.0 and a.emp_effect == null, "干扰归零：A 复活")
	_check(a.connected_by == hull,
		"归零认亲：A 沿物理接缝认（有对接的）邻居核心当父")
	_check(b.connected_by == a, "树重建重挂：B 的默认边重算后仍挂 A（链式 BFS）")
	_check(_tgt.owner_root(a) == hull and _tgt.owner_root(b) == hull,
		"归属恢复：A/B 的写入者重新上溯到守方核心")


## ⑩ 打碎中间块：下游孤儿沿物理接缘认亲；**找不到（有对接的）活邻居父才是 null**
## （0.0.6 D9 失效让位 / D8-A4 自愈，2026-12-26 用户点名补钉）。
func _t10_destroy_middle_orphan_adopt_or_null() -> void:
	var hull = _tgt.modules[0]
	var a = _tgt.modules[1]
	var b = _tgt.modules[2]
	_unlink(hull, b)
	_arena.sim.bake.link(a, b)
	_check(b.connected_by == a, "链式树就位：B 挂 A（B 的唯一对接邻居是 A）")
	# 真实入口打碎 A：断边 + 按连接图重算分量（lifecycle._destroy_module → bake）
	_arena.sim.lifecycle.break_module(_tgt, a)
	_check(a.state == TypesScript.State.DESTROYED, "A 被析构")
	_check(b.connected_by == null,
		"孤儿无亲可认：B 的对接邻居没了，找不到父 → 父指针 null（游离根）")
	_check(_tgt.owner_root(b) == null, "无写入者：孤儿的上游没有活核心")
	var body_b = b.assembly
	_check(body_b != null and body_b.chain_root(b) == b,
		"孤儿自成为游离树的根（可被其它有核车对接收编）")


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
	var asm = _arena.sim.bake.spawn_component(specs)
	if asm == null:
		return null
	_arena.sim.assemblies.append(asm)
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
