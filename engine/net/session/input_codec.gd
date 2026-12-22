extends RefCounted

## 输入包编解码（NETPLAY L2）。协议单元就是 `InputFrame`：
## 人、AI、网络在引擎里本来就是同一种帧，所以线路上不需要"意图"这一层。
##
## 布局：定长 20 字节，小端
##   [0..1]   魔数 'A' 'T'   别的流量打进来直接丢，绝不当成输入
##   [2]      版本号         字段表一变就 +1，服务器据此拒收旧客户端
##   [3]      按键位         1=开火 2=手刹，其余 6 位留给以后（瞄准点 / 模式开关）
##   [4..7]   tick（u32）    服务器用它丢迟到包；现在不做预测，协议位先留好
##   [8..11]  throttle（f32）
##   [12..15] steer（f32）
##   [16..19] strafe（f32）
##
## 只放**输入**，不放按键：键位映射永远留在客户端，服务器从头到尾只见推力与转向。

const MAGIC_A := 65
const MAGIC_T := 84
## v2：加了瞄准点（8 字节）。字段表一变就 +1，服务器据此拒收旧客户端。
const VERSION := 2
const SIZE := 28
const BIT_FIRE := 1
const BIT_HANDBRAKE := 2
## 下面 8 字节的瞄准点是否有效（无鼠标环境 / AI 输入没有瞄准点）
const BIT_AIM := 4


static func encode(f: InputFrame, tick: int) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	sp.put_8(MAGIC_A)
	sp.put_8(MAGIC_T)
	sp.put_8(VERSION)
	var bits := 0
	if f.fire:
		bits |= BIT_FIRE
	if f.handbrake:
		bits |= BIT_HANDBRAKE
	if f.has_aim():
		bits |= BIT_AIM
	sp.put_8(bits)
	sp.put_u32(tick & 0xFFFFFFFF)
	sp.put_float(f.throttle)
	sp.put_float(f.steer)
	sp.put_float(f.strafe)
	# 瞄准点是世界坐标：两边是同一张图、同一套坐标，直接原样传
	sp.put_float(f.mouse_world.x)
	sp.put_float(f.mouse_world.y)
	return sp.data_array


## 解包，返回 {ok, tick, frame, version}。
## 坏包一律 ok=false + 空帧：输入包坏掉等价于"这一帧没收到"，
## 不值得报错、更不该让链路里的异常数字进物理（NaN 会把车的位置算爆）。
static func decode(buf: PackedByteArray) -> Dictionary:
	var bad := {"ok": false, "tick": -1, "frame": InputFrame.new(), "version": -1}
	if buf.size() != SIZE:
		return bad
	var sp := StreamPeerBuffer.new()
	sp.data_array = buf
	if sp.get_8() != MAGIC_A or sp.get_8() != MAGIC_T:
		return bad
	var ver := sp.get_8()
	if ver != VERSION:
		return bad
	var bits := sp.get_8()
	var tick := int(sp.get_u32())
	var f := InputFrame.new()
	f.fire = (bits & BIT_FIRE) != 0
	f.handbrake = (bits & BIT_HANDBRAKE) != 0
	f.throttle = sp.get_float()
	f.steer = sp.get_float()
	f.strafe = sp.get_float()
	var ax := sp.get_float()
	var ay := sp.get_float()
	if (bits & BIT_AIM) != 0:
		var aim := Vector2(ax, ay)
		# 坏掉的瞄准点等价于"没有瞄准点"：不能让它把车转向算爆
		if aim.is_finite():
			f.mouse_world = aim
	if not (is_finite(f.throttle) and is_finite(f.steer) and is_finite(f.strafe)):
		return bad
	# 网络边界：只在边界上做一次钳制，物理侧就不用再怀疑输入是否合法
	f.throttle = clampf(f.throttle, -1.0, 1.0)
	f.steer = clampf(f.steer, -1.0, 1.0)
	f.strafe = clampf(f.strafe, -1.0, 1.0)
	return {"ok": true, "tick": tick, "frame": f, "version": ver}
