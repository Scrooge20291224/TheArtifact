extends RefCounted

## 联机会话的进程级状态（NETPLAY L2 上行 + L4 下行的最小传输）。
##
## 用**静态状态**而不是 autoload：入口场景与 arena 各自 preload 就共享同一份，
## 不必往 project.godot 塞单例，也不会在编辑器里凭空多一个全局节点。
##
## 传输用 Godot 的 `PacketPeerUDP`：LAN、RTT 1–5ms、丢包可接受——
## 正好对应「不做预测 / 不做回滚 / 丢包 = 最新覆盖」的设计前提。
## 可靠性（重连 / 幂等命令）留给会话层 L6，这里不为个别包做重传。

const InputCodec = preload("res://net/input_codec.gd")
const SnapshotCodec = preload("res://net/snapshot_codec.gd")

const SOLO := 0
const HOST := 1
const CLIENT := 2

const DEFAULT_PORT := 27015
## 快照与上行的发包频率。20Hz 够看清动作，客户端靠插值补平滑。
const SEND_HZ := 20.0
## 多久没听到对端就当掉线（秒）
const TIMEOUT := 3.0

static var mode := SOLO
static var port := DEFAULT_PORT
static var peer: PacketPeerUDP = null
static var server_ip := "127.0.0.1"
## 服务端启动失败的原因（空 = 正常），入口场景直接显示
static var error := ""

## 服务端：已知客户端 "ip:port" -> {ip, port, seen}
static var clients := {}
static var _send_accum := 0.0
static var _snapshot_tick := 0
## 服务端收到的上行包总数（统计）
static var rx_inputs := 0
## 服务端最近一次发出的快照字节数（统计：看有没有超 MTU）
static var last_snapshot_bytes := 0

## 客户端：最近一帧快照（已解包）与统计
static var snapshot: Dictionary = {}
static var snapshots := 0
static var last_rx_ms := 0
static var connected := false
## 上行：现阶段客户端没有操作权，发空闲帧只为占住链路 + 让服务端记住地址
static var _input_accum := 0.0
static var _input_tick := 0


static func mode_name() -> String:
	match mode:
		HOST:
			return "服务端"
		CLIENT:
			return "客户端"
	return "单人"


## 开服。返回空串 = 成功，否则是给人看的原因。
static func start_host(p := DEFAULT_PORT) -> String:
	stop()
	port = p
	var sock := PacketPeerUDP.new()
	var err := sock.bind(p)
	if err != OK:
		error = "端口 %d 绑定失败（%s）" % [p, error_string(err)]
		return error
	peer = sock
	mode = HOST
	error = ""
	return ""


## 客户端先进场、后连接：这一步只切角色，不建 socket（arena 据此冻结本地模拟）。
static func prepare_client(p := DEFAULT_PORT) -> void:
	stop()
	mode = CLIENT
	port = p


## 连服务器。UDP 没有握手：这一步只是记下目的地，收没收到快照由 `connected` 反映。
static func start_client(ip: String, p := DEFAULT_PORT) -> String:
	stop()
	port = p
	server_ip = ip
	var sock := PacketPeerUDP.new()
	var err := sock.connect_to_host(ip, p)
	if err != OK:
		error = "连接 %s:%d 失败（%s）" % [ip, p, error_string(err)]
		return error
	peer = sock
	mode = CLIENT
	error = ""
	return ""


static func stop() -> void:
	if peer != null:
		peer.close()
	peer = null
	mode = SOLO
	clients.clear()
	snapshot = {}
	connected = false
	snapshots = 0
	rx_inputs = 0
	last_snapshot_bytes = 0
	_send_accum = 0.0
	_snapshot_tick = 0
	_input_accum = 0.0
	_input_tick = 0


## 服务端每帧调一次：收上行包（顺便记住客户端地址），返回这帧该发的快照 tick。
## 返回 < 0 表示这帧不发（还没到 20Hz 的节拍）。
static func poll_server(delta: float) -> int:
	if mode != HOST or peer == null:
		return -1
	var now := Time.get_ticks_msec()
	while peer.get_available_packet_count() > 0:
		var _buf := peer.get_packet()
		var ip := peer.get_packet_ip()
		var p := peer.get_packet_port()
		clients["%s:%d" % [ip, p]] = {"ip": ip, "port": p, "seen": now}
		rx_inputs += 1
	for k in clients.keys():
		if now - int(clients[k]["seen"]) > int(TIMEOUT * 1000.0):
			clients.erase(k)
	_send_accum += delta
	if _send_accum < 1.0 / SEND_HZ:
		return -1
	_send_accum = 0.0
	_snapshot_tick += 1
	return _snapshot_tick


## 服务端：把同一份字节发给所有已知客户端。返回发出份数。
static func broadcast(bytes: PackedByteArray) -> int:
	if mode != HOST or peer == null:
		return 0
	last_snapshot_bytes = bytes.size()
	var sent := 0
	for k in clients.keys():
		var c = clients[k]
		peer.set_dest_address(String(c["ip"]), int(c["port"]))
		if peer.put_packet(bytes) == OK:
			sent += 1
	return sent


## 客户端每帧调一次。返回这帧是否拿到了新快照。
static func poll_client(delta: float) -> bool:
	if mode != CLIENT or peer == null:
		return false
	var got := false
	while peer.get_available_packet_count() > 0:
		var buf := peer.get_packet()
		var snap := SnapshotCodec.decode(buf)
		if snap["ok"]:
			snapshot = snap
			snapshots += 1
			last_rx_ms = Time.get_ticks_msec()
			connected = true
			got = true
	# 心跳 + 占位：服务端靠它认识"我在这个地址"
	_input_accum += delta
	if _input_accum >= 1.0 / SEND_HZ:
		_input_accum = 0.0
		_input_tick += 1
		peer.put_packet(InputCodec.encode(InputFrame.new(), _input_tick))
	if connected and Time.get_ticks_msec() - last_rx_ms > int(TIMEOUT * 1000.0):
		connected = false
	return got
