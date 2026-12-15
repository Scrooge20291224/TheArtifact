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

## 自己开的这台车
var self_assembly = null
## 要追的目标（通常是玩家装配体）
var target = null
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


## 接上墙表与目标。`rects` 传 `game.nature_rects()`（世界坐标矩形）。
func setup(body, tgt, rects: Array) -> void:
	self_assembly = body
	target = tgt
	nature_rects = rects
	perception = PerceptionScript.new()
	var segs: Array = []
	for r in rects:
		segs.append_array(PerceptionScript.rect_segments(r))
	perception.set_segments(segs)


func poll(delta: float) -> InputFrame:
	var f := InputFrame.new()
	if not is_instance_valid(self_assembly) or not is_instance_valid(target):
		return f
	_timer -= delta
	if _timer <= 0.0:
		_timer = recheck
		_perceive()
	var to_target: Vector2 = target.global_position - self_assembly.global_position
	last_dist = to_target.length()
	# 看不见就不动：没有巡逻、没有记忆追踪——这个场景要验的就是这条边界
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
	if is_instance_valid(target):
		los_to = target.global_transform * target.center_of_mass
		los_clear = not perception.line_blocked(eye_now, los_to)
		sees_target = perception.sees_point(eye_now, facing, los_to, radius, back_ratio, curve)
	else:
		los_to = eye_now
		los_clear = false
		sees_target = false
	# 炮塔跟随同一条"看见/看不见"的开关：车头看到哪，炮塔才允许打哪。
	for t in turrets:
		if t != null:
			t.target = target if sees_target else null
