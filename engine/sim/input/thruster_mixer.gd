class_name ThrusterMixer
extends RefCounted

## 混控：a 前进轴，b 转向轴。输出带符号的每舷油门。
## 左舷 = clamp(a + b, -1, 1)，右舷 = clamp(a - b, -1, 1)
## 钳位是"同时按是前进、只按一个是转向"的关键。
## 符号含义：> 0 驱动该舷主推，< 0 驱动该舷反推——倒车靠这个符号，不能钳到 [0, 1]。

static func mix(throttle: float, steer: float) -> Vector2:
	return Vector2(
		clampf(throttle + steer, -1.0, 1.0),
		clampf(throttle - steer, -1.0, 1.0)
	)
