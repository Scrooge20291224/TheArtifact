extends RefCounted

## 客户端自带载具的进件协议（2026-12-28）：跑在**游戏 UDP 通道**上，与输入 /
## 命令 / 快照共用一个 socket，靠魔数区分。
##
## 帧（UDP 自带边界，不需要长度前缀）：
##   REQ   客户端→服务端  `["AJ"][u16 总块数][u16 块序号][载荷字节…]`
##         载荷 = 一份 JSON（UTF-8）：载具名 + build 全文 + 引用到的锻造件定义。
##         一块 ~1.1KB 避开 MTU；客户端**整包重发**直到拿到裁决（hello=放行 /
##         DENY=拒绝），应用层重试补齐 UDP 的不可靠。
##   DENY  服务端→客户端  `["AJ"][u16 字节长][UTF-8 原因]`
##         放行不发专门的帧——现成的 hello（槽位 + net_id）就是放行凭证。
##
## 载荷上限：96 块 ≈ 105KB。真正的车（几十个模块 + 几个锻造件）远到不了这个数；
## 超限视为恶意/坏数据，服务端直接丢。

const MAGIC_A := 65   # 'A'
const MAGIC_J := 74   # 'J'

const T_REQ := 1
const T_DENY := 2

## 一块载荷的字节数：避开典型 MTU（1500）留足头部余量
const CHUNK_MAX := 1100
## 载荷最多多少块（96 × 1100 ≈ 105KB）
const MAX_CHUNKS := 96


# ---------------------------------------------------------------- REQ（分块）

## 把整份 JSON 载荷切成块。超过上限返回空数组（调用方别再发）。
static func split_payload(text: String) -> Array:
	var raw := text.to_utf8_buffer()
	if raw.size() > MAX_CHUNKS * CHUNK_MAX:
		return []
	var out: Array = []
	var i := 0
	while i < raw.size():
		var n := mini(CHUNK_MAX, raw.size() - i)
		out.append(raw.slice(i, i + n))
		i += n
	if out.is_empty():
		out.append(PackedByteArray())
	return out


static func encode_req(total: int, index: int, payload: PackedByteArray) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.put_u16(clampi(total, 1, MAX_CHUNKS))
	b.put_u16(clampi(index, 0, total - 1))
	b.put_data(payload)
	return header(T_REQ, b.data_array)


## buf 是整个 UDP 包（含魔数头）。解析失败返回 {"ok": false}。
static func decode_req(buf: PackedByteArray) -> Dictionary:
	# 帧头 3 + 总块数 2 + 块序号 2 = 至少 7 字节（少一字节 decode_u16 就越界读 0）
	if buf.size() < 7 or int(buf[0]) != MAGIC_A or int(buf[1]) != MAGIC_J \
			or int(buf[2]) != T_REQ:
		return {"ok": false}
	var total := int(buf.decode_u16(3))
	var index := int(buf.decode_u16(5))
	if total < 1 or total > MAX_CHUNKS or index < 0 or index >= total:
		return {"ok": false}
	return {"ok": true, "total": total, "index": index, "payload": buf.slice(7)}


# ---------------------------------------------------------------- DENY（拒绝）

static func encode_deny(reason: String) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	var raw := reason.to_utf8_buffer()
	b.put_u16(raw.size())
	b.put_data(raw)
	return header(T_DENY, b.data_array)


## buf 是整个 UDP 包（含魔数头）。
static func decode_deny(buf: PackedByteArray) -> Dictionary:
	# 帧头 3 + 长度 2 = 至少 5 字节
	if buf.size() < 5 or int(buf[0]) != MAGIC_A or int(buf[1]) != MAGIC_J \
			or int(buf[2]) != T_DENY:
		return {"ok": false}
	var n := int(buf.decode_u16(3))
	if n > 0 and buf.size() - 5 < n:
		return {"ok": false}
	return {"ok": true, "reason": buf.slice(5, 5 + n).get_string_from_utf8()}


# ---------------------------------------------------------------- 内部

## UDP 帧头：魔数两字节 + 类型一字节 + 载荷。
static func header(type: int, body: PackedByteArray) -> PackedByteArray:
	var out := PackedByteArray([MAGIC_A, MAGIC_J, type])
	out.append_array(body)
	return out
