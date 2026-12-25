class_name DuelSet
extends RefCounted

## 拔河读条（旧 0.0.6 的 `game.duels`，v0.0.5 重建版；DESIGN §28.4 · TESTPLAN 57-D）。
##
## 状态只有一件事：**每场一条进度（0..1）**。攻守是同一场的两个视角——
## 攻方推、守方顶，谁先到顶谁赢。条子画在 `target`（被夺的那一块）上，
## 同一块模块同一时刻最多一场。
##
## 进度存在这里而不是 `AssemblyBody.intrusions` 里：本体只回答
## "这条入侵关系还成不成立"，读条是攻方的账。两者分开后，
## 被打断链路只清关系、不动进度；读条满了动模块归属，但**不清关系**——
## 夺取链路靠 `_tick_intrusion` 自然失效（超距 / 端点损坏 / 主动撤销），
## 所以夺下无线模块后仍能继续沿 frontier 推进下一格（0.0.6 D2′ / D11）。
##
## 干扰口径（57-D1..D4）全在 `intrusion_rules.gd`，本文件只负责接线：
##   - 无线场：每帧现算攻方到目标的链路质量，断链 → 归零散场（干扰机 = 断路器）；
##   - 物理场（强制对接之后的捕获拔河）：不看质量，双方都不吃干扰；
##   - 守方回拽 = 基础回拽 + 守方活黑客模块的 power（吃不到干扰）。

const IntrusionRules = preload("res://engine/sim/rules/intrusion_rules.gd")

## D12 罚锁（0.0.6 `HACK_K_LOCK`）：守方守住 / 我进攻失败，目标连同子树锁 3 秒。
## 锁是**子树级**的：目标或任一祖先被锁就不可选（`is_locked` 沿 connected_by 上溯）。
const HACK_LOCK_SECONDS := 3.0

## 每场 = {target 模块, attacker 装配体, channel, progress, defending, taps, window, done}
## `defending` = 守方这一侧还在不在出力（右键停手 → false，只是不出力，条子和进度都留着）。
## `progress` −1..1（0.0.6 同款）：+1 攻方推满 → 夺取结算；−1 守方反推满 → D12 罚锁。
## `window` = 连打刷新的在场窗口：条子停在 0 且窗口耗尽 → 静默散场（不罚锁）。
var duels: Array = []
## 仿真宿主（ArenaSim）：D12 罚锁递减要遍历全场模块，结算后要推进玩家的 capture_scope。
var host = null


## 开一场。无线场要求：攻方有活黑客模块、双方无线模块都在、链路成立（`intrusion_live`）。
## 物理场（强制对接之后）不要黑客模块——捕获模块本身就是资格凭证。
## 同一块模块已有场时直接返回那一场（不重开，也不重置进度）。
func open(attacker, target_module, channel := IntrusionRules.CHANNEL_WIRELESS) -> Dictionary:
	if not is_instance_valid(attacker) or target_module == null:
		return {}
	var exist := of_target(target_module)
	if not exist.is_empty():
		return exist
	if not check_open(attacker, target_module, channel).is_empty():
		return {}
	var host = target_module.assembly
	if channel == IntrusionRules.CHANNEL_WIRELESS:
		host.add_intrusion(attacker, target_module, 1.0)
	var d := {
		"target": target_module,
		"attacker": attacker,
		"channel": channel,
		"progress": 0.0,
		"defending": true,
		"taps": 0,
		"window": 0.0,
		"done": false,
	}
	duels.append(d)
	_sync_shares(attacker)
	return d


