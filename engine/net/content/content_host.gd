extends Node

## 内容服务端（NETPLAY 第 4 步）：房主在 TCP 上把"这一关需要的内容"发出去。
##
## 和 UDP 游戏流量**分端口**：游戏在 `NetSession.port`，内容在 port + 1。
## 只在 `HOST` 角色下由 [game.gd] 挂到场景里，跟着场景一起生死（不占 autoload）。
##
## 协议语义全在 [content_protocol.gd]；这里只做三件事：
##   1. 收连接 → 立刻发 WELCOME（指纹 + 清单）；
##   2. 收 REQUEST → 从 ContentResolver 读**本机真实那份**字节，切一块 CHUNK 发回去；
##      所以 mod 内容（外部目录）也会照样发出去，不需要另外打包；
##   3. 客户端发 DONE → 记一条统计（不改变任何行为）。
##
## 服务端不主动推：客户端要哪一段就给哪一段，断线重连天然支持续传。

const Protocol = preload("res://engine/net/content/content_protocol.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const NetSession = preload("res://engine/net/session/net_session.gd")

## 内容通道固定比游戏端口大 1（27015 → 27016）
const PORT_OFFSET := 1

## 关卡 id：阶段 25 只有这一关；多关时由上层 `level_id` 传进来
var level_id := &"dock_demo"
## 0 = 用 NetSession.port + PORT_OFFSET
var port := 0
var error := ""

var _tcp := TCPServer.new()
var _peers: Array = []      # {tcp: StreamPeerTCP, buf: PackedByteArray}
var _entries: Array = []
var _fingerprint := ""
var _blobs: Dictionary = {} # 文件 → 原始字节（整关 32KB，驻留内存比反复读盘简单）
var sent_files := 0
var sent_bytes := 0


func _ready() -> void:
	if port <= 0:
		port = NetSession.port + PORT_OFFSET
	var m := ContentManifest.build(level_id)
	if not ContentManifest.is_clean(m):
		error = "内容清单不干净（缺文件或断引用），不开内容通道"
		push_error("[content] %s" % error)
		return
	_entries = m["entries"]
	_fingerprint = ContentManifest.fingerprint(m)
	# 起服这一刻就把内容读进内存：这一局发出去的就是这份，
	# 之后会话根 / 关卡文件怎么变都不再影响它（无头用例也因此能模拟"两个进程"）。
	for e in _entries:
		var n := String(e["name"])
		var b := ContentResolver.read_bytes(n)
		if b.is_empty():
			error = "内容文件 %s 读不出来，不开内容通道" % n
			push_error("[content] %s" % error)
			return
		_blobs[n] = b
	var err := _tcp.listen(port, "0.0.0.0")
	if err != OK:
		error = "内容端口 %d 监听失败（%s）" % [port, error_string(err)]
		push_error("[content] %s" % error)
		return
	print("[content] 内容服务端 :%d · %d 个文件 · 指纹 %s" % [port, _entries.size(), _fingerprint])


func _process(_delta: float) -> void:
	if _tcp == null or not _tcp.is_listening():
		return
	while _tcp.is_connection_available():
		var c := _tcp.take_connection()
		if c == null:
			break
		_peers.append({"tcp": c, "buf": PackedByteArray()})
		_send(c, Protocol.welcome(_fingerprint, _entries))
	for p in _peers.duplicate():
		_poll_peer(p)


func _poll_peer(p: Dictionary) -> void:
	var c: StreamPeerTCP = p["tcp"]
	c.poll()
	var st := c.get_status()
	if st != StreamPeerTCP.STATUS_CONNECTED:
		_peers.erase(p)
		return
	var avail := int(c.get_available_bytes())
	if avail > 0:
		var got := c.get_partial_data(avail)
		if int(got[0]) != OK:
			_peers.erase(p)
			return
		var buf: PackedByteArray = p["buf"]
		buf.append_array(got[1])
		p["buf"] = buf
	var r := Protocol.take(p["buf"])
	p["buf"] = r["rest"]
	for msg in r["messages"]:
		_handle(c, int(msg["type"]), msg["body"])


func _handle(c: StreamPeerTCP, type: int, body: PackedByteArray) -> void:
	match type:
		Protocol.T_REQUEST:
			_serve(c, Protocol.decode_request(body))
		Protocol.T_DONE:
			print("[content] 客户端内容齐了（%d 个文件 / %d 字节）" % [sent_files, sent_bytes])
		_:
			pass  # 不认识的消息直接忽略：协议只加不改


## 发一个文件从 offset 起的一小块。last 由"这一段是否已经到文件末尾"决定，
## 客户端据此判断这个文件收完没有 —— 不需要额外的结束包。
func _serve(c: StreamPeerTCP, req: Dictionary) -> void:
	if not req.get("ok", false):
		_send(c, Protocol.error(Protocol.E_BAD_REQUEST, "请求解析失败"))
		return
	var i := int(req["index"])
	var offset := int(req["offset"])
	if i < 0 or i >= _entries.size():
		_send(c, Protocol.error(Protocol.E_BAD_REQUEST, "清单里没有第 %d 个文件" % i))
		return
	var name := String(_entries[i]["name"])
	var blob: PackedByteArray = _blobs.get(name, PackedByteArray())
	if not _blobs.has(name):
		blob = ContentResolver.read_bytes(name)
		if blob.is_empty():
			_send(c, Protocol.error(Protocol.E_NO_FILE, "内容文件 %s 读不出来" % name))
			return
		_blobs[name] = blob
	if offset >= blob.size():
		_send(c, Protocol.error(Protocol.E_BAD_REQUEST, "%s 的 offset 越界" % name))
		return
	var end := mini(offset + Protocol.CHUNK_MAX, blob.size())
	var piece := blob.slice(offset, end)
	sent_bytes += piece.size()
	if end >= blob.size():
		sent_files += 1
	_send(c, Protocol.chunk(i, offset, piece, end >= blob.size()))


func _send(c: StreamPeerTCP, bytes: PackedByteArray) -> void:
	if c != null and c.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		c.put_data(bytes)
