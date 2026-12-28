extends RefCounted

## 内容同步协议（NETPLAY 第 4 步）：跑在**独立 TCP 通道**上（UDP 只管游戏流量）。
##
## 帧 = `[u32 载荷长度]["AC"][u8 版本][u8 类型][载荷]`，长度不含自己。
## 载荷上限按 CHUNK 控制在一包内，避免 TCP 缓冲里堆一大坨不好估进度。
##
## 五种消息，刚好走完"清单 → 差集 → 分块/续传 → 校验大小"：
##   WELCOME  服务端→客户端：指纹 + 整份清单（name / size）
##   REQUEST  客户端→服务端：清单第 index 个文件，从 offset 字节开始
##   CHUNK    服务端→客户端：那个文件从 offset 起的一段；flags 的 bit0 = 这个文件发完了
##   DONE     客户端→服务端：我齐了（服务端只记统计，不改变行为）
##   ERROR    双向：一句给人看的原因（类型码见 E_*）
##
## 没有加密、没有压缩：局域网 + 内容本身就是明文 JSON；
## 压缩留给"内容变大以后"再量测决定。

const MAGIC := "AC"
const VERSION := 1

const T_WELCOME := 1
const T_REQUEST := 2
const T_CHUNK := 3
const T_DONE := 4
const T_ERROR := 5

const E_BAD_REQUEST := 1
const E_NO_FILE := 2
const E_BAD_MANIFEST := 3
const E_ABORTED := 4

## 一个 CHUNK 带多少字节。32KB 的内容十来个来回就传完，同时进度条不会一顿一顿的。
const CHUNK_MAX := 8192

const F_LAST := 1


# ---------------------------------------------------------------- 帧

static func frame(type: int, body: PackedByteArray) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.put_u32(4 + body.size())
	b.put_data(MAGIC.to_ascii_buffer())
	b.put_u8(VERSION)
	b.put_u8(type)
	b.put_data(body)
	return b.data_array


## 从收到的一大坨字节里切出完整帧，顺带把半帧留在 `rest` 里等下次。
## 坏帧（魔数/版本不对）直接丢，不打断整条通道。
static func take(buffer: PackedByteArray) -> Dictionary:
	var out: Array = []
	var i := 0
	while buffer.size() - i >= 4:
		var n := int(buffer.decode_u32(i))
		if n < 4 or buffer.size() - i - 4 < n:
			break
		var fr := buffer.slice(i + 4, i + 4 + n)
		i += 4 + n
		if fr.size() < 4 or fr.slice(0, 2).get_string_from_ascii() != MAGIC:
			continue
		if int(fr[2]) != VERSION:
			continue
		out.append({"type": int(fr[3]), "body": fr.slice(4)})
	return {"messages": out, "rest": buffer.slice(i)}


# ---------------------------------------------------------------- 消息

static func welcome(fingerprint: String, entries: Array) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	_put_str(b, fingerprint)
	b.put_u16(entries.size())
	for e in entries:
		_put_str(b, String(e["name"]))
		b.put_u32(int(e["size"]))
	return frame(T_WELCOME, b.data_array)


static func decode_welcome(body: PackedByteArray) -> Dictionary:
	var b := _reader(body)
	var fp := _get_str(b)
	var count := b.get_u16()
	var entries: Array = []
	for i in count:
		if b.get_available_bytes() < 6:
			return {"ok": false}
		entries.append({"name": _get_str(b), "size": int(b.get_u32())})
	return {"ok": true, "fingerprint": fp, "entries": entries}


static func request(index: int, offset: int) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.put_u16(index)
	b.put_u32(offset)
	return frame(T_REQUEST, b.data_array)


static func decode_request(body: PackedByteArray) -> Dictionary:
	if body.size() < 6:
		return {"ok": false}
	return {"ok": true, "index": int(body.decode_u16(0)), "offset": int(body.decode_u32(2))}


static func chunk(index: int, offset: int, data: PackedByteArray, last: bool) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.put_u16(index)
	b.put_u32(offset)
	b.put_u8(F_LAST if last else 0)
	b.put_data(data)
	return frame(T_CHUNK, b.data_array)


static func decode_chunk(body: PackedByteArray) -> Dictionary:
	if body.size() < 7:
		return {"ok": false}
	return {
		"ok": true,
		"index": int(body.decode_u16(0)),
		"offset": int(body.decode_u32(2)),
		"last": (int(body[6]) & F_LAST) != 0,
		"data": body.slice(7),
	}


static func done() -> PackedByteArray:
	return frame(T_DONE, PackedByteArray())


static func error(code: int, message: String) -> PackedByteArray:
	var b := StreamPeerBuffer.new()
	b.put_u8(code)
	_put_str(b, message)
	return frame(T_ERROR, b.data_array)


static func decode_error(body: PackedByteArray) -> Dictionary:
	if body.is_empty():
		return {"ok": false}
	return {"ok": true, "code": int(body[0]), "message": _get_str(_reader(body.slice(1)))}


# ---------------------------------------------------------------- 字符串

## 文件名与指纹都是 ASCII；长度用 u16 够装（路径不会长到 64KB）。
static func _put_str(b: StreamPeerBuffer, s: String) -> void:
	var raw := s.to_ascii_buffer()
	b.put_u16(raw.size())
	b.put_data(raw)


static func _get_str(b: StreamPeerBuffer) -> String:
	if b.get_available_bytes() < 2:
		return ""
	var n := int(b.get_u16())
	if b.get_available_bytes() < n:
		return ""
	var r := b.get_data(n)
	return (r[1] as PackedByteArray).get_string_from_ascii()


static func _reader(body: PackedByteArray) -> StreamPeerBuffer:
	var b := StreamPeerBuffer.new()
	b.data_array = body
	return b
