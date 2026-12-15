extends RefCounted

## 服务端侧的命令收件箱（NETPLAY L3）：**有序 + 幂等**。
##
## 三条规则：
##   1) seq 正好是"上一条 + 1"才执行（有序）；
##   2) seq ≤ 上一条 = 重放：**不执行，只补回执**（幂等——断线重发不能把炮塔切两次）；
##   3) seq 跳号 = 前一条还没到：不执行、不回执，等客户端重发把它补上。
##
## 服务器是唯一裁决者：这里只管"这条该不该执行"，执行结果由上层回填。

const Command = preload("res://engine/net/session/command.gd")

var last_seq := 0
## 最后一条执行出来的结果码。重放同一条时用它补发原结果，不假装成功。
var last_code := Command.OK
var applied := 0
var duplicates := 0
var out_of_order := 0
var dropped := 0


## 返回 {accept: 该不该执行, ack: 要不要立刻补回执, code: 补回执时用的结果码}
func receive(cmd: Dictionary) -> Dictionary:
	var seq := int(cmd.get("seq", 0))
	if seq <= 0:
		dropped += 1
		return {"accept": false, "ack": false, "code": Command.BAD_CMD}
	if seq <= last_seq:
		duplicates += 1
		return {
			"accept": false,
			"ack": true,
			# 同一条的重发：补它当初的结果；更老的：客户端早该收到回执了，补 OK
			"code": last_code if seq == last_seq else Command.OK,
		}
	if seq != last_seq + 1:
		out_of_order += 1
		return {"accept": false, "ack": false, "code": Command.BAD_CMD}
	last_seq = seq
	applied += 1
	return {"accept": true, "ack": false, "code": Command.OK}


## 上层执行完把结果记回来，供下一次重放补发。
func note_code(seq: int, code: int) -> void:
	if seq == last_seq:
		last_code = code
