extends RefCounted

## 客户端侧的命令队列（NETPLAY L3）：**停等（stop-and-wait）**。
##
## 为什么不用滑动窗口：命令来自按键，一秒几条都算多；停等只多花一个 RTT，
## 换来的是"服务器看到的 seq 永远连续"——排序与去重都退化成一次比较。
##
## 语义：一次只在链路上放**队首**那一条，隔 `RESEND_MS` 重发，收到回执才推进。
## UDP 没有重传，丢一条就是"按了没反应"，所以这里必须发到有人应答为止。
##
## 时钟由调用方传进来（毫秒），这个文件里不读时钟——测试可以直接给时间。

const Command = preload("res://engine/net/session/command.gd")

## 重发间隔：LAN RTT 1–5ms，150ms 足够让丢包被补上，又不会刷爆链路
const RESEND_MS := 150
## 只是统计与诊断：超过这么多重发就把"链路看起来断了"记一笔（不丢命令）
const WARN_TRIES := 20

## [{seq, bytes, sent_ms(-1 = 还没发过), tries}]
var _queue: Array = []
var _next_seq := 0
var sent := 0
var retransmits := 0
var acked := 0
var stalled := 0


## 入队并返回它的 seq（从 1 开始，0 留给"没有 seq"）。
func push(cmd: Dictionary) -> int:
	_next_seq += 1
	var c := cmd.duplicate()
	c["seq"] = _next_seq
	_queue.append({
		"seq": _next_seq,
		"bytes": Command.encode(c),
		"sent_ms": -1,
		"tries": 0,
	})
	return _next_seq


## 这一刻要不要发东西。返回 0 或 1 个包（停等只放队首）。
func tick(now_ms: int) -> Array:
	if _queue.is_empty():
		return []
	var head: Dictionary = _queue[0]
	var last := int(head["sent_ms"])
	if last >= 0 and now_ms - last < RESEND_MS:
		return []
	head["sent_ms"] = now_ms
	head["tries"] = int(head["tries"]) + 1
	if int(head["tries"]) > 1:
		retransmits += 1
		if int(head["tries"]) == WARN_TRIES:
			stalled += 1
	sent += 1
	return [head["bytes"]]


## 回执：只认队首。乱序/重复的回执不推进队列。
func on_ack(seq: int) -> bool:
	if _queue.is_empty():
		return false
	if int(_queue[0]["seq"]) != seq:
		return false
	_queue.pop_front()
	acked += 1
	return true


func pending() -> int:
	return _queue.size()


func head_seq() -> int:
	return int(_queue[0]["seq"]) if not _queue.is_empty() else 0


func clear() -> void:
	_queue.clear()
