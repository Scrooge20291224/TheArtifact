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
## 被打断链路只清关系、不动进度；读条满了才动模块状态。
##
## 干扰口径（57-D1..D4）全在 `intrusion_rules.gd`，本文件只负责接线：
##   - 无线场：每帧现算攻方到目标的链路质量，断链 → 归零散场（干扰机 = 断路器）；
##   - 物理场（强制对接之后的捕获拔河）：不看质量，双方都不吃干扰；
##   - 守方回拽 = 基础回拽 + 守方活黑客模块的 power（吃不到干扰）。

const IntrusionRules = preload("res://engine/sim/rules/intrusion_rules.gd")

## D12 罚锁（0.0.6 `HACK_K_LOCK`）：守方守住 / 我进攻失败，目标连同子树锁 3 秒。
## 锁是**子树级**的：目标或任一祖先被锁就不可选（`is_locked` 沿 connected_by 上溯）。
const HACK_LOCK_SECONDS := 3.0

## 每场 = {target 模块, attacker 装配体, channel, progress, defending, taps, done}
## `defending` = 守方这一侧还在不在出力（右键停手 → false，只是不出力，条子和进度都留着）。
var duels: Array = []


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
	if theirs.get_state(&"peer", null) != null:
		return "目标的无线模块正被配对占用"
	var endpoint = attacker.wireless_module()
	if not host.wireless_in_range(endpoint, theirs):
		return "超出无线链路半径（%.0f px）" % maxf(endpoint.def.wireless_range, theirs.def.wireless_range)
	if not host.intrusion_live(attacker):
		return "入侵链路不成立（端点失效或超出量程）"
	return ""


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
## 攻方冲量 = TAP_GAIN × 算力 × 通道乘子 × 份额：一次按键同时推所有自己参与的场，
## 每场只拿到 1/n，"多目标更难"就落在这一个除法上（0.0.6 阶段 41）。
func tap(by, target_module) -> bool:
	var d := of_target(target_module)
	if d.is_empty():
		return false
	var attacking: bool = d["attacker"] == by
	# 守方停手的场：按 K 也不算（两边的冲量都不给）
	if not attacking and not bool(d["defending"]):
		return false
	var q := 1.0
	if attacking and d["channel"] == IntrusionRules.CHANNEL_WIRELESS:
		var host = target_module.assembly
		if host != null and is_instance_valid(host):
			q = d["attacker"].link_quality_to(host)
	var cap: float = by.hack_capacity() if attacking else 1.0
	var share: float = _share(d) if attacking else 1.0
	d["progress"] = IntrusionRules.tap(float(d["progress"]), d["channel"], q,
		1.0 if attacking else -1.0, cap, share)
	d["taps"] = int(d["taps"]) + 1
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
			target = body.controller_module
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


## 逐帧推进。断链 / 关系失效 / 打满都在这里收场，不需要谁记得来关。
func tick(delta: float) -> void:
	if duels.is_empty():
		return
	var keep: Array = []
	for d in duels:
		if _step(d, delta):
			keep.append(d)
	duels = keep


# ------------------------------------------------------------ 内部

## 推一场。返回 false = 这场结束（散场原因在这里全部消化掉）。
func _step(d, delta: float) -> bool:
	var target = d["target"]
	if target == null or not is_instance_valid(target):
		_drop_relation(d)
		return false
	var host = target.assembly
	if host == null or not is_instance_valid(host) or not is_instance_valid(d["attacker"]):
		_drop_relation(d)
		return false

	var q := 1.0
	if d["channel"] == IntrusionRules.CHANNEL_WIRELESS:
		# 关系断了（超距 / 端点失效 / 攻方黑客被打瘫）不是"慢"，是这场不存在了
		if not host.intrusion_live(d["attacker"]):
			_zero(d)
			return false
		q = d["attacker"].link_quality_to(host)
		if IntrusionRules.is_broken(d["channel"], q):
			_zero(d)
			return false

	var res: Dictionary = IntrusionRules.step(float(d["progress"]), delta, d["channel"], q,
		_share(d), IntrusionRules.BASE_RATE * d["attacker"].hack_capacity(),
		IntrusionRules.resistance(host.hacker_power(), bool(d["defending"])))
	d["progress"] = float(res["progress"])
	if bool(res["broken"]):
		_zero(d)
		return false
	if float(d["progress"]) >= 1.0:
		_finish(d, host, target)
		return false
	return true


## 读条满了：被夺的那一块被**制服**（DISABLED，不掉血、不摧毁），
## 走 lifecycle 的同一个出口，所以控制权/能力/染色全部自动跟着变。
## 归属转移（被夺模块挂到攻方锚点）留到后续批次，这里只做"条子打满"这一个结果。
func _finish(d, host, target) -> void:
	d["done"] = true
	if host.lifecycle != null:
		host.lifecycle.disable_core(host, target)
	_drop_relation(d)


## 归零 + 散场（链路断了）。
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


## 攻方摊给这条的份额：一台车同时打几块就摊几份。
## 不摊的话多开一路等于凭空多一份算力（阶段 41 的均摊）。
func _share(d) -> float:
	var n := 0
	for x in duels:
		if x["attacker"] == d["attacker"]:
			n += 1
	return 1.0 / float(maxi(n, 1))


## 把份额写回被攻方的入侵关系上：拓扑那边（父边 / 导电边）读的是那一份。
func _sync_shares(attacker) -> void:
	var n := 0
	for d in duels:
		if d["attacker"] == attacker:
			n += 1
	var share := 1.0 / float(maxi(n, 1))
	for d in duels:
		if d["attacker"] != attacker:
			continue
		var target = d["target"]
		if target == null or not is_instance_valid(target):
			continue
		var host = target.assembly
		if host == null or not is_instance_valid(host):
			continue
		for e in host.intrusions:
			if e["by"] == attacker and e["target"] == target:
				e["share"] = share
