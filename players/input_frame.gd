class_name InputFrame
extends RefCounted

## 纯数据：人、AI、网络、回放共用同一入口。

var throttle := 0.0
var steer := 0.0
var strafe := 0.0
var fire := false
## 手刹：按住时强制进入漂移（前提是尚未回到稳定状态）
var handbrake := false


func is_idle() -> bool:
	return (
		absf(throttle) < 0.001
		and absf(steer) < 0.001
		and absf(strafe) < 0.001
		and not fire
		and not handbrake
	)
