extends Node2D

## 【测试工装 · 不属于引擎】电子战控制延迟（TESTPLAN 阶段 57-C）。
##
## 验 `Controller._delay_input()` 的四条口径（DESIGN §28.4）：
##   C1 本地端（未遥控）：链路有延迟也**透传**——玩家自己车零滞后；
##   C2 遥控端 + 延迟 0：透传；
##   C3 遥控端 + 125 ms：驾驶三轴回放 8 帧前（60 Hz）；
##   C4 断链（−1）：驾驶输入清零（车不响应），不是"慢慢响应"；
##   C5 武器解耦：`fire` 与 `mouse_world` 永远取当前帧。
##
## 不摆场：直接喂历史帧，纯逻辑。
## 用法：godot --headless --path . res://tools/tests/signal_delay_unit.tscn

const ControllerScript = preload("res://engine/sim/input/controller.gd")

const DT := 1.0 / 60.0

var _pass := 0
var _fail := 0


## 被控端替身：只需要控制器会读的两个字段
class FakeBody:
	var remote_controlled := false
	var uplink_latency := 0.0


func _ready() -> void:
	_t_local()
	_t_remote_zero()
	_t_remote_delayed()
	_t_broken()
	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


## C1 本地端透传
func _t_local() -> void:
	var c = ControllerScript.new()
	var a := FakeBody.new()
	a.remote_controlled = false
	a.uplink_latency = 125.0
	var now := _frame(0.9, true)
	var out = c._delay_input(a, now, DT)
	_check(is_same(out, now), "C1 本地驾驶：链路有 125 ms 也透传（玩家自己车零滞后）")


## C2 遥控零延迟透传
func _t_remote_zero() -> void:
	var c = ControllerScript.new()
	var a := FakeBody.new()
	a.remote_controlled = true
	a.uplink_latency = 0.0
	var now := _frame(0.9, true)
	_check(is_same(c._delay_input(a, now, DT), now), "C2 遥控端 0 ms：透传")


## C3 遥控 125 ms 回放历史
func _t_remote_delayed() -> void:
	var c = ControllerScript.new()
	for i in 20:
		c._hist.append(_frame(float(i) / 100.0, false))
	var a := FakeBody.new()
	a.remote_controlled = true
	a.uplink_latency = 125.0
	var now := _frame(0.99, true)
	var out = c._delay_input(a, now, DT)
	# 125 / 16.667 = 7.4999 → round = 7；idx = 20 - 1 - 7 = 12 → throttle 0.12
	_check(absf(out.throttle - 0.12) < 0.001,
		"C3 125 ms = 7 帧前（throttle 应为 0.12，实测 %.3f）" % out.throttle)
	_check(out.fire, "C5 开火取当前帧：延迟期间仍能立刻开火")
	_check(out.mouse_world == now.mouse_world, "C5 瞄准取当前帧（不跟驾驶一起延迟）")
	# 延迟越大 → 回放越早
	a.uplink_latency = 250.0
	var out2 = c._delay_input(a, now, DT)
	_check(out2.throttle < out.throttle,
		"C3 250 ms 比 125 ms 回放更早（%.3f < %.3f）" % [out2.throttle, out.throttle])
	# 历史不够长时取最早一帧，不越界
	a.uplink_latency = 5000.0
	var out3 = c._delay_input(a, now, DT)
	_check(out3.throttle == 0.0, "C3 延迟超过历史长度：取最早一帧（不越界）")


## C4 断链：驾驶清零、武器即时
func _t_broken() -> void:
	var c = ControllerScript.new()
	c._hist.append(_frame(0.8, false))
	var a := FakeBody.new()
	a.remote_controlled = true
	a.uplink_latency = -1.0
	var now := _frame(0.9, true)
	var out = c._delay_input(a, now, DT)
	_check(out.throttle == 0.0 and out.steer == 0.0 and out.strafe == 0.0,
		"C4 断链：驾驶输入清零（车不响应）")
	_check(out.fire, "C4 断链：武器仍取当前帧")


func _frame(throttle: float, fire: bool) -> InputFrame:
	var f := InputFrame.new()
	f.throttle = throttle
	f.fire = fire
	f.mouse_world = Vector2(120.0, 40.0)
	return f


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
