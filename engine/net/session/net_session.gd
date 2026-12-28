extends RefCounted

## 联机会话的进程级状态（NETPLAY L2 上行 + L4 下行的最小传输）。
##
## 用**静态状态**而不是 autoload：入口场景与 arena 各自 preload 就共享同一份，
## 不必往 project.godot 塞单例，也不会在编辑器里凭空多一个全局节点。
##
## 传输用 Godot 的 `PacketPeerUDP`：LAN、RTT 1–5ms、丢包可接受——
## 正好对应「不做预测 / 不做回滚 / 丢包 = 最新覆盖」的设计前提。
## 可靠性（重连 / 幂等命令）留给会话层 L6，这里不为个别包做重传。

const InputCodec = preload("res://engine/net/session/input_codec.gd")
const InputInbox = preload("res://engine/net/session/input_inbox.gd")
const SnapshotCodec = preload("res://engine/net/session/snapshot_codec.gd")
const Command = preload("res://engine/net/session/command.gd")
const CommandOutbox = preload("res://engine/net/session/command_outbox.gd")
const CommandInbox = preload("res://engine/net/session/command_inbox.gd")
const JoinProto = preload("res://engine/net/session/join_proto.gd")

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

## 服务端：已知客户端 "ip:port" -> {ip, port, seen, slot}
static var clients := {}
## 服务端：新连接到达时问上层"这个连接归哪个 hub 槽位、哪台车"。
## 归属是**会话层**的事（加入 / 选车），传输层不猜：回调返回 {slot, net_id}，
## 返回 {slot: -1} 表示"现在没有车"——命令会被拒，客户端面板为空。
static var on_arrival: Callable = Callable()
## 服务端：收到客户端自带载具的进件分块（2026-12-28）。
## 回调拿 (key, 整个 UDP 包)，由上层用 JoinProto 解块重装——传输层不懂载具。
static var on_join_frame: Callable = Callable()
## 服务端：所有远端玩家的输入收件箱（slot -> 最新帧），hub 的 Network 源直接读它
static var input_inbox = InputInbox.new()
## 服务端：本帧解出来的命令，等上层执行 [{key, slot, cmd}]
static var _commands: Array = []
## 服务端：本帧掉线的连接 [{key, slot}]，等上层回收
static var _departed: Array = []
## 服务端：每个连接的收件箱（有序 + 幂等）"key" -> CommandInbox
static var _inboxes := {}
## 服务端：命令统计
static var rx_commands := 0
static var cmd_acked := 0
static var cmd_rejected := 0
static var _send_accum := 0.0
static var _snapshot_tick := 0
## 服务端收到的上行包总数（统计）
static var rx_inputs := 0
## 客户端发出的上行输入包总数（统计：诊断"客户端到底发没发帧"）
static var tx_inputs := 0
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
## 客户端：命令队列（停等重发），连接前为 null
static var outbox = null
## 客户端：服务端分给我的身份（hello 下行）。-1 = 还没有车
static var my_slot := -1
static var my_net_id := -1
## 客户端：命令上行统计与最近一条回执
static var tx_commands := 0
static var rx_acks := 0
static var last_ack_seq := 0
static var last_ack_code := -1
## 客户端：房主拒绝接入的原因（2026-12-28）。空 = 没被拒（等审批/已放行）。
static var join_denied := ""
## 服务端：收到的进件分块包数（统计）
static var rx_joins := 0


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


## 连服务器。UDP 没有握手：这一步只是记下目的地，收没收到快照由 `connected` 反映。
## 客户端在**进服前**就已经连好（内容同步完再进场），所以这里同时承担"切角色"。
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
	outbox = CommandOutbox.new()
	return ""


static func stop() -> void:
	if peer != null:
		peer.close()
	peer = null
	mode = SOLO
	clients.clear()
	_inboxes.clear()
	_commands.clear()
	_departed.clear()
	input_inbox = InputInbox.new()
	outbox = null
	snapshot = {}
	connected = false
	snapshots = 0
	my_slot = -1
	my_net_id = -1
	rx_inputs = 0
	rx_commands = 0
	cmd_acked = 0
	cmd_rejected = 0
	tx_commands = 0
	rx_acks = 0
	last_ack_seq = 0
	last_ack_code = -1
	join_denied = ""
	rx_joins = 0
	on_join_frame = Callable()
	last_snapshot_bytes = 0
	_send_accum = 0.0
	_snapshot_tick = 0
	_input_accum = 0.0
	_input_tick = 0


