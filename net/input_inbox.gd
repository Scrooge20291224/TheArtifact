extends RefCounted

## 服务器侧的输入收件箱（NETPLAY L2）：一条"客户端 → 服务器"的链路只做三件事——
## 解包、丢掉迟到的包、把最新一帧挂到那个槽位上。
##
## **传输层不在这个文件里**：ENet / WebSocket / 本机假线都只是"调 `receive()` 送字节"。
## 这样测链路语义不用开端口，也不会把网络实现焊死在某一个协议上。
##
## 语义：**最新覆盖**。物理帧率比发包快时同一帧被读多次是正常的；
## 丢包只是少一次覆盖，读到的仍是上一个有效帧——不重传、不确认、不排序缓冲。

const InputCodec = preload("res://net/input_codec.gd")

## slot -> 已接受的 tick。只有更大的 tick 才接受：重复包、乱序旧包一律丢。
var _last_tick := {}
## slot -> 最新一帧
var _latest := {}
## 统计（网络统计面板直接读）
var received := 0
var accepted := 0
var dropped := 0


## 收到一个包。返回是否被采纳（调试与测试用，游戏逻辑不依赖返回值）。
func receive(slot: int, buf: PackedByteArray) -> bool:
	received += 1
	var r = InputCodec.decode(buf)
	if not r["ok"]:
		dropped += 1
		return false
	var tick := int(r["tick"])
	if tick <= int(_last_tick.get(slot, -1)):
		dropped += 1
		return false
	_last_tick[slot] = tick
	_latest[slot] = r["frame"]
	accepted += 1
	return true


## 这个槽位最新可用的输入帧。没收到过 = 空帧（松开一切）。
func latest(slot: int) -> InputFrame:
	if _latest.has(slot):
		return _latest[slot]
	return InputFrame.new()


func last_tick(slot: int) -> int:
	return int(_last_tick.get(slot, -1))


## 这个槽位还活着吗（收到过包）。会话层用它判断"客户端是不是掉线了"。
func has_input(slot: int) -> bool:
	return _latest.has(slot)
