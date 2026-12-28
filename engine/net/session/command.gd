extends RefCounted

## 命令上行编解码（NETPLAY L3）。
##
## 与输入包的分工：
##   输入 = **连续量**（油门/转向），丢一帧就丢一帧，最新覆盖；
##   命令 = **离散事件**（切开关 / 改接线 / 修复），丢一条就是"按了没反应"，
##          所以必须**可靠有序 + 幂等**——重发同一条绝不能把炮塔切两次。
##
## 命令里**不带槽位**：客户端根本说不出"我要操作别人那台车"。
## 服务端按"这条连接到达时分配的槽位"执行，归属校验因此退化成一次查表。
##
## 布局（小端）：
##   [0..1]   魔数 'A' 'C'
##   [2]      版本
##   [3..6]   seq（u32）      客户端单调递增；服务端据此排序与去重
##   [7]      type（u8）
##   [8..11]  uid（u32）      目标模块；0xFFFFFFFF = 不指定
##   [12..15] src_uid（u32）  接线源；0xFFFFFFFF = 恢复默认
##   [16]     端口名长度(u8) + UTF-8
##   之后     语义名长度(u8) + UTF-8
##
## 回执布局（小端）：
##   'A' 'K' | 版本 | seq(u32) | code(u8)

const MAGIC_A := 65
const MAGIC_C := 67
const MAGIC_K := 75
## 'H'：服务端下行"你是谁"（槽位 + 载具 id）
const MAGIC_H := 72
const VERSION := 1
## 端口名 / 语义名上限：都是 `StringName` 级的小标识，24 字节足够
const MAX_STR := 24
## 最小包长：2 + 1 + 4 + 1 + 4 + 4 + 1 + 1
const MIN_SIZE := 18
const ACK_SIZE := 8
## hello：2 + 1 + 2 + 4
const HELLO_SIZE := 9

## A 类（现在就能执行）。B 类只占号不实现，见下。
const T_SWITCH_CIWS := 1
const T_SWITCH_AA := 2
const T_SIGNAL_OVERRIDE := 3
const T_REPAIR := 4
const T_BREAK_WRECK := 5
const T_RESTART := 6
## 模块开关（信号面板 ⏻）。开/关放在 `semantic`："on" / "off"。
const T_MODULE_ENABLE := 7
## B 类（对接 / 黑客）：协议号先占住，服务端一律回 BAD_CMD。
## 等 L6 把"谁有这个权限"想清楚再实现，避免到时候改版本号。
const T_RESERVED_DOCK := 101
const T_RESERVED_HACK := 102

const OK := 0
const NO_HUB := 1
const NO_VEHICLE := 2
const NOT_OWNED := 3
const NO_TARGET := 4
const BAD_CMD := 5


static func is_known(t: int) -> bool:
	return t >= T_SWITCH_CIWS and t <= T_MODULE_ENABLE


static func type_name(t: int) -> String:
	match t:
		T_SWITCH_CIWS:
			return "切近防塔"
		T_SWITCH_AA:
			return "切对空"
		T_SIGNAL_OVERRIDE:
			return "面板接线"
		T_MODULE_ENABLE:
			return "模块开关"
		T_REPAIR:
			return "修复"
		T_BREAK_WRECK:
			return "打残骸"
		T_RESTART:
			return "重开"
		T_RESERVED_DOCK:
			return "对接（B 类，未实现）"
		T_RESERVED_HACK:
			return "黑客（B 类，未实现）"
	return "未知命令(%d)" % t


## 结果码 → 给人看的一句话（客户端状态条 / 服务端日志共用）
static func reason(code: int) -> String:
	match code:
		OK:
			return "已执行"
		NO_HUB:
			return "这条连接还没有自己的 hub"
		NO_VEHICLE:
			return "你名下没有载具"
		NOT_OWNED:
			return "不属于你的逻辑树"
		NO_TARGET:
			return "没有可作用的目标"
		BAD_CMD:
			return "不认识 / 暂不支持的命令"
	return "结果码 %d" % code


## 造一条命令。seq 由链路层（`command_outbox.gd`）发号，这里留 0。
static func make(t: int, uid := -1, port := "", src_uid := -1, semantic := "") -> Dictionary:
	return {
		"seq": 0, "type": t, "uid": uid,
		"port": port, "src_uid": src_uid, "semantic": semantic,
	}