## 这一场能不能开。"" = 能；否则是**给人看的中文原因**（UI 直接显示，不猜）。
## 判据与 `open` 同源：`open` 先问这一句，所以"按了没反应"永远能解释成一句话。
func check_open(attacker, target_module, channel := IntrusionRules.CHANNEL_WIRELESS) -> String:
	if not is_instance_valid(attacker):
		return "发起方不在场上"
	if target_module == null:
		return "没选中目标模块"
	var host = target_module.assembly
	if host == null or not is_instance_valid(host):
		return "目标模块不属于任何装配体"
	if host == attacker:
		return "不能入侵自己的车"
	if is_locked(target_module):
		return "目标处于 D12 目标锁中（%.1fs）" % maxf(target_module.hack_lock_remaining, 0.0)
	if not of_target(target_module).is_empty():
		return ""      # 已经有场（重复按 U 由调用方当作"撤掉"）
	if channel == IntrusionRules.CHANNEL_CAPTURE:
		return ""
	if attacker.hacker_power() <= 0.0:
		return "你的车没有活的黑客模块（攻方凭证；守方只要有无线模块）"
	# 黑客模块本身就是无线模块（加强版），所以 `wireless_module()` 一定能找到发起端。
	if attacker.wireless_module() == null:
		return "攻方的入侵端点失效（黑客模块被打瘫）"
	var theirs = host.wireless_module()
	if theirs == null:
		return "目标没有无线模块，建不了入侵链路"
	if not attacker.has_active_core():
		return "攻方没有活核心"
	if not host.has_control_source():
		return "目标没有控制源（核心已瘫 / 链路已断）"
	# 跳板（0.0.6 B3/D2′）：目标无线模块的正常配对 peer 已被我夺下、且那条链还活着。
	# 链式信道在 `open` 落盘成直接入侵（0.0.6 `_ensure_attack_channel`），所以这里
	# 不再要求直连量程——被占用的 peer 正是我夺下的那块跳板。
	if springboard_ok(attacker, target_module):
		return ""
	# 0.0.6 `_is_hijackable` 没有"配对占用"这道闸：**配对中的无线模块本来就是
	# 合法的夺取目标**（跳板链的第一格就是它）。"已配对 → 断开"是 U 配对流程
	# 自己的分支（`_toggle_link_with`），与开打资格无关。
	if not attacker.wireless_in_range(attacker.wireless_module(), theirs):
		return "超出无线链路半径（%.0f px）" % maxf(
			attacker.wireless_module().def.wireless_range, theirs.def.wireless_range)
	if not host.intrusion_live(attacker):
		return "入侵链路不成立（端点失效或超出量程）"
	return ""


## 跳板（0.0.6 B3/D2′ `_springboard_reachable`）：target 是一块无线模块，
## 它的正常配对 peer 已被攻方夺下（owner_root == 攻方核心），且 peer 所在的装配体
## 还挂着攻方发起的活入侵关系。链 = 攻方 →（无线链路）→ 被夺的跳板 →（物理配对）→ 目标。
## 落在 sim 层：开打资格（`check_open`）、场续活（`_step`）、右键可达性共用这一份判据。
func springboard_ok(attacker, target_module) -> bool:
	if not is_instance_valid(attacker) or target_module == null \
			or not is_instance_valid(target_module):
		return false
	if target_module.def.bank_size <= 0:
		return false
	var peer = target_module.get_state(&"peer", null)
	if not is_instance_valid(peer) or peer == target_module:
		return false
	var pasm = peer.assembly
	if not is_instance_valid(pasm):
		return false
	var core = attacker.control_core()
	if core == null:
		return false
	return pasm.owner_root(peer) == core and pasm.has_intrusion_from(attacker)


## 某块模块上的场（没有返回空字典）。
## 返回 Dictionary 而不是 null：GDScript 会把 "null | Dictionary" 的返回值推断成 null 类型，
## 调用方再取下标就编译不过；空字典既表达"没有"，也保住了类型。
func of_target(target_module) -> Dictionary:
	for d in duels:
		if d["target"] == target_module:
			return d
	return {}


## 某台车正在打的最高进度那一场（HUD / K 的默认目标用）。没有返回空字典。
func active_of(attacker) -> Dictionary:
	var best := {}
	for d in duels:
		if d["attacker"] != attacker:
			continue
		if best.is_empty() or float(d["progress"]) > float(best["progress"]):
			best = d
	return best


## 某台车参与的全部场（无论攻守）。
func of_body(body) -> Array:
	var out: Array = []
	for d in duels:
		var host = d["target"].assembly if d["target"] != null else null
		if d["attacker"] == body or host == body:
			out.append(d)
	return out


func progress_of(target_module) -> float:
	var d := of_target(target_module)
	return 0.0 if d.is_empty() else float(d["progress"])


## 主动散掉一块模块上的场（守方停手 / 玩家放弃）。
func close(target_module) -> void:
	var d := of_target(target_module)
	if d.is_empty():
		return
	_drop(d)


