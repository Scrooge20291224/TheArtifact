class_name InputFrame
extends RefCounted

## 纯数据：人、AI、网络、回放共用同一入口。

var throttle := 0.0
var steer := 0.0
var strafe := 0.0
var fire := false
## 手刹：按住时强制进入漂移（前提是尚未回到稳定状态）
var handbrake := false
## 瞄准点（世界坐标）。它是**输入**，不是本机鼠标：联机时由客户端算好发上来，
## 服务端把它写进那台车的 `mouse_world`，转向与炮口就对准玩家自己的鼠标。
## INF = 没有瞄准点（这个输入源不提供鼠标）。
var mouse_world := Vector2.INF


func has_aim() -> bool:
	return mouse_world.is_finite()


func is_idle() -> bool:
	return (
		absf(throttle) < 0.001
		and absf(steer) < 0.001
		and absf(strafe) < 0.001
		and not fire
		and not handbrake
	)
