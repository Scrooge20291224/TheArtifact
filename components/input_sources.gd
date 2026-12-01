class_name InputSources
extends RefCounted

## 内置输入来源。

## 人类：W/S 前进后退，A/D 转向，Q/E 横移，左键开火，空格手刹。
class Human extends InputSource:
	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		f.throttle = Input.get_axis("down", "up")
		f.steer = Input.get_axis("left", "right")
		f.strafe = Input.get_axis("strafe_left", "strafe_right")
		f.fire = Input.is_action_pressed("shoot")
		f.handbrake = Input.is_key_pressed(KEY_SPACE)
		return f


## 步行机甲：WASD 全是移动键（W/S 前后、A/D 侧向平移），Q/E 才是转向。
## 与坦克的差别只在按键翻译——坦克是 A/D 转向、Q/E 横移。
## 转向照旧走差速混控，所以仍是平滑匀速；脉冲只加在平移通道上（由 Gait 能力负责）。
class HumanMech extends InputSource:
	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		f.throttle = Input.get_axis("down", "up")
		f.strafe = Input.get_axis("left", "right")
		f.steer = Input.get_axis("strafe_left", "strafe_right")
		f.fire = Input.is_action_pressed("shoot")
		f.handbrake = Input.is_key_pressed(KEY_SPACE)
		return f


## 原地打转：只给转向、不给油门。左右两端反向喷口的差动会形成力偶，
## 净力为零，所以整块只转不平移。用于多模块靶子。
class Spin extends InputSource:
	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		f.steer = 1.0
		return f

## 逃跑 AI：把"背离目标"折算成朝向误差，再交给差速混控。
## 未对齐时纯转向（throttle = 0），靠左右舷一正一反原地掉头；
## 对齐后才给满油门冲。不要用"未对齐时给一点油门"，
## 因为那点推力可能还不够克服抓地力，会卡在原地。
class Flee extends InputSource:
	var self_assembly = null
	var target = null
	var steer_gain := 1.6
	var align_tolerance := 0.8

	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		if not is_instance_valid(self_assembly) or not is_instance_valid(target):
			return f
		var to_target: Vector2 = target.global_position - self_assembly.global_position
		var dist := to_target.length()
		if dist < 0.001:
			return f
		var away := -to_target / dist
		var facing: Vector2 = self_assembly.get_control_forward()
		var err := angle_difference(facing.angle(), away.angle())
		f.steer = clampf(err * steer_gain, -1.0, 1.0)
		f.throttle = 1.0 if absf(err) < align_tolerance else 0.0
		return f