## 清空全部场（测试复位 / 换关）。
func clear() -> void:
	for d in duels:
		_drop_relation(d)
	duels.clear()


## 连打：攻方按 K 推进，守方按 K 往回顶。不走这条场（或没有场）返回 false。
## 冲量 = TAP_GAIN × 我方算力 / 我在出力的场数（**不吃链路质量**，0.0.6 口径）：
## 一次按键同时推所有自己参与的场（攻 + 守都算），每场只拿到 1/n——
## "多目标更难"与"停手让出算力"全落在这一个除法上（0.0.6 阶段 41 / 阶段 53）。
## 每次连打刷新在场窗口（0.5s）：条子被顶回 0 且窗口耗尽才静默散场。
func tap(by, target_module) -> bool:
	var d := of_target(target_module)
	if d.is_empty():
		return false
	var attacking: bool = d["attacker"] == by
	# 守方停手的场：按 K 也不算（两边的冲量都不给）
	if not attacking and not bool(d["defending"]):
		return false
	var cap: float = by.hack_capacity()
	var share: float = 1.0 / float(_active_count(by))
	d["progress"] = IntrusionRules.tap(float(d["progress"]),
		1.0 if attacking else -1.0, cap, share)
	d["taps"] = int(d["taps"]) + 1
	d["window"] = IntrusionRules.WINDOW
	return true


## 停手 / 接回（0.0.6 `_toggle_defense`）：只关掉**守方这一侧的出力**（自动抵抗 + 按 K），
## 条子和进度都不动；停手的场退出均摊分母，算力让给别的场。
## 进攻场不能停——开打不可逆。返回 false = 这一场不能停。
func toggle_defense(by, target_module) -> bool:
	var d := of_target(target_module)
	if d.is_empty():
		return false
	if d["attacker"] == by:
		return false
	d["defending"] = not bool(d["defending"])
	return true


## 把"敌人正在入侵我"的每条活关系各开一场（0.0.6 `_sync_defense_duels`）。
## 条子挂在它要夺我的那一块上；同一块同时只挂一条（D12）。
func sync_defense(body) -> void:
	if body == null or not is_instance_valid(body):
		return
	for e in body.intrusions:
		var foe = e["by"]
		if not is_instance_valid(foe) or not body.intrusion_live(foe):
			continue
		var target = e["target"]
		if target == null or not is_instance_valid(target):
			target = body.control_core()
		if target == null or not is_instance_valid(target):
			continue
		if is_locked(target) or not of_target(target).is_empty():
			continue
		duels.append({
			"target": target,
			"attacker": foe,
			"channel": IntrusionRules.CHANNEL_WIRELESS,
			"progress": 0.0,
			"defending": true,
			"taps": 0,
			"window": 0.0,
			"done": false,
		})


## D12 罚锁是否还压着这块模块（子树级：自己或任一祖先被锁）。
func is_locked(m) -> bool:
	if m == null or not is_instance_valid(m):
		return false
	var cur = m
	var guard := 0
	while guard < 256 and cur != null and is_instance_valid(cur):
		guard += 1
		if float(cur.hack_lock_remaining) > 0.0:
			return true
		cur = cur.connected_by
	return false


## 逐帧推进。D12 罚锁先走一帧，断链 / 关系失效 / 打满 / 守方反推满都在这里收场。
func tick(delta: float) -> void:
	_tick_hack_locks(delta)
	if duels.is_empty():
		return
	var keep: Array = []
	for d in duels:
		if _step(d, delta):
			keep.append(d)
	duels = keep


## D12 目标锁每帧递减；到期清掉守方核心引用（引用失效时锁也按时间照常到期）。
func _tick_hack_locks(delta: float) -> void:
	if host == null or not is_instance_valid(host):
		return
	for a in host.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if float(m.hack_lock_remaining) <= 0.0:
				continue
			m.hack_lock_remaining = maxf(0.0, float(m.hack_lock_remaining) - delta)
			if m.hack_lock_remaining <= 0.0:
				m.hack_lock_core = null