## 服务端每帧调一次：收上行包（顺便记住客户端地址），返回这帧该发的快照 tick。
## 返回 < 0 表示这帧不发（还没到 20Hz 的节拍）——**命令照样已经收进队列**，
## 上层每帧都该把 `take_commands()` 抽干，别让命令跟着快照节拍一起等。
static func poll_server(delta: float) -> int:
	if mode != HOST or peer == null:
		return -1
	var now := Time.get_ticks_msec()
	while peer.get_available_packet_count() > 0:
		var buf := peer.get_packet()
		var ip := peer.get_packet_ip()
		var p := peer.get_packet_port()
		var key := "%s:%d" % [ip, p]
		if not clients.has(key):
			# 新连接：问上层要"这个人是谁"（槽位 + 载具 id）。上层开了车就回槽位，
			# 传输层立刻把 hello 发过去——客户端拿到它之前不知道自己有车。
			var slot := -1
			var net_id := -1
			if on_arrival.is_valid():
				var r = on_arrival.call(key)
				if r is Dictionary:
					slot = int(r.get("slot", -1))
					net_id = int(r.get("net_id", -1))
			clients[key] = {"ip": ip, "port": p, "seen": now, "slot": slot}
			_inboxes[key] = CommandInbox.new()
			if slot >= 0:
				send_hello(key, slot, net_id)
		clients[key]["seen"] = now
		if buf.size() < 2:
			continue
		if buf[0] == InputCodec.MAGIC_A and buf[1] == InputCodec.MAGIC_T:
			# 输入是连续量：只有已经有车（槽位 >= 0）的连接才收，否则没人会读它
			rx_inputs += 1
			var s := int(clients[key]["slot"])
			if s >= 0:
				input_inbox.receive(s, buf, now)
		elif buf[0] == Command.MAGIC_A and buf[1] == Command.MAGIC_C:
			rx_commands += 1
			_accept_command(key, buf)
		elif buf[0] == JoinProto.MAGIC_A and buf[1] == JoinProto.MAGIC_J:
			# 客户端自带载具的进件分块：交给上层重装（传输层只认路，不认车）
			rx_joins += 1
			if on_join_frame.is_valid():
				on_join_frame.call(key, buf)
	for k in clients.keys():
		if now - int(clients[k]["seen"]) > int(TIMEOUT * 1000.0):
			# 掉线：把槽位交回上层，由它回收那台车（传输层不认识车）
			_departed.append({"key": k, "slot": int(clients[k]["slot"])})
			clients.erase(k)
			_inboxes.erase(k)
	_send_accum += delta
	if _send_accum < 1.0 / SEND_HZ:
		return -1
	_send_accum = 0.0
	_snapshot_tick += 1
	return _snapshot_tick


## 收到一条命令：先过收件箱（有序 + 幂等），该执行的进队列，重复的当场补回执。
static func _accept_command(key: String, buf: PackedByteArray) -> void:
	var r := Command.decode(buf)
	if not r["ok"]:
		return
	var ib = _inboxes.get(key)
	if ib == null:
		ib = CommandInbox.new()
		_inboxes[key] = ib
	var verdict: Dictionary = ib.receive(r["cmd"])
	if verdict["accept"]:
		_commands.append({"key": key, "slot": int(clients[key]["slot"]), "cmd": r["cmd"]})
	elif verdict["ack"]:
		# 重放 / 重复：这条早就执行过了，**绝不再执行一次**，只把当初的结果补回去
		send_ack(key, int(r["cmd"]["seq"]), int(verdict["code"]))


## 本帧收到的、待上层执行的命令。上层执行完必须调 `send_ack`。
static func take_commands() -> Array:
	var out := _commands
	_commands = []
	return out


## 本帧掉线的连接 [{key, slot}]。上层据此回收那台车——不回收就会看到
## "旧的还在、新的又来，两台都还听同一个客户端"。
static func take_departures() -> Array:
	var out := _departed
	_departed = []
	return out


## 给某条连接回一条执行结果。结果码见 `net/command.gd`。
static func send_ack(key: String, seq: int, code: int) -> void:
	if mode != HOST or peer == null or seq <= 0:
		return
	var c = clients.get(key)
	if c == null:
		return
	var ib = _inboxes.get(key)
	if ib != null:
		ib.note_code(seq, code)
	if code == Command.OK:
		cmd_acked += 1
	else:
		cmd_rejected += 1
	peer.set_dest_address(String(c["ip"]), int(c["port"]))
	peer.put_packet(Command.encode_ack(seq, code))


