extends RefCounted

## 联机视图适配层（v0.0.5 分层架构）。
##
## 0.0.6 把 ~150 行联机接线揉在 6361 行的 arena.gd 里；这里收成一个独立协作者，
## 只碰 `host.sim` 与 `host.assemblies` 两个只读出入口，Solo 模式完全不实例化。
## 协议 / 会话 / 内容同步都在 engine/net/，本层只管「快照 ↔ 场」和「按键 ↔ 命令」。

const NetSession = preload("res://engine/net/session/net_session.gd")
const Command = preload("res://engine/net/session/command.gd")
const SnapshotCodec = preload("res://engine/net/session/snapshot_codec.gd")
const SnapshotBuffer = preload("res://engine/net/session/snapshot_buffer.gd")
const PuppetWorld = preload("res://engine/net/view/puppet_world.gd")
const NetOverlayScript = preload("res://engine/net/view/net_overlay.gd")
const ContentHostScript = preload("res://engine/net/content/content_host.gd")
const Fx = preload("res://engine/net/view/fx.gd")
const InputSources = preload("res://engine/sim/input/input_sources.gd")
const ControllerScript = preload("res://engine/sim/input/controller.gd")
## 0.0.6 L1 玩家身份层：hub = 一个"人"在服务器上的全部身份（NETPLAY L1）
const PlayerHubScript = preload("res://engine/sim/input/player_hub.gd")
## 客户端自带载具（2026-12-28）：协议 / 房主规则 / 临时缓存 / 装载
const JoinProto = preload("res://engine/net/session/join_proto.gd")
const HostRules = preload("res://engine/net/session/host_rules.gd")
const JoinStore = preload("res://engine/net/session/join_store.gd")
const BuildFile = preload("res://game/prefabs/build_file.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const Types = preload("res://engine/core/types.gd")
const NetLog = preload("res://engine/net/net_log.gd")
const ServerPanelScript = preload("res://engine/view/hud/server_panel.gd")

var host = null
var watch := false
var _buffer = null
var _my_body = null
var _local_source = null
var _ack_seen := 0
var _log_t := 0.0
var _log_clients := -1

## 服务端：进件重装缓冲 key -> {total, got:{序号:字节}}
var _parts: Dictionary = {}
## 服务端：完整待审批请求 key -> {name, build, forged, token, prefab_json, stats, auto}
var _pending: Dictionary = {}
## 服务端：已进场客户端 key 集合。进件去重用——客户端每 1s 重发全部分块，
## 不挡的话会反复重注册（token 递增、锻造件注册表泄漏、重复给车）。
var _joined: Dictionary = {}
## 服务端：进件 token 发号（落盘留档 + 锻造件 id 命名空间用）
var _token_seq := 0
## 服务端：管理面板（start 时建，Tab 开关）
var _panel = null

## 客户端：进件状态机 "" → uploading → waiting → approved / denied / too_big
var _join_state := ""
## 客户端：状态条 / 提示用的一句话
var _join_text := ""
## 客户端：切好的进件分块（split_payload 产出）
var _join_chunks: Array = []
## 客户端：整包重发计时
var _join_retry := 0.0


func setup(h) -> void:
	host = h


## 摆场完成后调用：服务端挂内容通道、进件路由与管理面板，两端都挂状态条。
func start() -> void:
	if NetSession.mode == NetSession.HOST:
		NetSession.on_arrival = Callable(self, "join")
		NetSession.on_join_frame = Callable(self, "_on_join_frame")
		HostRules.load()
		host.add_child(ContentHostScript.new())
		var sp := ServerPanelScript.new()
		sp.npv = self
		_panel = sp
		host.add_child(sp)
	if NetSession.mode != NetSession.SOLO:
		var ov := NetOverlayScript.new()
		ov.npv = self
		host.add_child(ov)
		print("[net] 角色 = %s · 端口 %d · 规则 %s" % [
			NetSession.mode_name(), NetSession.port, HostRules.summary()])


## 服务端管理面板开关（arena_view 的 game:server_panel 动作派发到这里）。
func toggle_panel() -> void:
	if _panel != null:
		_panel.toggle()
	else:
		host._set_hint("只有房主可以打开服务端管理面板")


func stop() -> void:
	NetSession.stop()
	watch = false
	_buffer = null
	_my_body = null
	_local_source = null
	_hubs = []
	_parts = {}
	_pending = {}
	_joined = {}
	_token_seq = 0
	_join_state = ""
	_join_text = ""
	_join_chunks = []
	_join_retry = 0.0


## 客户端进场：冻结本地模拟，只留快照投影；本机键位轮询帧照常上行，
## 同时开始上传自带载具的进件（见 `_client_join`）。
func enter_watch() -> void:
	watch = true
	_buffer = SnapshotBuffer.new()
	var local_car = host.sim.player_assembly
	# 本机玩家的键位翻译留在客户端：原样轮询，把帧发上去（服务端只见到推力与转向）。
	# 0.0.6 口径：有现成 Human 源就沿用（保留底盘对应的键位翻译），没有就**新建**——
	# 客户端本地没车（或控制器被清）时 _local_source 绝不能是 null，否则一帧都发不出，
	# 表现就是"客户端什么都动不了，服务端车对着房主的鼠标转"。
	for c in host.sim.controllers:
		if _local_source == null and c.source is InputSources.Human:
			_local_source = c.source
		c.source = null
	if _local_source == null:
		_local_source = InputSources.Human.new()
	for a in host.sim.assemblies:
		if is_instance_valid(a):
			a.freeze = true
			a.collision_layer = 0
			a.collision_mask = 0
			# 本地尸体全部改挂**负数保留号段**（2026-12-29 审计）：net_id 是
			# 每进程独立的 _ready 自增，两端计数器互不相干——本地尸体的正数 id
			# 与服务端任一实体撞号时，PuppetWorld.apply 会把服务端那台车的
			# 位姿套到尸体上、还把它取消隐藏（"场上有两辆车"的真根因）。
			# 服务端 id 恒为正数，负号段永不进快照，撞号从此不可能。
			a.net_id = -(1 + host.sim.assemblies.find(a))
	host.sim.player_assembly = null
	# 本地冻结的玩家车是具尸体：真车由服务端快照的影子呈现，位置也不同
	# （服务端随机挑了出生点）。不藏掉的话场上有两辆一模一样的车，
	# 用户会盯错那辆——鼠标怎么动"它"都不转。
	if is_instance_valid(local_car):
		local_car.visible = false
	_rewire_signal_panel()
	print("[net] 观看模式：本地模拟已冻结，上传自带载具后等房主审批")


## 客户端：信号面板的**写路径**改成上行命令（面板一行不改，NETPLAY L5 口径）。
## 本地影子是冻结体，直接落笔毫无效果——改接线/⏻ 开关必须由服务端真车执行，
## 再随快照的接线同步（`_sync_overrides`）与模块状态回灌回来。
func _rewire_signal_panel() -> void:
	var sig = host.get("_signal")
	if sig == null:
		return
	# 回调挂在 SignalView 的 **panel** 上（signal_view.setup 的同款挂点）。
	# 直接赋给 sig 本体是静默失败：SignalView 是 RefCounted，没有这两个
	# 属性，SCRIPT ERROR 之后本地 _apply_override 照旧生效——改线/⏻
	# 全落在冻结尸体上，上行命令一次都发不出去（2026-12-29 测试报错实锤）。
	var panel = sig.get("panel")
	if panel == null:
		return
	panel.on_signal_apply = func(uid: int, port: String, src_uid: int, semantic: String) -> void:
		var seq := NetSession.send_command(Command.make(
			Command.T_SIGNAL_OVERRIDE, uid, port, src_uid, semantic))
		host._set_hint("还没连上服务器，改线没生效" if seq < 0
			else "接线已发出 #%d，等服务器回执" % seq)
	panel.on_module_enable = func(uid: int, on: bool) -> void:
		var seq := NetSession.send_command(Command.make(
			Command.T_MODULE_ENABLE, uid, "", -1, "on" if on else "off"))
		host._set_hint("还没连上服务器，开关没生效" if seq < 0
			else "开关已发出 #%d，等服务器回执" % seq)


func watch_step(delta: float) -> void:
	_client_join(delta)
	var frame: InputFrame = _local_source.poll(delta) if _local_source != null else null
	if frame != null:
		frame.mouse_world = host.get_global_mouse_position()
	if NetSession.poll_client(delta, frame) and _buffer != null:
		_buffer.push(NetSession.snapshot, Time.get_ticks_msec())
		Fx.apply_remote(NetSession.snapshot.get("effects", []))
	if NetSession.last_ack_seq != _ack_seen:
		_ack_seen = NetSession.last_ack_seq
		host._set_hint("命令 #%d：%s" % [_ack_seen, Command.reason(NetSession.last_ack_code)])
	if _buffer != null and _buffer.size() > 0:
		PuppetWorld.apply(host, _buffer.sample(Time.get_ticks_msec()))
	_track_my_body()
	_log_t += delta
	if _log_t >= 2.0:
		_log_t = 0.0
		# 上行aim 必须打**实际发出的那一帧**：_local_source 为 null / 帧没带瞄准点
		# 时这里显示"无"，而不是拿本机鼠标坐标充数——真机排障就靠这一行分辨
		# "客户端没发 aim"还是"服务端没写进车"。
		var aim_txt := "无源"
		if _local_source != null:
			aim_txt = ("无aim" if frame == null or not frame.has_aim()
				else str(frame.mouse_world))
		NetLog.v("[net] 客户端：快照 %d · 刚体 %d · 影子 %d · 未识别 %d · 发帧 %d · 上行aim=%s" % [
			NetSession.snapshots, NetSession.snapshot.get("bodies", []).size(),
			PuppetWorld.spawned, PuppetWorld.unknown,
			NetSession.tx_inputs, aim_txt])


func host_step(delta: float) -> void:
	var t := NetSession.poll_server(delta)
	for e in NetSession.take_commands():
		var cmd: Dictionary = e["cmd"]
		var code := apply_command(int(e["slot"]), cmd)
		NetSession.send_ack(String(e["key"]), int(cmd["seq"]), code)
	for e in NetSession.take_departures():
		_leave(int(e["slot"]))
		_pending.erase(String(e["key"]))
		_parts.erase(String(e["key"]))
		_joined.erase(String(e["key"]))  # 掉线重连要能重新走进件
	if NetSession.clients.size() != _log_clients:
		_log_clients = NetSession.clients.size()
		print("[net] 服务端：客户端 %d" % _log_clients)
	if t < 0:
		return
	var snap: Dictionary = PuppetWorld.capture(host)
	snap["effects"] = Fx.net_list()
	NetSession.broadcast(SnapshotCodec.encode(snap, t))


## 服务端链路诊断（F6 面板底部，半秒一刷）：每个联机玩家一行，把鼠标驾驶
## 的每一环都打出来——断在哪环一目了然。空串 = 没有联机玩家。
func diag_line() -> String:
	var out := ""
	for c in host.sim.controllers:
		if not (c.source is InputSources.Network) or (c.assemblies as Array).is_empty():
			continue
		var asm = c.assemblies[0]
		# 掉线回收/拒收析构后的控制器会短暂残留：读已释放对象直接报错
		if not is_instance_valid(asm):
			continue
		var core = asm.controller_module
		if core == null:
			core = asm.control_core()
		var f: InputFrame = NetSession.input_inbox.latest(int(c.slot), -1)
		var axes: Dictionary = asm.module_axes(core) if core != null else {}
		out += "\n槽位 %d：上行aim=%s · 落车aim=%s · 绑定=%d · 受控=%s · 转向轴=%.2f · 接线=%s" % [
			int(c.slot),
			str(f.mouse_world) if f.has_aim() else "无",
			str(asm.mouse_world),
			host.sim.players.slot_of_core(core) if core != null else -99,
			str(asm.controlled),
			float(axes.get("steer", 0.0)),
			("在" if asm.get_signal_override(core, &"turn") != null else "无")
				if core != null else "?"]
	return out


## 新连接到达：自带载具的进件**齐了且规则放行**才当场给车；
## 否则先回 {slot: -1}——客户端保持观看，等进件重试齐或房主在管理面板放行
## （放行走 approve()，hello 会补发）。
func join(key: String) -> Dictionary:
	if not _pending.has(key):
		return {"slot": -1}
	if not bool(_pending[key].get("auto", false)):
		return {"slot": -1}
	return _spawn_for(key)


func _leave(slot: int) -> void:
	# 0.0.6 `_net_leave` 口径：回收那台车与 hub，**并把核心从槽位表摘掉**
	# ——不摘的话绑定表里留悬空引用，重连的新车会撞上旧核心的幽灵绑定。
	for h in _hubs:
		if int(h.slot) != slot:
			continue
		if is_instance_valid(h.asm):
			host.sim.players.unbind_core(h.asm.controller_module)
			host.sim.assemblies.erase(h.asm)
			h.asm.queue_free()
		h.detach()
		_hubs.erase(h)
		break
	for c in host.sim.controllers:
		if int(c.slot) == slot:
			host.sim.controllers.erase(c)
			return


func _controller_of(slot: int):
	for c in host.sim.controllers:
		if int(c.slot) == slot:
			return c
	return null


func _module_by_uid(uid: int):
	for a in host.sim.assemblies:
		if not is_instance_valid(a):
			continue
		for m in a.modules:
			if int(m.uid) == uid:
				return m
	return null


func apply_command(slot: int, cmd: Dictionary) -> int:
	if cmd.get("type", -1) == Command.T_RESTART:
		host.get_tree().reload_current_scene()
		return Command.OK
	var ctrl = _controller_of(slot)
	if ctrl == null or ctrl.assemblies.is_empty():
		return Command.NO_VEHICLE
	var asm = ctrl.assemblies[0]
	if not is_instance_valid(asm):
		return Command.NO_VEHICLE
	match int(cmd.get("type", -1)):
		Command.T_SWITCH_CIWS:
			return Command.OK if asm.try_abilities(KEY_V) > 0 else Command.NO_TARGET
		Command.T_SWITCH_AA:
			return Command.OK if asm.try_abilities(KEY_X) > 0 else Command.NO_TARGET
		Command.T_REPAIR:
			return Command.OK if host._repair_first_module(asm) else Command.NO_TARGET
		Command.T_BREAK_WRECK:
			return Command.OK if host._hurt_first_module(asm) else Command.NO_TARGET
		Command.T_SIGNAL_OVERRIDE:
			return _apply_signal(asm, cmd)
		Command.T_MODULE_ENABLE:
			return _apply_module_enable(asm, cmd)
	return Command.BAD_CMD


## 模块开关命令归属校验：目标模块必须在这台车自己的逻辑树里（与接线同口径）。
func _apply_module_enable(asm, cmd: Dictionary) -> int:
	var core = asm.controller_module
	if core == null:
		return Command.NOT_OWNED
	var m = _module_by_uid(int(cmd.get("uid", -1)))
	if m == null or not is_instance_valid(m.assembly) or m.assembly.signal_source(m) != core:
		return Command.NO_TARGET
	var on := String(cmd.get("semantic", "")) != "off"
	m.assembly.set_module_halted(int(cmd.get("uid", -1)), not on)
	return Command.OK


## 接线命令归属校验：目标模块与源模块都必须在这台车自己的逻辑树里。
func _apply_signal(asm, cmd: Dictionary) -> int:
	var core = asm.controller_module
	if core == null:
		return Command.NOT_OWNED
	var m = _module_by_uid(int(cmd.get("uid", -1)))
	if m == null or not is_instance_valid(m.assembly) or m.assembly.signal_source(m) != core:
		return Command.NO_TARGET
	var src_uid := int(cmd.get("src_uid", -1))
	var src = null
	if src_uid >= 0:
		src = _module_by_uid(src_uid)
		if src == null or not is_instance_valid(src.assembly) or src.assembly.signal_source(src) != core:
			return Command.NOT_OWNED
	var port := String(cmd.get("port", ""))
	var sem := String(cmd.get("semantic", ""))
	if src_uid < 0:
		port = ""
		sem = ""
	asm.set_signal_override(m, StringName(port), src, StringName(sem))
	return Command.OK


## 客户端 A 类交互 → 命令，不在本地执行。
func client_key(event: InputEventKey) -> bool:
	var t := -1
	match event.physical_keycode:
		KEY_V:
			t = Command.T_SWITCH_CIWS
		KEY_X:
			t = Command.T_SWITCH_AA
		KEY_Y:
			t = Command.T_REPAIR
		KEY_H:
			t = Command.T_BREAK_WRECK
		KEY_ENTER, KEY_KP_ENTER:
			t = Command.T_RESTART
	if t < 0:
		return false
	var seq := NetSession.send_command(Command.make(t))
	host._set_hint("还没连上服务器，命令没发出去" if seq < 0
		else "命令已发出 #%d（%s），等服务器回执" % [seq, Command.type_name(t)])
	return true


func _track_my_body() -> void:
	if NetSession.my_net_id < 0:
		_my_body = null
		host.sim.player_assembly = null
		return
	if is_instance_valid(_my_body) and int(_my_body.net_id) == NetSession.my_net_id:
		return
	_my_body = null
	for a in host.sim.assemblies:
		if is_instance_valid(a) and int(a.net_id) == NetSession.my_net_id:
			_my_body = a
			a.controlled = true
			host.sim.player_assembly = a
			host._build_camera(a.global_position)
			_join_state = "approved"
			_join_text = "已进场：自己的载具 #%d（槽位 %d）" % [
				NetSession.my_net_id, NetSession.my_slot]
			print("[net] 客户端：认领自己的载具 net_id %d（槽位 %d）" % [
				NetSession.my_net_id, NetSession.my_slot])
			return


# ================================================================ 客户端 · 自带载具进件

## 客户端：上传自带载具 → 等审批（或拒绝）。每帧从 watch_step 调。
func _client_join(delta: float) -> void:
	if _join_state == "":
		_begin_join()
	if _join_state in ["", "approved", "denied", "too_big"]:
		return
	if not NetSession.join_denied.is_empty():
		_join_state = "denied"
		_join_text = "房主拒绝了接入：%s" % NetSession.join_denied
		print("[net] %s" % _join_text)
		return
	if NetSession.my_net_id >= 0:
		return  # hello 已到，_track_my_body 会置 approved
	_join_retry -= delta
	if _join_retry > 0.0:
		return
	_join_retry = 1.0
	if NetSession.send_join_chunks(_join_chunks) > 0:
		var what := String(BuildFile.selected)
		_join_state = "waiting"
		_join_text = ("自带载具「%s」已上传，等待房主审批…" % what) \
			if not what.is_empty() else "申请进场…"


## 客户端：把自己选的载具打包成进件载荷（build 全文 + 引用到的锻造件定义）。
## 没选车 = build 为 null（房主给出厂链路的车），照样要发——申请接入本身也是进件。
func _begin_join() -> void:
	var name := String(BuildFile.selected)
	var data := {"name": name, "build": null, "forged": {}}
	if not name.is_empty() and BuildFile.exists(name):
		var parsed = JSON.parse_string(ContentResolver.read_text(BuildFile.rel_path(name)))
		if parsed is Dictionary:
			data["build"] = parsed
			# 引用到的锻造件逐个带上：房主没有这些文件，注册进内存才烘得出这辆车
			var forged: Dictionary = data["forged"]
			for m in parsed.get("modules", []):
				if not (m is Dictionary):
					continue
				var mid := String(m.get("module", ""))
				if not mid.begins_with("forged:"):
					continue
				var fname := mid.trim_prefix("forged:")
				if forged.has(fname):
					continue
				var txt := ContentResolver.read_text(
					ModuleDefs.MODULES_DIR.path_join("%s.json" % fname))
				var fdef = JSON.parse_string(txt) if not txt.is_empty() else null
				forged[fname] = fdef if fdef is Dictionary else {}
	_join_chunks = JoinProto.split_payload(JSON.stringify(data))
	if _join_chunks.is_empty():
		_join_state = "too_big"
		_join_text = "载具数据超过 %.0fKB，服务端拒收" % [
			JoinProto.MAX_CHUNKS * JoinProto.CHUNK_MAX / 1024.0]
		print("[net] %s" % _join_text)
	else:
		# 关键：推进状态。停在 "" 会让 _client_join 每帧 return，永远发不出去
		_join_state = "uploading"


# ================================================================ 服务端 · 审批与生成

## 房主：收到进件分块 → 重装 → 齐了就登记请求（算统计、过规则）。
func _on_join_frame(key: String, buf: PackedByteArray) -> void:
	var r := JoinProto.decode_req(buf)
	if not r["ok"]:
		return
	var total := int(r["total"])
	var idx := int(r["index"])
	var parts: Dictionary = _parts.get(key, {})
	if parts.is_empty() or int(parts.get("total", -1)) != total:
		parts = {"total": total, "got": {}}
	var got: Dictionary = parts["got"]
	if got.has(idx):
		return  # 重发块，已收过
	got[idx] = r["payload"]
	_parts[key] = parts
	if got.size() < total:
		return
	_parts.erase(key)
	var payload := PackedByteArray()
	for i in total:
		payload.append_array(got[i])
	_register_request(key, payload)


## 房主：进件齐了。注册锻造件进内存 → 算统计 → 过规则：
## 放行（自动）标记 auto，客户端第一个心跳到达或已在场就给车；否则进待审批队列。
func _register_request(key: String, payload: PackedByteArray) -> void:
	# 客户端每 1s 重发全部分块：已进场或已在待审批队列的，重发一律忽略。
	if _joined.has(key):
		return
	if _pending.has(key):
		return
	var parsed = JSON.parse_string(payload.get_string_from_utf8())
	if not (parsed is Dictionary) or not (parsed.get("forged", {}) is Dictionary):
		NetSession.send_join_deny(key, "载具数据不是合法 JSON")
		return
	var data: Dictionary = parsed
	var req := {
		"name": String(data.get("name", "")),
		"build": data.get("build", null),
		"forged": data["forged"],
		"token": "t%d" % (_token_seq + 1),
	}
	var ingested: Variant = _ingest_forged(req)
	if not (ingested is Dictionary):
		NetSession.send_join_deny(key, String(ingested))
		print("[net] %s 进件被拒：%s" % [key, String(ingested)])
		return
	req["prefab_json"] = ingested
	var b0 = req.get("build", null)
	if not (b0 is Dictionary and not (b0 as Dictionary).is_empty()) \
			and (req["forged"] as Dictionary).is_empty():
		# 零自定义内容：没带车，申请的就是房主出厂链路的车——审批管的是
		# "注入新内容"的进件，这个没什么可审的，直接上场（0.0.6 行为）。
		# auto 同样置位：当场没赶上的（心跳未到），join() 兜底也放行
		req["auto"] = true
		_pending[key] = req
		print("[net] %s 申请进场（无自带载具）→ 出厂车直接给" % key)
		if NetSession.clients.has(key):
			_spawn_for(key)
		return
	req["stats"] = _stats_of(ingested)
	_pending[key] = req  # 先登记再裁决：_spawn_for 从 _pending 取请求
	var verdict := HostRules.verdict(req["stats"])
	if verdict.is_empty() and bool(req.get("violated", false)) \
			and HostRules.param_mode == "deny":
		# 数值越界已被钳回边界（稳定性底线），但房主要知情确认这一台
		verdict = "参数越界（已压回合法区间），等房主确认"
	if verdict.is_empty():
		req["auto"] = true
		print("[net] %s 自带载具「%s」规则放行（%s）" % [
			key, req["name"], _stats_line(req["stats"])])
		if NetSession.clients.has(key):
			_spawn_for(key)  # 客户端已心跳过：当场给车
	else:
		print("[net] %s 自带载具「%s」待审批：%s" % [key, req["name"], verdict])


## 房主：注册上传的锻造件（内存，id 加 token 命名空间防撞）+ 重写 build 里的
## 锻造 id。返回重写后的 build 字典（或 {} = 没带车，走出厂链路）；
## 失败返回一句给人看的原因（调用方据此拒绝）。
##
## 引用分两档裁决（2026-12-28）：
##   * **代码引用**（ability 的 type 字符串）——注册时严格验，认不出整条拒：
##     代码不同步，落到类的才是引擎相同，否则就是"缺能力的车静默进场"。
##   * **数据引用**（弹种 bullet / 继承 base）——先按**本包 idmap** 重写成
##     token id（客户端的炮引用同包上传的自定义弹是合法操作），注册完再验
##     validate_ballistic_refs：core 弹种或同包弹种凑得齐就放行，凑不齐才拒。
func _ingest_forged(req: Dictionary) -> Variant:
	var token := String(req["token"])
	_token_seq += 1
	# idmap 先于一切注册算好：零件之间互相引用（base / bullet）靠它重写
	var idmap: Dictionary = {}
	for fname in req["forged"]:
		idmap[String(fname)] = "forged:%s_%s" % [token, String(fname)]
	# 第一段：拆包装 + 数据引用重写（在注册前改，注册时存进去的就是改完的）
	for fname in req["forged"]:
		var e = req["forged"][fname]
		# 允许整文件包一层 {"modules":[…]}：与锻造间落盘格式同形
		if e is Dictionary and e.get("modules") is Array \
				and not (e["modules"] as Array).is_empty():
			e = (e["modules"] as Array)[0]
		if not (e is Dictionary) or (e as Dictionary).is_empty():
			return "锻造件 %s 不是合法 JSON" % String(fname)
		_rewrite_refs(e, idmap)
		req["forged"][fname] = e
	# 第二段：数值护栏（防君子不防小人——只碰引擎认识的字段键）。
	# clamp/deny 都把越界值钳回边界（稳定性底线，物理不许炸）；
	# 差别在 deny 会记下越界，让请求进待审批由房主确认。off = 不查。
	var bad := PackedStringArray()
	if HostRules.param_mode != "off":
		for fname in req["forged"]:
			_apply_param_limits(req["forged"][fname], bad)
	if not bad.is_empty():
		req["violated"] = true
		print("[net] 参数越界已钳回：%s" % "；".join(bad))
	# 第三段：注册（严格验代码引用）
	for fname in req["forged"]:
		var err := ModuleDefs.register_runtime(StringName(idmap[String(fname)]),
			req["forged"][fname])
		if not err.is_empty():
			return "锻造件 %s 注册失败：%s" % [String(fname), err]
	# 第四段：数据引用最终裁决——凑不齐才拒，凑得齐的已经重写到位
	for fname in req["forged"]:
		var err := ModuleDefs.validate_ballistic_refs(req["forged"][fname])
		if not err.is_empty():
			return "锻造件 %s：%s" % [String(fname), err]
	var b = req.get("build", null)
	if not (b is Dictionary) or (b as Dictionary).is_empty():
		return {}
	var rewritten: Dictionary = (b as Dictionary).duplicate(true)
	for m in rewritten.get("modules", []):
		if not (m is Dictionary):
			continue
		var mid := String(m.get("module", ""))
		if not mid.begins_with("forged:"):
			continue
		var new_id: String = idmap.get(mid.trim_prefix("forged:"), "")
		if new_id.is_empty():
			return "build 引用了没上传的锻造件 %s" % mid.trim_prefix("forged:")
		m["module"] = new_id
	# overrides 是对已知模块的参数覆盖，字段全在引擎字段表里——全查
	if HostRules.param_mode != "off":
		var before := bad.size()
		for m in rewritten.get("modules", []):
			if not (m is Dictionary):
				continue
			var ovs = m.get("overrides", {})
			if ovs is Dictionary and not (ovs as Dictionary).is_empty():
				_apply_param_limits(ovs, bad)
		if bad.size() > before:
			req["violated"] = true
			print("[net] overrides 参数越界已钳回：%s" % "；".join(
				bad.slice(before)))
	return rewritten


## 数值护栏：把 target（锻造件条目或 overrides 覆盖段）里**引擎认识的数值键**
## 钳回合法区间，越界的记进 bad。clamp/deny 模式都钳（稳定性底线：物理不许炸），
## 区别只在 deny 会把请求推进待审批。不认识的键原样保留——那可能是新模块
## 自己的参数，服务端没有区间可设。abilities / ability 覆盖段里的同名键
## （冷却、散布、弹速、激光 dps……）一并管。
func _apply_param_limits(target: Dictionary, bad: PackedStringArray) -> void:
	for key in HostRules.PARAM_LIMITS:
		var lim: Array = HostRules.PARAM_LIMITS[key]
		var v = target.get(key, null)
		if not ((v is float or v is int) and not (v is bool)):
			continue
		var f := float(v)
		var c := clampf(f, float(lim[0]), float(lim[1]))
		if is_equal_approx(f, c):
			continue
		bad.append("%s=%s（合法 %s~%s）" % [key, _fmt(f), _fmt(lim[0]), _fmt(lim[1])])
		target[key] = c
	for arrkey in ["abilities", "ability"]:
		var arr = target.get(arrkey, [])
		if not (arr is Array):
			continue
		for a in arr:
			if a is Dictionary:
				_apply_param_limits(a, bad)


static func _fmt(f: float) -> String:
	return String.num(f, 4)


## 把条目里的**数据引用**按 idmap 重写成 token id：
##   * `base`（继承同包另一件）
##   * abilities / ability 覆盖段里的弹种键（bullet / payload …；
##     bullet_aa/bullet_direct/bullet_air 已退役 2026-12-31）
## 只动 `forged:` 开头的引用——core: 弹种是服务端自有的，原样保留。
func _rewrite_refs(e: Dictionary, idmap: Dictionary) -> void:
	var base := String(e.get("base", ""))
	if base.begins_with("forged:") and idmap.has(base.trim_prefix("forged:")):
		e["base"] = idmap[base.trim_prefix("forged:")]
	var bullets := ["bullet", "bullet_def", "payload"]
	for key in ["abilities", "ability"]:
		var arr = e.get(key, [])
		if not (arr is Array):
			continue
		for a in arr:
			if not (a is Dictionary):
				continue
			for bk in bullets:
				var v = a.get(bk, null)
				if v is String and String(v).begins_with("forged:") \
						and idmap.has(String(v).trim_prefix("forged:")):
					a[bk] = idmap[String(v).trim_prefix("forged:")]


## 房主：从（重写后的）build 算统计——模块数、总面积、总血量、总质量、
## 逐模块血量清单。数据源是**上传的那份 JSON**（经内存注册的 def），
## 不是房主本地的同名件。
func _stats_of(build: Dictionary) -> Dictionary:
	var n := 0
	var area := 0.0
	var hp := 0.0
	var mass := 0.0
	var list: Array = []
	for m in build.get("modules", []):
		if not (m is Dictionary):
			continue
		var def = ModuleDefs.get_module(
			StringName(String(m.get("module", ""))),
			m.get("overrides", {}), Types.Faction.PLAYER,
			BuildFile._mirror_of(m))
		if def == null:
			continue
		n += 1
		area += def.area()
		hp += def.hp
		mass += def.mass
		if list.size() < 40:
			list.append({"label": _short_id(def.id), "hp": def.hp})
	return {"modules": n, "area": area, "hp": hp, "mass": mass, "list": list}


static func _short_id(id) -> String:
	return String(id).trim_prefix("core:").trim_prefix("forged:")


static func _stats_line(stats: Dictionary) -> String:
	return "%d 模块 · 面积 %.0f · 血量 %.0f · 质量 %.1f" % [
		int(stats.get("modules", 0)), float(stats.get("area", 0.0)),
		float(stats.get("hp", 0.0)), float(stats.get("mass", 0.0))]


## 房主：给 key 对应的客户端烘车并进场。请求里带车就用上传的（锻造件已注册、
## id 已重写），没带走出厂链路；**批准即落盘** temporary 留档（失败不影响进场）。
func _spawn_for(key: String) -> Dictionary:
	var req: Dictionary = _pending.get(key, {})
	_pending.erase(key)
	var prefab := {}
	var veh_name := ""
	if req.is_empty():
		prefab = host.factory_net_prefab()
	else:
		veh_name = String(req.get("name", ""))
		var pj = req.get("prefab_json", {})
		if pj is Dictionary and not (pj as Dictionary).is_empty():
			prefab = BuildFile.from_parsed(pj, Types.Faction.PLAYER,
				"客户端「%s」上传的载具" % veh_name)
			if prefab.is_empty():
				var why := "载具「%s」在服务端烘不出来（模块缺失或不合法）" % veh_name
				print("[net] %s：%s，已拒绝" % [key, why])
				NetSession.send_join_deny(key, why)
				return {"slot": -1}
		else:
			prefab = host.factory_net_prefab()
		var b_save = req.get("build", null)
		var f_save: Dictionary = req.get("forged", {})
		if (b_save is Dictionary and not (b_save as Dictionary).is_empty()) \
				or not f_save.is_empty():
			# temporary 只留档真带数据的批准件；出厂车没东西可存
			var err := JoinStore.save_approved(String(req.get("token", key)),
				veh_name, b_save, f_save)
			if not err.is_empty():
				push_warning("[join] 留档失败：%s" % err)
	if prefab.is_empty() or prefab.get("specs", []).is_empty():
		NetSession.send_join_deny(key, "没有可用的出场车（出厂链路也失败了）")
		return {"slot": -1}
	var asm = host.sim.bake.spawn_component(prefab["specs"])
	if asm == null:
		NetSession.send_join_deny(key, "装配体烘焙失败")
		return {"slot": -1}
	var hi := int(prefab.get("hull_index", 0))
	if hi < 0 or hi >= asm.modules.size():
		hi = 0
	asm.controller_module = asm.modules[hi]
	# 出生点放不下（关卡没标记 / 30 次随机点全部重叠）→ 按原因拒收并提示
	# 客户端。车还没给身份（hub 未开、hello 未发），就地析构烘好的装配体，
	# 不留半截状态。
	var deny_why := _place_at_spawn(asm)
	if not deny_why.is_empty():
		print("[net] %s：%s，已拒绝" % [key, deny_why])
		NetSession.send_join_deny(key, deny_why)
		asm.queue_free()
		return {"slot": -1}
	if host.sim.player_assembly == null:
		host.sim.player_assembly = asm
	# 0.0.6 `_net_join` 口径：走 `_open_hub` 给身份——领槽位、建控制器、
	# **当场绑核心**、登记 hub，不再绕开 PlayerHub 自己拼（引擎层早移植了，
	# 视图层却一直没用它：单机 P1 与每个联机客户端在 0.0.6 走的是同一个函数）。
	var src := InputSources.Network.new()
	src.inbox = NetSession.input_inbox
	src.body = asm
	var hub = _open_hub(asm, src, "远端 %s" % key)
	# 注意：`_open_hub` 里面才发槽位，所以 src.slot 只能开完再补（0.0.6 原注）
	src.slot = int(hub.slot)
	# 关键：回填传输层的 slot 记录。注册发生在进件到达那一刻（当时还没车，
	# slot=-1），不回填的话服务端从此把这台客户端的所有输入帧当无名包丢弃
	# ——表现就是"客户端的车动不了、按键无反应"。
	if NetSession.clients.has(key):
		NetSession.clients[key]["slot"] = int(hub.slot)
	host._apply_prefab_wiring(prefab, asm)
	# hello = 放行凭证。这里显式下发：审批路径不走 on_arrival，也能当场给车
	NetSession.send_hello(key, int(hub.slot), asm.net_id)
	print("[net] 新玩家 %s → 槽位 %d · 载具 #%d（自带「%s」）" % [
		key, int(hub.slot), asm.net_id,
		veh_name if not veh_name.is_empty() else "出厂链路"])
	_joined[key] = true  # 进件去重：从现在起这个 key 的重发全部忽略
	return {"slot": int(hub.slot), "net_id": asm.net_id}


## 0.0.6 `_open_hub` 的移植（engine/sim/input/player_hub.gd 的身份层）：
## 给一台烘好的装配体开玩家身份——领槽位、建控制器、绑核心、登记 hub。
## 核心 ↔ 槽位的绑定与给车**同帧**发生：默认输入沿逻辑树找到写入者核心，
## 再取这颗核心的槽位帧；绑晚了/绑漏了，鼠标驾驶的 aim 默认链就整条失效。
func _open_hub(asm, source, display_name: String):
	var hub = PlayerHubScript.new()
	hub.display_name = display_name
	hub.source = source
	hub.asm = asm
	# 服务端不为远端玩家建相机（0.0.6 远端 hub 的相机同样是禁用态）
	hub.camera = null
	hub.slot = host.sim.players.claim_slot()
	var ctrl := ControllerScript.new()
	ctrl.slot = hub.slot
	ctrl.players = host.sim.players
	ctrl.source = source
	ctrl.assemblies = [asm]
	host.sim.controllers.append(ctrl)
	hub.controller = ctrl
	host.sim.players.bind_core(asm.controller_module, hub.slot)
	if not host.sim.assemblies.has(asm):
		host.sim.assemblies.append(asm)
	hub.is_local = false
	_hubs.append(hub)
	print("[net] [hub] %s slot=%d 装配体=有" % [display_name, hub.slot])
	return hub


## 服务端：在场远端玩家的 hub（0.0.6 L1 口径：hub=身份，车可毁可换，身份不灭）。
var _hubs: Array = []


## 房主：新车放去玩家出生点（2026-12-29 用户口径）：
## 取标记矩形内的**随机一点**，把载具的框放进去；框与其它载具/墙/斜坡等
## 重叠就再取一次随机点，**同一标记最多试 30 次**；全部标记都试完仍放不下
## → 返回拒绝原因，调用方拒收进件并提示客户端「你选用的载具太大了」。
## 关卡压根没有标记 → 同样拒绝（原因不同）：静默乱放正是出生点 bug 的根源。
## 采样区按标记矩形内缩车的半宽/半高——保证整车框落在标记里。
## 返回 "" = 已落位；非空 = 给客户端看的拒绝原因。
func _place_at_spawn(asm) -> String:
	# 出生标记挂在 sim 下（level_loader 的 host = sim），**不在** arena_view 的
	# 直接子节点里——必须递归扫整棵子树，否则 spots 恒为空、车永远留原地
	# （2026-12-29 真机日志实锤：dock_demo 有 player_spawn 区块，但从未打出
	# 「新玩家出生点」这行，即此处一直静默 return）。
	var spots: Array = []
	_collect_spawns(host, spots)
	if spots.is_empty():
		push_warning("[net] 关卡里没有 player 出生标记，载具留在烘焙原位")
		return "当前关卡没有玩家出生标记，无法进场"
	spots.shuffle()
	# 载具框：矩形近似（模块最远安装位 + 余量），比圆更贴真车
	var ext := Vector2(24.0, 24.0)
	for m in asm.modules:
		if is_instance_valid(m):
			var o: Vector2 = m.local_xform.origin
			ext = Vector2(maxf(ext.x, absf(o.x) + 24.0),
				maxf(ext.y, absf(o.y) + 24.0))
	var space: PhysicsDirectSpaceState2D = host.get_world_2d().direct_space_state
	var box := RectangleShape2D.new()
	box.size = ext * 2.0
	var q := PhysicsShapeQueryParameters2D.new()
	q.shape = box
	q.collision_mask = Types.LAYER_NATURE | Types.LAYER_ARTIFACT | Types.LAYER_TERRAIN
	q.exclude = [asm.get_rid()]
	var tries := 0
	for marker in spots:
		if not is_instance_valid(marker):
			continue
		# 标记节点站在矩形中心，可视矩形以其为中心铺开 → 全局矩形由此推出
		var rect: Rect2 = (marker.rect as Rect2)
		var inner: Rect2 = Rect2(marker.global_position - rect.size * 0.5,
			rect.size).grow(-maxf(ext.x, ext.y))
		# 内缩后没有正面积 = 这台车比标记还大，这个标记必放不下
		if inner.size.x <= 0.0 or inner.size.y <= 0.0:
			continue
		for i in 30:
			tries += 1
			var p: Vector2 = inner.position + Vector2(
				randf() * inner.size.x, randf() * inner.size.y)
			q.transform = Transform2D(0.0, p)
			if space.intersect_shape(q, 8).is_empty():
				asm.global_position = p
				NetLog.v("[net] 新玩家出生点 (%.0f, %.0f) · 标记 %d · 第 %d 次尝试落定 · 框 %.0fx%.0f"
					% [p.x, p.y, spots.size(), i + 1, ext.x * 2.0, ext.y * 2.0])
				return ""
	print("[net] 出生点放不下：框 %.0fx%.0f · %d 个标记各试 30 次全部重叠"
		% [ext.x * 2.0, ext.y * 2.0, spots.size()])
	return "你选用的载具太大了，出生点无法容纳"


## 递归收集子树里全部 player 出生标记**节点**（要拿 rect 采样，坐标不够——
## 标记在 sim 下，层级不定，只认 `spawn_tag` 属性——PlayerSpawnNature 的约定）。
func _collect_spawns(node: Node, out: Array) -> void:
	for n in node.get_children():
		if not is_instance_valid(n):
			continue
		if n is Node2D:
			var t = n.get("spawn_tag")
			if t is String and t == "player":
				out.append(n)
		_collect_spawns(n, out)


## 房主：手动放行（管理面板按钮）。"" = 成功，否则是给人看的原因。
func approve(key: String) -> String:
	if not _pending.has(key):
		return "没有这个请求（可能已处理，或客户端已掉线）"
	var r := _spawn_for(key)
	if int(r.get("slot", -1)) < 0:
		return "生成失败（数据问题，客户端已收到拒绝原因）"
	return ""


## 房主：拒绝（管理面板按钮）。客户端收到原因后停止重发。
func deny(key: String) -> void:
	_pending.erase(key)
	_parts.erase(key)
	NetSession.send_join_deny(key, "房主拒绝了你的接入请求")


## 管理面板：待审批请求摘要 [{key, name, modules, area, hp, mass, list}]
func pending_summary() -> Array:
	var out: Array = []
	for key in _pending:
		var req: Dictionary = _pending[key]
		var st: Dictionary = req.get("stats", {})
		out.append({"key": String(key), "name": String(req.get("name", "")),
			"modules": int(st.get("modules", 0)),
			"area": float(st.get("area", 0.0)),
			"hp": float(st.get("hp", 0.0)),
			"mass": float(st.get("mass", 0.0)),
			"violated": bool(req.get("violated", false)),
			"list": st.get("list", [])})
	return out


## 管理面板：在玩玩家摘要 [{slot, net_id, modules, local}]
func players_summary() -> Array:
	var out: Array = []
	if host == null or host.sim == null:
		return out
	for c in host.sim.controllers:
		if c.assemblies.is_empty() or not is_instance_valid(c.assemblies[0]):
			continue
		var asm = c.assemblies[0]
		out.append({"slot": int(c.slot), "net_id": int(asm.net_id),
			"modules": asm.modules.size(),
			"local": not (c.source is InputSources.Network)})
	return out


## 状态条用：客户端进件状态一句话（空 = 没在等）。
func client_join_status() -> String:
	return _join_text