## 守方反推满 / 攻方进攻失败：给目标一块 k 秒子树锁（0.0.6 D12 / `_grant_k_lock`）。
func grant_lock(target, core) -> void:
	if target == null or not is_instance_valid(target):
		return
	target.hack_lock_remaining = HACK_LOCK_SECONDS
	target.hack_lock_core = core


# ------------------------------------------------------------ 内部

## 推一场。返回 false = 这场结束（散场原因在这里全部消化掉）。
## 推进口径照 0.0.6 `_advance_duel`：条子只被"出力"推动——攻方连打冲量
## （`tap`，按键才有）、守方被动回拽（连续，叶软根难）。挂机条子自己往回漂，
## 漂到 −1 就是守方反推满（罚锁）；停在 0 且在场窗口耗尽才静默散场（不罚锁）。
func _step(d, delta: float) -> bool:
	var target = d["target"]
	if target == null or not is_instance_valid(target):
		_drop_relation(d)
		return false
	var defender = target.assembly
	if defender == null or not is_instance_valid(defender) or not is_instance_valid(d["attacker"]):
		_drop_relation(d)
		return false

	var q := 1.0
	if d["channel"] == IntrusionRules.CHANNEL_WIRELESS:
		# 通道存活（0.0.6 `_duel_channel_live` 攻方分支 = `_target_reachable`）：
		# 直连链路活着，或跳板成立（目标无线模块的配对 peer 已被我夺下）。
		# 两者都不成立才是"这场不存在了"——不是"慢"，当场散。
		# 0.0.6 原样（2026-12-25 核对）：`intrusion_live` 的端点现算只认 is_active，
		# EMP 把端点打满的当帧通道就死 → `_close_duel`（正是"EMP 打断（重置）拔河"）；
		# 关系本身的存续归 `_tick_intrusion`/`intrusion_link_alive`，不在这里保。
		if defender.intrusion_live(d["attacker"]):
			q = d["attacker"].link_quality_to(defender)
		elif springboard_ok(d["attacker"], target):
			# 跳板场的链路质量只算"我 → 被夺跳板"那一段：后一段是物理配对，不吃干扰；
			# 跳板断链（超距 / 被打掉）时 springboard_ok 掉 false，走下面 else 散场。
			var relay = target.get_state(&"peer", null)
			q = d["attacker"].link_quality_to(relay.assembly) \
					if is_instance_valid(relay) and is_instance_valid(relay.assembly) \
					else 0.0
		else:
			_zero(d)
			return false
		if IntrusionRules.is_broken(d["channel"], q):
			_zero(d)
			return false

	# 在场窗口：连打刷新（`tap`），不出力就耗尽
	d["window"] = maxf(0.0, float(d.get("window", 0.0)) - delta)
	# 结算先于回拽（0.0.6 的同一帧口径：冲量+回拽合起来再看输赢）——
	# 连打把条子顶到顶的当帧必须结算，不能让守方回拽先把它拽回 0.997。
	if float(d["progress"]) >= 1.0:
		_finish(d, defender, target)
		return false
	# 守方反推满（0.0.6 D12 `_duel_win` 守方分支）：目标获 k 秒子树锁 + 关系断开
	if float(d["progress"]) <= -1.0:
		grant_lock(target, defender.control_core())
		_zero(d)
		return false
	# 静默散场（0.0.6：progress≈0 且窗口耗尽，只对攻方自己开的场）：
	# 场散掉、**关系留着**、不罚锁——下次右键选中还能直接再开。
	if absf(float(d["progress"])) <= 0.0001 and float(d.get("window", 0.0)) <= 0.0 \
			and _is_player_attack(d):
		return false
	# 守方被动回拽：条子只被"出力"推动，挂机自己往回漂（叶软根难）
	var res: Dictionary = IntrusionRules.step(float(d["progress"]), delta,
		IntrusionRules.pull(_subtree_size(target), defender.hacker_power(),
			float(target.hp_ratio()), bool(d["defending"])))
	d["progress"] = float(res["progress"])
	return true


## 这一场是不是玩家自己发起的进攻（0.0.6 `Duel.is_attack`）：
## 静默散场只给攻方玩家——守场停在这里只会被守方回拽顶向 −1，交给罚锁结算。
func _is_player_attack(d) -> bool:
	if host == null or not is_instance_valid(host):
		return false
	return is_instance_valid(host.player_assembly) and d["attacker"] == host.player_assembly


