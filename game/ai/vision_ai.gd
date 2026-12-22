extends "res://engine/sim/input/input_source.gd"

## 敌人的"战场感知"驾驶 AI（DESIGN §19 / §20）。
##
## **2026-12-10 改**：NPC 不再计算可见多边形，改成**一次单射线**：
##   距离 + 方向衰减 → 从自己眼睛到目标拉一条线 → 被墙挡住就看不见。
## 多边形那套算法原样冻结在 `systems/perception.gd` 里，留给**联机时的真人玩家**
## （玩家与玩家之间需要"互相躲藏"的同等视野）。单机 NPC 用这条廉价路径。
##
## 世界对 NPC 是**半透明明**的：Artifact 自带能力、场上物件、地形全局表都可以直接读
## （所以它能规划掩体、选择目标）；**唯独"玩家此刻在哪"必须靠这一条视线获得**。
## 这条边界就是"不作弊"：全局数据可以有，对手的实时位置不能凭空知道。
##
## 决策只用 `sees_target`：看见就靠近，进 `stop_distance` 就收油，看不见就原地停。

const PerceptionScript = preload("res://engine/sim/rules/perception.gd")
const TerrainRulesScript = preload("res://engine/sim/rules/terrain_rules.gd")

## 自己开的这台车
var self_assembly = null
## 当前追的目标：每帧按 **IFF** 现选（不再是"玩家装配体"这个固定值）。
## 判据只有一条——对方身上有逻辑链路根是活核、且与我敌对的模块（`AssemblyBody.is_hostile_to`）。
var target = null
## 我方 IFF：从自己的链路根现算（无核无人机由遥控端决定）。
var mine := Types.Faction.NEUTRAL
## 场上 Nature 阻挡块的世界矩形。墙是静态的，开局灌一次就够。
var nature_rects: Array = []

## 视野参数：**与玩家取同一组值**，否则"谁能看见谁"就不可比了。
var radius := 1500.0
var back_ratio := 0.2
var curve := 1.5
## 停在这个距离上不再靠近（进圈后靠阻力滑停，不倒车往回退）
var stop_distance := 300.0
## 刹车带：`stop_distance` 到 `stop_distance + brake_band` 之间按比例收油
var brake_band := 180.0
var steer_gain := 1.6
## 朝向误差小于这个值才给油门：斜着推只会把车开歪，绕大圈追不上
var align_tolerance := 0.6
## 感知重算周期（秒）。决策不需要每帧投 1500 半径的射线，12.5 Hz 足够。
var recheck := 0.08
## 会不会开火。默认关（阶段 56 只验"看见才靠近"）；
## 战斗关的追兵打开它——**朝向即炮向**：武器本来就沿自己模块的正前方打，
## 所以不需要给 AI 喂瞄准点，对准 + 扣扳机，命中是几何问题（DESIGN §19.4）。
var can_fire := false
## 射程：超过这个距离不扣扳机（不追求弹道提前量，打不中就打不中）
var weapon_range := 620.0
## 扣扳机允许的朝向误差（度），比 `align_tolerance` 更紧
var fire_align_deg := 7.0

## 炮塔（TurretAI 能力引用）。车体与炮口解耦：
## 车头只负责"往哪开"，视野仍由车体正前方决定；炮塔可以单独转过来瞄准。
## 看见目标时把 target 喂给它们，看不见就清空——没有记忆追踪。
## 炮塔自己管转速、射界、冷却与开火，AI 只做一件事：告诉它"现在能看见谁"。
var turrets: Array = []


## 挂一门炮塔（传 `TurretAI` 能力本身，不是模块）。
func add_turret(t) -> void:
	if t != null:
		turrets.append(t)

var perception = null
var sees_target := false
var last_dist := 0.0
## 视线调试数据（F9 用）：眼睛位置、瞄准点、这条线通不通。
var eye_now := Vector2.ZERO
var los_to := Vector2.ZERO
var los_clear := false
var _timer := 0.0


