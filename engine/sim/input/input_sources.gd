class_name InputSources
extends RefCounted

## 内置输入来源。

## 左键开火按下状态：由 game.gd 的 _unhandled_input 维护。
## 界面吃掉的点击不会传到那里，所以"点 UI 走火"在源头就被挡掉。
static var mouse_fire_held := false

## 瞄准点注入（2026-12-22）：headless 探针 / 测试 / 无鼠标环境用。
## view 层每帧会把 `get_global_mouse_position()` 写进 player.mouse_world，
## 把测试注入的瞄准点覆盖掉——榴弹炮读这个点解仰角，被覆盖成"炮管后方
## 的死鼠标"就会静默拒射。有注入时 view 层优先用它（与 MouseAim.aim_override
## 同一哲学）；INF = 没有注入，照常读真实鼠标。
static var mouse_world_override := Vector2.INF


## 鼠标是否停在 UI 上（右下角信号面板等）。点界面不该走火：
## 开火是"按住持续"的，只靠 _unhandled_input 拦不住，必须在轮询这一层判掉。
static func ui_hovered() -> bool:
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return false
	var root: Window = (loop as SceneTree).root
	# 普通控件（面板、按钮）
	if root.gui_get_hovered_control() != null:
		return true
	# 下拉菜单是独立的弹出窗口，不在主视口里，得按屏幕坐标判一次
	var mp := DisplayServer.mouse_get_position()
	for w in root.get_children():
		if w is Window and (w as Window).visible:
			if Rect2i((w as Window).position, (w as Window).size).has_point(mp):
				return true
	return false


## 人类：W/S 前进后退，A/D 转向，Q/E 横移，左键开火，空格手刹。
class Human extends InputSource:
	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		f.throttle = Input.get_axis("down", "up")
		f.steer = Input.get_axis("left", "right")
		f.strafe = Input.get_axis("strafe_left", "strafe_right")
		f.fire = InputSources.mouse_fire_held and not InputSources.ui_hovered()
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
		f.fire = InputSources.mouse_fire_held and not InputSources.ui_hovered()
		f.handbrake = Input.is_key_pressed(KEY_SPACE)
		return f


## 远端玩家（NETPLAY L2）：这一帧是从链路上收到的，本机不产生任何输入。
## 它**不猜、不外推**：链路上还没收到就交空帧（= 松开一切）。
## 延迟补偿是上层的事（L4 插值 / 将来可选预测），输入源这一层必须保持笨——
## 一旦这里开始"猜玩家想干什么"，服务器得到的就不再是玩家真正按下的东西了。
class Network extends InputSource:
	## `net/input_inbox.gd` 的实例（鸭子类型：只要有 latest(slot) 即可）
	var inbox = null
	var slot := -1
	## 这台车：收到带瞄准点的帧就写进 `mouse_world`（转向/炮口都读它）。
	## 不写的话，服务端会用**自己**的鼠标给它瞄准——客户端就会看到
	## "车对着服务端那边的坐标转"。
	var body = null

	func poll(_delta: float) -> InputFrame:
		if inbox == null:
			return InputFrame.new()
		# 带上当前时刻：链路断了以后不能拿"最后一帧满油门"一直开下去
		var f: InputFrame = inbox.latest(slot, Time.get_ticks_msec())
		if is_instance_valid(body) and f.has_aim():
			body.mouse_world = f.mouse_world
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
