class_name Controller
extends RefCounted

## 控制器：只读玩家槽位，不引用核心。一个控制器可驱动多个装配体（混控时
## 参考朝向取控制器所在模块，见 AssemblyBody.get_reference_module）。

var slot := -1
var players: Players
var source: InputSource
var assemblies: Array = []

## 电子战上行延迟（DESIGN §28.4）：只作用于 `remote_controlled` 的端——
## 本车本地驾驶（默认）原样透传，手感零变化。
## 回放窗口按 60Hz 一秒留量；延迟按帧数向下取整（够粗，但不抖动）。
const HIST_MAX := 60
var _hist: Array = []


func tick(delta: float) -> void:
	if players == null or slot < 0 or source == null:
		return
	var now := source.poll(delta)
	players.set_frame(slot, now)
	_hist.append(now)
	if _hist.size() > HIST_MAX:
		_hist.pop_front()
	for a in assemblies:
		if is_instance_valid(a):
			a.input_frame = _delay_input(a, now, delta)
			# 核心与槽位的绑定在这里补：任何被控制器驱动的装配体，它的核心都属于这个槽位。
			# 一块模块的默认输入沿逻辑树找到自己的写入者核心，再取这颗核心的槽位帧。
			# 控制器没登记 `controller_module` 的车（很多 AI 车只摆了核心）也要绑上，
			# 否则它们的默认输入会被判成"没有槽位"而整台不动。
			var core = a.controller_module if a.controller_module != null else a.control_core()
			players.bind_core(core, slot)


## 按被控端的 `uplink_latency` 回放历史帧。
##
## 只换**驾驶**三轴（油门/转向/平移/手刹）；`fire` 与 `mouse_world` 取当前帧——
## 武器不读延迟（DESIGN §28.4），否则"信号差就打不出炮"是另一套玩法。
## `latency < 0`（断链）→ 空驾驶帧；`latency == 0` 或本地端 → 原样返回。
func _delay_input(a, now: InputFrame, delta: float) -> InputFrame:
	if not a.remote_controlled:
		return now
	var lat: float = a.uplink_latency
	if lat == 0.0:
		return now
	if lat < 0.0:
		return _with_now_weapons(InputFrame.new(), now)
	var frames := int(round(lat / maxf(delta * 1000.0, 0.001)))
	if frames <= 0:
		return now
	var idx := _hist.size() - 1 - frames
	var src: InputFrame = _hist[maxi(idx, 0)]
	return _with_now_weapons(src, now)


## 驾驶三轴取 `drive`，武器与瞄准取 `now`（当前帧）。
func _with_now_weapons(drive: InputFrame, now: InputFrame) -> InputFrame:
	var f := InputFrame.new()
	f.throttle = drive.throttle
	f.steer = drive.steer
	f.strafe = drive.strafe
	f.handbrake = drive.handbrake
	f.fire = now.fire
	f.mouse_world = now.mouse_world
	return f