## 接上墙表。`rects` 传 `game.nature_rects()`（世界坐标矩形）。
## `_tgt` 保留只为不改调用点：目标**不再由外部指定**，每帧按 IFF 从场上现选
## （用户 2026-12-19：NPC 不是"看到玩家就打"，而是看到**敌对 IFF**的装配体才打）。
func setup(body, _tgt, rects: Array) -> void:
	self_assembly = body
	nature_rects = rects
	perception = PerceptionScript.new()
	perception.nature = body.nature  # 地形高度 LOS（批 C，DESIGN §835）
	var segs: Array = []
	for r in rects:
		segs.append_array(PerceptionScript.rect_segments(r))
	perception.set_segments(segs)


func poll(delta: float) -> InputFrame:
	var f := InputFrame.new()
	if not is_instance_valid(self_assembly):
		return f
	_timer -= delta
	if _timer <= 0.0:
		_timer = recheck
		_perceive()
	# 看不见就不动：没有巡逻、没有记忆追踪——这个场景要验的就是这条边界
	if not is_instance_valid(target):
		return f
	var to_target: Vector2 = target.global_position - self_assembly.global_position
	last_dist = to_target.length()
	if not sees_target or last_dist < 0.001:
		return f
	var err := angle_difference(self_assembly.get_control_forward().angle(), to_target.angle())
	f.steer = clampf(err * steer_gain, -1.0, 1.0)
	if can_fire:
		# 朝向即炮向：只在对准且射程内扣扳机
		f.fire = last_dist <= weapon_range and absf(err) <= deg_to_rad(fire_align_deg)
	if absf(err) > align_tolerance:
		return f
	# 死区：站住之后不要再给反向推力去微调，否则看起来在原地抖
	var gap := last_dist - stop_distance
	if absf(gap) < 40.0:
		return f
	# 负油门 = 反向推进器，当刹车用；越靠近目标给得越少
	f.throttle = clampf(gap / brake_band, -1.0, 1.0)
	return f


func _perceive() -> void:
	eye_now = self_assembly.global_transform * self_assembly.center_of_mass
	var facing: Vector2 = self_assembly.get_control_forward()
	mine = self_assembly.own_iff()
	# 目标 = 视野内**最近的敌对装配体**。玩家身份不再特殊：谁身上有敌对 IFF 的核心根就追谁，
	# 中立 / 无核无人机 / 残骸一律不进候选（`is_hostile_to` 已经把这些都排除）。
	var best = null
	var best_d := INF
	# 载具身高（z 轴，2026-12-21）：视线从自己驾驶舱出发，看目标是看对方车顶——
	# 悬浮/机甲车顶高出遮挡面时即使车心在阴影里也暴露（与玩家黑幕同一语义）。
	var eye_self: float = TerrainRulesScript.chassis_eye(self_assembly.chassis)
	for other in AssemblyBody._all_bodies.duplicate():
		if other == self_assembly or not is_instance_valid(other) or other.is_ballistic:
			continue
		if not other.controlled or not other.is_hostile_to(mine):
			continue
		var p: Vector2 = other.global_transform * other.center_of_mass
		var d: float = eye_now.distance_to(p)
		if d >= best_d or d > radius:
			continue
		if not perception.sees_point(eye_now, facing, p, radius, back_ratio, curve,
				eye_self, TerrainRulesScript.chassis_eye(other.chassis)):
			continue
		best = other
		best_d = d
	target = best
	if best == null:
		los_to = eye_now
		los_clear = false
		sees_target = false
	else:
		los_to = best.global_transform * best.center_of_mass
		los_clear = not perception.line_blocked(eye_now, los_to)
		sees_target = true
	# 炮塔跟随同一条"看见/看不见"的开关：车头看到哪，炮塔才允许打哪。
	for t in turrets:
		if t != null:
			t.target = target if sees_target else null