## 服务端 → 客户端：你是谁（槽位 + 载具 net_id）。
static func send_hello(key: String, slot: int, net_id: int) -> void:
	if mode != HOST or peer == null:
		return
	var c = clients.get(key)
	if c == null:
		return
	peer.set_dest_address(String(c["ip"]), int(c["port"]))
	peer.put_packet(Command.encode_hello(slot, net_id))


## 客户端 → 服务端：自带载具的进件分块**整包重发**（应用层重试补 UDP 不可靠）。
## 返回发出的块数；没连上（没有 socket）返回 0。
static func send_join_chunks(chunks: Array) -> int:
	if mode != CLIENT or peer == null or chunks.is_empty():
		return 0
	var sent := 0
	for i in chunks.size():
		if peer.put_packet(JoinProto.encode_req(chunks.size(), i, chunks[i])) == OK:
			sent += 1
	return sent


## 服务端 → 客户端：拒绝接入，带一句给人看的原因。放行走 hello，不发专门的帧。
static func send_join_deny(key: String, reason: String) -> void:
	if mode != HOST or peer == null:
		return
	var c = clients.get(key)
	if c == null:
		return
	peer.set_dest_address(String(c["ip"]), int(c["port"]))
	peer.put_packet(JoinProto.encode_deny(reason))


## 客户端：把一条命令交给链路（seq 由 `CommandOutbox` 发号）。
## 还没连上（没有 socket）时返回 -1 且不入队：排队等连接只会让上线瞬间刷一串旧操作。
static func send_command(cmd: Dictionary) -> int:
	if mode != CLIENT or outbox == null or peer == null:
		return -1
	var seq: int = outbox.push(cmd)
	_flush_commands()
	return seq


## 客户端：到了重发间隔就把队首再发一次（停等：链路上同时只有这一条）。
static func _flush_commands() -> void:
	if peer == null or outbox == null:
		return
	for bytes in outbox.tick(Time.get_ticks_msec()):
		if peer.put_packet(bytes) == OK:
			tx_commands += 1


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
## `frame` = 本机玩家这一帧的输入（键位翻译留在客户端）；服务端只见到推力与转向。
static func poll_client(delta: float, frame: InputFrame = null) -> bool:
	if mode != CLIENT or peer == null:
		return false
	var got := false
	while peer.get_available_packet_count() > 0:
		var buf := peer.get_packet()
		if buf.size() < 3:
			continue
		if buf[0] == SnapshotCodec.MAGIC_A and buf[1] == SnapshotCodec.MAGIC_S:
			var snap := SnapshotCodec.decode(buf)
			if snap["ok"]:
				snapshot = snap
				snapshots += 1
				last_rx_ms = Time.get_ticks_msec()
				connected = true
				got = true
		elif buf[0] == Command.MAGIC_A and buf[1] == Command.MAGIC_K:
			# 回执只推进客户端的命令队列；玩不玩得转由上层看结果码决定
			var a := Command.decode_ack(buf)
			if a["ok"]:
				rx_acks += 1
				last_ack_seq = int(a["seq"])
				last_ack_code = int(a["code"])
				if outbox != null:
					outbox.on_ack(last_ack_seq)
		elif buf[0] == Command.MAGIC_A and buf[1] == Command.MAGIC_H:
			# 服务端给我开了车：记住"我是谁"。之后 HUD / 面板 / 命令都有了归属
			var hh := Command.decode_hello(buf)
			if hh["ok"]:
				my_slot = int(hh["slot"])
				my_net_id = int(hh["net_id"])
		elif buf[0] == JoinProto.MAGIC_A and buf[1] == JoinProto.MAGIC_J:
			# 房主拒绝接入：记下原因，客户端停止重发（放行走 hello，不经过这里）
			var d := JoinProto.decode_deny(buf)
			if d["ok"]:
				join_denied = String(d["reason"])
	# 心跳 + 占位：服务端靠它认识"我在这个地址"
	_input_accum += delta
	if _input_accum >= 1.0 / SEND_HZ:
		_input_accum = 0.0
		_input_tick += 1
		peer.put_packet(InputCodec.encode(frame if frame != null else InputFrame.new(), _input_tick))
		tx_inputs += 1
	# 命令重发：丢包 / 回执丢包都靠这里补上
	_flush_commands()
	if connected and Time.get_ticks_msec() - last_rx_ms > int(TIMEOUT * 1000.0):
		connected = false
	return got
