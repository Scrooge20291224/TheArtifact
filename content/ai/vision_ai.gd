extends "res://components/input_source.gd"

## 敌人的"战场感知"驾驶 AI（DESIGN §19）。
##
## 关键约束：**它和玩家读同一套感知接口**（`systems/perception.gd`），
## 也就是同一份"射线 × 墙线段"的可见多边形。区别只有一处——
## 玩家那份多边形被画成黑幕，敌人这份只进决策，不画。
## 因此结构上不存在"AI 偷看墙后"：它能看见的东西，玩家在那个位置也看得见。
##
## 感知产出（每个重算周期刷新一次）：
##   `sight_poly`     —— 自己这一帧的可见多边形
##   `seen_nature`    —— 看得见的 Nature 轮廓块（世界坐标，逐块顶点）
##   `seen_artifacts` —— 看得见的其它装配体轮廓块（逐模块求交）
## 决策只用 `sees_target`：看见就靠近，进 `stop_distance` 就收油，看不见就原地停。

const PerceptionScript = preload("res://systems/perception.gd")

## 自己开的这台车
var self_assembly = null
## 要追的目标（通常是玩家装配体）
var target = null
## 需要感知的其它装配体清单（除自己以外）。空 = 只认 `target`。
var watchers: Array = []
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

var perception = null
var sight_poly := PackedVector2Array()
var sees_target := false
var last_dist := 0.0
var seen_nature: Array = []
var seen_artifacts: Array = []
var _timer := 0.0


## 接上墙表与目标。`rects` 传 `game.nature_rects()`（世界坐标矩形）。
func setup(body, tgt, rects: Array) -> void:
	self_assembly = body
	target = tgt
	nature_rects = rects
	if watchers.is_empty():
		watchers = [tgt]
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
	var eye: Vector2 = self_assembly.global_transform * self_assembly.center_of_mass
	var facing: Vector2 = self_assembly.get_control_forward()
	sight_poly = perception.polygon(eye, radius, facing, back_ratio, curve)
	# Nature：按块求交，拿到的是"看得见的那半截墙"的顶点，而不是矩形中心过没过判定
	seen_nature.clear()
	for r in nature_rects:
		var parts: Array = perception.visible_parts(sight_poly, _rect_outline(r))
		if not parts.is_empty():
			seen_nature.append_array(parts)
	# Artifact：逐模块轮廓求交。只露出一个角的车也算看见。
	seen_artifacts.clear()
	sees_target = false
	for a in watchers:
		if not is_instance_valid(a) or a == self_assembly:
			continue
		var visible_any := false
		for outline in _assembly_outlines(a):
			var parts: Array = perception.visible_parts(sight_poly, outline)
			if parts.is_empty():
				continue
			seen_artifacts.append_array(parts)
			visible_any = true
		if visible_any and a == target:
			sees_target = true


func _rect_outline(r: Rect2) -> PackedVector2Array:
	return PackedVector2Array([
		r.position,
		Vector2(r.end.x, r.position.y),
		r.end,
		Vector2(r.position.x, r.end.y),
	])


## 一台装配体所有模块的世界轮廓（逐个模块的本地多边形变换到世界）
func _assembly_outlines(a) -> Array:
	var out: Array = []
	for m in a.modules:
		var xf: Transform2D = a.global_transform * m.local_xform
		var poly := PackedVector2Array()
		for q in m.def.polygon:
			poly.append(xf * q)
		out.append(poly)
	return out
