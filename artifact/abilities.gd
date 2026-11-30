class_name Abilities
extends RefCounted

## 具体能力实现。都只依赖传进来的 body 与 module，自身不持有外部引用，
## 所以模块被解除、重新对接、跨烘焙都不会让能力失效。


## 推进器也是一种能力：把模块自带的推进器规格登记给装配体。
## 装配体统一收集后再做混控与施力，这样"能推"和"能放技能"走同一套通道。
class Thruster extends ModuleAbility:
	var specs: Array = []

	func collect_thrusters(_body, _module) -> Array:
		return specs


## 助推：按 R 沿车头方向给整车一个冲量。
class Boost extends ModuleAbility:
	var impulse := 1400.0
	var cooldown := 2.0
	var _cd_left := 0.0

	func tick(_body, _module, delta: float) -> void:
		_cd_left = maxf(0.0, _cd_left - delta)

	func trigger(body, _module, key: int) -> bool:
		if key != KEY_R or _cd_left > 0.0:
			return false
		# 过质心的中心冲量：只改线速度，不额外制造力矩
		body.apply_central_impulse(body.get_control_forward() * impulse)
		_cd_left = cooldown
		return true

	func ready_ratio() -> float:
		if cooldown <= 0.0:
			return 1.0
		return 1.0 - _cd_left / cooldown


## 强制悬浮：按 T 切换。开启期间整车抓地力按乘数下降，关掉即恢复。
class Hover extends ModuleAbility:
	var multiplier := 0.3
	var active := false

	func trigger(_body, _module, key: int) -> bool:
		if key != KEY_T:
			return false
		active = not active
		return true

	func grip_multiplier(_body, _module) -> float:
		return multiplier if active else 1.0


## 手刹漂移：按住空格强制进入漂移，松开回到正常的双阈值判定。
## 只有在"尚未满足恢复条件"时按才有效——已经稳住的车按手刹不该原地甩尾。
## 这个能力挂在轮式底盘模块上，悬浮/坦克底盘没有它就按不出手刹。
class Handbrake extends ModuleAbility:
	func tick(body, _module, _delta: float) -> void:
		var f = body.input_frame
		var held: bool = f != null and f.handbrake
		body.force_drift = held and not body.drift_can_recover()


## 碾压：只有带这个能力的模块（履带之类）才有。
## 当"本模块的边缘"压住外部 Artifact，且整车速度方向正指向被压住的那一个，
## 就按间隔持续对它造成伤害。
## 与撞击伤害是两回事：碾压是**单方面**的，攻击方不承担任何伤害，也没有反作用力。
class Crush extends ModuleAbility:
	## 碾压威力：结算时按对方装甲折扣，与子弹同一口径
	var power := 10.0
	## 结算间隔：不是每帧掉血，避免一接触就秒杀，也方便读数值
	var interval := 0.15
	## 速度下限：停着或原地转不算碾
	var min_speed := 30.0
	## 速度方向与"指向目标"的点乘阈值，必须是往对方身上开
	var aim_dot := 0.3

	func _init(p_power := 10.0, p_interval := 0.15) -> void:
		power = p_power
		interval = p_interval

	func tick(body, module, delta: float) -> void:
		if body.lifecycle == null:
			return
		for c in body.crush_targets(module):
			var other = c["other"]
			var target = c["other_module"]
			if not is_instance_valid(other) or target == null:
				continue
			# 目标模块可能已解除对接：伤害跟着模块走，不跟着当初那块刚体走
			var target_asm = target.assembly
			if not is_instance_valid(target_asm):
				continue
			# 直行才有碾压，侧蹭、被顶着倒退都不算
			if not body.is_crushing(other, module, min_speed, aim_dot):
				continue
			var key: String = body.crush_key(other, module)
			var left: float = float(body.crush_cooldown.get(key, 0.0)) - delta
			if left > 0.0:
				body.crush_cooldown[key] = left
				continue
			body.crush_cooldown[key] = interval
			var effective: float = maxf(1.0, power - target.def.armor)
			body.lifecycle.damage(target_asm, target, effective)