## 被夺块的下游子树规模（0.0.6 `_subtree_size`）：叶 = 1，根 = 整棵。
## D3 叶软根难——夺一片叶子容易，动摇整棵树难。
func _subtree_size(m) -> int:
	if m == null or not is_instance_valid(m):
		return 1
	var n := 1
	var host = m.assembly
	if host == null or not is_instance_valid(host):
		return n
	for x in host.modules:
		if x != m and is_instance_valid(x) and x.connected_by == m:
			n += _subtree_size(x)
	return n


## 读条满了：按 0.0.6 D4 落归属——非核心模块改挂攻方锚点（整棵子树一并换根），
## 核心才走 `lifecycle.disable_core`（攻根，不掉血、不摧毁）。
## 两种情况都**保留入侵关系**：链路是夺取边的物理依据，关系一断已夺模块就会回原主；
## 让它靠 `_tick_intrusion` 在超距 / 端点损坏 / 主动撤销时才失效。
func _finish(d, defender, target) -> void:
	d["done"] = true
	if target.def.is_core:
		if defender.lifecycle != null:
			defender.lifecycle.disable_core(defender, target)
	else:
		var anchor = _capture_anchor(d["attacker"])
		if anchor != null:
			target.connected_by = anchor
			defender.bake(defender.modules)
	# D2′ Scope：按新的 owner_root 重算全 frontier（攻方已夺子树的物理邻接 + 跳板 peer）。
	if self.host != null and is_instance_valid(self.host) \
			and is_instance_valid(self.host.player_assembly):
		self.host.player_assembly.capture_scope = \
			self.host.player_assembly.capture_frontier()


## 夺取归属转移要挂到的「攻方锚点」（0.0.6 `_capture_anchor`）：
## 强制对接捕获锚点 > 活黑客模块 > 任一活无线模块 > 控制核心。
func _capture_anchor(attacker):
	if is_instance_valid(attacker.capture_anchor):
		return attacker.capture_anchor
	var hack = _hacker_module(attacker)
	if hack != null:
		return hack
	var wl = attacker.wireless_module()
	if wl != null:
		return wl
	return attacker.control_core()


func _hacker_module(attacker):
	for e in attacker.abilities:
		if e["ability"] is Abilities.Hacker \
				and e["module"].is_active() and attacker.owns_module(e["module"]):
			return e["module"]
	return null


## 条子清零 + 拆关系（真散场）。
func _zero(d) -> void:
	d["progress"] = 0.0
	_drop_relation(d)


func _drop(d) -> void:
	_drop_relation(d)
	duels.erase(d)


## 只清入侵关系，不动 `duels`（`tick` 的循环里还要用 d）。
func _drop_relation(d) -> void:
	var target = d["target"]
	if target == null or not is_instance_valid(target):
		return
	var host = target.assembly
	if host == null or not is_instance_valid(host):
		return
	host.drop_intrusion(d["attacker"], target)


## 我在出力的场数：攻 + 守都算（0.0.6 阶段 53 的 `n`）。
## 停手的守场退出分母、算力让给别的场；连续推进与 K 连打共用这一份口径。
func _active_count(by) -> int:
	var n := 0
	for x in duels:
		var tgt = x["target"]
		var target_host = tgt.assembly if tgt != null and is_instance_valid(tgt) else null
		if x["attacker"] == by or (target_host == by and bool(x["defending"])):
			n += 1
	return maxi(n, 1)


## 攻方摊给这条的份额：一台车同时打几块就摊几份。
## 不摊的话多开一路等于凭空多一份算力（阶段 41 的均摊）。
func _share(d) -> float:
	return 1.0 / float(_active_count(d["attacker"]))


## 把份额写回被攻方的入侵关系上：拓扑那边（父边 / 导电边）读的是那一份。
func _sync_shares(attacker) -> void:
	for d in duels:
		if d["attacker"] != attacker:
			continue
		var share := _share(d)
		var target = d["target"]
		if target == null or not is_instance_valid(target):
			continue
		var host = target.assembly
		if host == null or not is_instance_valid(host):
			continue
		for e in host.intrusions:
			if e["by"] == attacker and e["target"] == target:
				e["share"] = share