static func encode(cmd: Dictionary) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	sp.put_8(MAGIC_A)
	sp.put_8(MAGIC_C)
	sp.put_8(VERSION)
	sp.put_u32(int(cmd.get("seq", 0)) & 0xFFFFFFFF)
	sp.put_8(int(cmd.get("type", 0)) & 0xFF)
	sp.put_u32(int(cmd.get("uid", -1)) & 0xFFFFFFFF)
	sp.put_u32(int(cmd.get("src_uid", -1)) & 0xFFFFFFFF)
	_put_str(sp, String(cmd.get("port", "")))
	_put_str(sp, String(cmd.get("semantic", "")))
	return sp.data_array


## 解包，返回 {ok, cmd, why}。坏包一律 ok=false：
## 命令坏掉等价于"这条没收到"，客户端会重发，服务器什么都不该做。
static func decode(buf: PackedByteArray) -> Dictionary:
	if buf.size() < MIN_SIZE:
		return {"ok": false, "cmd": make(0), "why": "包太短"}
	var sp := StreamPeerBuffer.new()
	sp.data_array = buf
	if sp.get_8() != MAGIC_A or sp.get_8() != MAGIC_C:
		return {"ok": false, "cmd": make(0), "why": "魔数不对"}
	if sp.get_8() != VERSION:
		return {"ok": false, "cmd": make(0), "why": "版本不对"}
	var cmd := {}
	cmd["seq"] = int(sp.get_u32())
	cmd["type"] = int(sp.get_8())
	var uid := int(sp.get_u32())
	var src := int(sp.get_u32())
	cmd["uid"] = -1 if uid == 0xFFFFFFFF else uid
	cmd["src_uid"] = -1 if src == 0xFFFFFFFF else src
	var port = _get_str(sp)
	var semantic = _get_str(sp)
	if port == null or semantic == null:
		return {"ok": false, "cmd": make(0), "why": "字符串字段越界"}
	cmd["port"] = port
	cmd["semantic"] = semantic
	return {"ok": true, "cmd": cmd, "why": ""}


## 服务端 → 客户端：告诉这条连接"你现在是哪一号槽位、哪一台车"。
## 布局：'A' 'H' | 版本 | slot(u16) | net_id(u32)
## 在客户端拿到 hello 之前，它没有任何"我的车"，HUD/面板是空的、命令会被拒。
static func encode_hello(slot: int, net_id: int) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	sp.put_8(MAGIC_A)
	sp.put_8(MAGIC_H)
	sp.put_8(VERSION)
	sp.put_16(slot & 0xFFFF)
	sp.put_u32(net_id & 0xFFFFFFFF)
	return sp.data_array


static func decode_hello(buf: PackedByteArray) -> Dictionary:
	var bad := {"ok": false, "slot": -1, "net_id": -1}
	if buf.size() != HELLO_SIZE:
		return bad
	var sp := StreamPeerBuffer.new()
	sp.data_array = buf
	if sp.get_8() != MAGIC_A or sp.get_8() != MAGIC_H:
		return bad
	if sp.get_8() != VERSION:
		return bad
	return {"ok": true, "slot": int(sp.get_u16()), "net_id": int(sp.get_u32())}


static func encode_ack(seq: int, code: int) -> PackedByteArray:
	var sp := StreamPeerBuffer.new()
	sp.put_8(MAGIC_A)
	sp.put_8(MAGIC_K)
	sp.put_8(VERSION)
	sp.put_u32(seq & 0xFFFFFFFF)
	sp.put_8(code & 0xFF)
	return sp.data_array


static func decode_ack(buf: PackedByteArray) -> Dictionary:
	var bad := {"ok": false, "seq": -1, "code": -1}
	if buf.size() != ACK_SIZE:
		return bad
	var sp := StreamPeerBuffer.new()
	sp.data_array = buf
	if sp.get_8() != MAGIC_A or sp.get_8() != MAGIC_K:
		return bad
	if sp.get_8() != VERSION:
		return bad
	var seq := int(sp.get_u32())
	var code := int(sp.get_8())
	return {"ok": true, "seq": seq, "code": code}


static func _put_str(sp: StreamPeerBuffer, s: String) -> void:
	var raw := s.to_utf8_buffer()
	var n: int = mini(raw.size(), MAX_STR)
	sp.put_8(n)
	if n > 0:
		sp.put_data(raw.slice(0, n))


## 读不出来返回 null（长度越界 / 包被截断），调用方据此整包拒收。
static func _get_str(sp: StreamPeerBuffer):
	if sp.get_available_bytes() < 1:
		return null
	var n := int(sp.get_8())
	if n > MAX_STR or sp.get_available_bytes() < n:
		return null
	if n == 0:
		return ""
	var r = sp.get_data(n)
	return (r[1] as PackedByteArray).get_string_from_utf8()
