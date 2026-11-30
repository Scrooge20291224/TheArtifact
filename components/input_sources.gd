class_name InputSources
extends RefCounted

## 内置输入来源。

## 人类：W/S 前进后退，A/D 转向，Q/E 横移，左键开火。
class Human extends InputSource:
	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		f.throttle = Input.get_axis("down", "up")
		f.steer = Input.get_axis("left", "right")
		f.strafe = Input.get_axis("strafe_left", "strafe_right")
		f.fire = Input.is_action_pressed("shoot")
		return f


## 逃跑 AI：把"背离目标"折算成朝向误差，再交给混控。
class Flee extends InputSource:
	var self_assembly = null
	var target = null
	var detect_range := 420.0
	var steer_gain := 1.6
	var align_tolerance := 0.8

	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		if not is_instance_valid(self_assembly) or not is_instance_valid(target):
			return f
		var to_target: Vector2 = target.global_position - self_assembly.global_position
		var dist := to_target.length()
		if dist > detect_range or dist < 0.001:
			return f
		var away := -to_target / dist
		var facing: Vector2 = self_assembly.get_control_forward()
		var err := angle_difference(facing.angle(), away.angle())
		f.steer = clampf(err * steer_gain, -1.0, 1.0)
		f.throttle = 1.0 if absf(err) < align_tolerance else 0.1
		return f
