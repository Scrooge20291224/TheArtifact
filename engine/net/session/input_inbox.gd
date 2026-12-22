extends RefCounted

## 服务器侧的输入收件箱（NETPLAY L2）：一条"客户端 → 服务器"的链路只做三件事——
## 解包、丢掉迟到的包、把最新一帧挂到那个槽位上。
##
## **传输层不在这个文件里**：ENet / WebSocket / 本机假线都只是"调 `receive()` 送字节"。
## 这样测链路语义不用开端口，也不会把网络实现焊死在某一个协议上。
##
## 语义：**最新覆盖**。物理帧率比发包快时同一帧被读多次是正常的；
## 丢包只是少一次覆盖，读到的仍是上一个有效帧——不重传、不确认、不排序缓冲。

const InputCodec = preload("res://engine/net/session/input_codec.gd")

## 多久没收到这个槽位的包就当"松手了"（毫秒）。
## 关键：链路断了但最后一帧是"满油门"，没有这条，那台车会**一直开下去**
## ——重连时旧车"还在受控制"其实就是这个原因。
const STALE_MS := 500

## slot -> 已接受的 tick。只有更大的 tick 才接受：重复包、乱序旧包一律丢。
var _last_tick := {}
## slot -> 最新一帧
var _latest := {}
## slot -> 最后一次收到包的时刻（毫秒，调用方给）
var _last_ms := {}
## 统计（网络统计面板直接读）
var received := 0
var accepted := 0
var dropped := 0


## 收到一个包。返回是否被采纳（调试与测试用，游戏逻辑不依赖返回值）。
## `now_ms` 由调用方给（-1 = 不做新鲜度判断，测试/离线用）。
func receive(slot: int, buf: PackedByteArray, now_ms := -1) -> bool:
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
	_last_ms[slot] = now_ms
	accepted += 1
	return true


## 这个槽位最新可用的输入帧。没收到过 / 太久没收到 = 空帧（松开一切）。
func latest(slot: int, now_ms := -1) -> InputFrame:
	if not _latest.has(slot):
		return InputFrame.new()
	if now_ms >= 0 and _last_ms.has(slot):
		var last := int(_last_ms[slot])
		if last >= 0 and now_ms - last > STALE_MS:
			return InputFrame.new()
	return _latest[slot]


func last_tick(slot: int) -> int:
	return int(_last_tick.get(slot, -1))


## 这个槽位还活着吗（收到过包）。会话层用它判断"客户端是不是掉线了"。
func has_input(slot: int) -> bool:
	return _latest.has(slot)
