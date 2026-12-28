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

var host = null
var watch := false
var _buffer = null
var _my_body = null
var _local_source = null
var _ack_seen := 0
var _log_t := 0.0
var _log_clients := -1


func setup(h) -> void:
	host = h


## 摆场完成后调用：服务端挂内容通道与命令归属，两端都挂状态条。
func start() -> void:
	if NetSession.mode == NetSession.HOST:
		NetSession.on_arrival = Callable(self, "join")
		host.add_child(ContentHostScript.new())
	if NetSession.mode != NetSession.SOLO:
		host.add_child(NetOverlayScript.new())
		print("[net] 角色 = %s · 端口 %d" % [NetSession.mode_name(), NetSession.port])


func stop() -> void:
	NetSession.stop()
	watch = false
	_buffer = null
	_my_body = null
	_local_source = null


## 客户端进场：冻结本地模拟，只留快照投影；本机键位轮询帧照常上行。
func enter_watch() -> void:
	watch = true
	_buffer = SnapshotBuffer.new()
	for c in host.sim.controllers:
		if c.source is InputSources.Human:
			_local_source = c.source
		c.source = null
	for a in host.sim.assemblies:
		if is_instance_valid(a):
			a.freeze = true
			a.collision_layer = 0
			a.collision_mask = 0
	host.sim.player_assembly = null
	print("[net] 观看模式：本地模拟已冻结，等服务器快照与 hello")


func watch_step(delta: float) -> void:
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
		print("[net] 客户端：快照 %d · 刚体 %d · 影子 %d · 未识别 %d" % [
			NetSession.snapshots, NetSession.snapshot.get("bodies", []).size(),
			PuppetWorld.spawned, PuppetWorld.unknown])


func host_step(delta: float) -> void:
	var t := NetSession.poll_server(delta)
	for e in NetSession.take_commands():
		var cmd: Dictionary = e["cmd"]
		var code := apply_command(int(e["slot"]), cmd)
		NetSession.send_ack(String(e["key"]), int(cmd["seq"]), code)
	for e in NetSession.take_departures():
		_leave(int(e["slot"]))
	if NetSession.clients.size() != _log_clients:
		_log_clients = NetSession.clients.size()
		print("[net] 服务端：客户端 %d" % _log_clients)
	if t < 0:
		return
	var snap: Dictionary = PuppetWorld.capture(host)
	snap["effects"] = Fx.net_list()
	NetSession.broadcast(SnapshotCodec.encode(snap, t))


## 新连接到达：按本机玩家同一份 prefab 再烘一台车，挂 Network 输入源，
## 把 {slot, net_id} 交回传输层下发 hello。
func join(key: String) -> Dictionary:
	var prefab: Dictionary = host.net_player_prefab()
	if prefab.is_empty() or prefab.get("specs", []).is_empty():
		return {"slot": -1}
	var asm = host.sim.bake.spawn_component(prefab["specs"])
	if asm == null:
		return {"slot": -1}
	var hi := int(prefab.get("hull_index", 0))
	if hi < 0 or hi >= asm.modules.size():
		hi = 0
	asm.controller_module = asm.modules[hi]
	if not host.sim.assemblies.has(asm):
		host.sim.assemblies.append(asm)
	if host.sim.player_assembly == null:
		host.sim.player_assembly = asm
	var src := InputSources.Network.new()
	src.inbox = NetSession.input_inbox
	src.body = asm
	var ctrl := ControllerScript.new()
	ctrl.slot = host.sim.players.claim_slot()
	ctrl.players = host.sim.players
	ctrl.source = src
	ctrl.assemblies = [asm]
	src.slot = ctrl.slot
	host.sim.controllers.append(ctrl)
	host._apply_prefab_wiring(prefab, asm)
	print("[net] 新玩家 %s → 槽位 %d · 载具 #%d" % [key, ctrl.slot, asm.net_id])
	return {"slot": ctrl.slot, "net_id": asm.net_id}


func _leave(slot: int) -> void:
	for c in host.sim.controllers:
		if int(c.slot) == slot:
			for a in c.assemblies:
				if is_instance_valid(a):
					host.sim.assemblies.erase(a)
					a.queue_free()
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
	return Command.BAD_CMD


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
			print("[net] 客户端：认领自己的载具 net_id %d（槽位 %d）" % [
				NetSession.my_net_id, NetSession.my_slot])
			return
