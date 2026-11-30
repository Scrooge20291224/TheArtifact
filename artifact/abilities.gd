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
