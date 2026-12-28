extends "res://tools/tests/test_kit.gd"

## 【测试工装 · 不属于引擎】v0.0.5 联机栈回归（从 0.0.6 搬运后适配新分层）。
##
## 覆盖：内容同步协议、命令/快照编解码、插值缓冲、PuppetWorld 捕获/套用/影子体、
## NetplayView 的 join / 命令裁决 / 客户端按键 / 快照广播、联机入口与内容主机组件。
##
## 用法：godot --headless --path . res://tools/tests/netplay_unit.tscn

const NetSession = preload("res://engine/net/session/net_session.gd")
const Command = preload("res://engine/net/session/command.gd")
const SnapshotCodec = preload("res://engine/net/session/snapshot_codec.gd")
const SnapshotBuffer = preload("res://engine/net/session/snapshot_buffer.gd")
const PuppetWorld = preload("res://engine/net/view/puppet_world.gd")
const ContentProtocol = preload("res://engine/net/content/content_protocol.gd")
const ContentHostScript = preload("res://engine/net/content/content_host.gd")
const ContentClient = preload("res://engine/net/content/content_client.gd")
const NetOverlayScript = preload("res://engine/net/view/net_overlay.gd")
const NetplayViewScript = preload("res://game/scenes/netplay_view.gd")
const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const LobbyScene = preload("res://engine/net/lobby/lobby.tscn")


func _ready() -> void:
	_tag = "netplay"
	NetSession.stop()
	ContentResolver.set_level_file("")
	ContentResolver.set_session_root("")
	await _t_protocol()
	await _t_codecs()
	_t_buffer()
	await _t_puppet()
	await _t_netplay_view()
	_t_entries()
	NetSession.stop()
	await _finish()


func _t_protocol() -> void:
	var w := ContentProtocol.welcome("fp-1", [{"name": "data/levels.json", "size": 12}])
	var dw := ContentProtocol.decode_welcome(ContentProtocol.take(w)["messages"][0]["body"])
	_check(bool(dw.get("ok", false)) and String(dw.get("fingerprint", "")) == "fp-1",
		"内容协议 WELCOME 往返")
	var rq := ContentProtocol.request(2, 4096)
	var dr := ContentProtocol.decode_request(ContentProtocol.take(rq)["messages"][0]["body"])
	_check(int(dr.get("index", -1)) == 2 and int(dr.get("offset", -1)) == 4096,
		"内容协议 REQUEST 往返")
	var ck := ContentProtocol.chunk(1, 0, PackedByteArray([1, 2, 3]), true)
	var dc := ContentProtocol.decode_chunk(ContentProtocol.take(ck)["messages"][0]["body"])
	_check(dc["data"] == PackedByteArray([1, 2, 3]) and bool(dc.get("last", false)),
		"内容协议 CHUNK 分块与末包标记")
	var er := ContentProtocol.error(ContentProtocol.E_NO_FILE, "缺失")
	var de := ContentProtocol.decode_error(ContentProtocol.take(er)["messages"][0]["body"])
	_check(int(de.get("code", 0)) == ContentProtocol.E_NO_FILE, "内容协议 ERROR 往返")
	var bad := w.duplicate()
	bad[0] = 0
	_check(ContentProtocol.take(bad)["messages"].is_empty(), "内容协议坏魔数拒收")
	_check(ContentProtocol.take(w.slice(0, 6))["messages"].is_empty(), "内容协议截断包拒收")


func _t_codecs() -> void:
	var cmd := Command.make(Command.T_SIGNAL_OVERRIDE, 17, "in", 23, "default")
	var dc := Command.decode(Command.encode(cmd))
	var c: Dictionary = dc["cmd"]
	_check(bool(dc.get("ok", false)) and int(c.get("uid", -1)) == 17
		and String(c.get("port", "")) == "in" and int(c.get("src_uid", -1)) == 23,
		"命令编解码往返")
	var h := Command.decode_hello(Command.encode_hello(3, 42))
	_check(int(h.get("slot", -1)) == 3 and int(h.get("net_id", -1)) == 42,
		"HELLO 槽位与载具号往返")
	var snap := {"bodies": [{"id": 7, "pos": Vector2(12.5, -3.0), "rot": 0.5,
		"vel": Vector2.ZERO, "modules": [{"uid": 9, "hp": 40.0, "state": 1}],
		"ov": []}], "effects": []}
	var ds := SnapshotCodec.decode(SnapshotCodec.encode(snap, 5))
	var b: Dictionary = ds["bodies"][0]
	_check(int(b["id"]) == 7 and (b["pos"] as Vector2).distance_to(Vector2(12.5, -3.0)) < 0.01,
		"快照编解码往返（位姿与模块）")


func _t_buffer() -> void:
	var buf := SnapshotBuffer.new()
	buf.push({"bodies": [{"id": 1, "pos": Vector2(0, 0), "rot": 0.0,
		"vel": Vector2.ZERO, "modules": []}]}, 1000)
	buf.push({"bodies": [{"id": 1, "pos": Vector2(100, 0), "rot": 0.0,
		"vel": Vector2.ZERO, "modules": []}]}, 1100)
	_check(buf.size() == 2, "快照缓冲按帧排队")
	var early := buf.sample(1000 + SnapshotBuffer.DELAY_MS)
	_check(absf((early["bodies"][0]["pos"] as Vector2).x) < 0.01, "插值延迟生效（取旧帧）")
	var late := buf.sample(9999)
	_check(absf((late["bodies"][0]["pos"] as Vector2).x - 100.0) < 0.01, "超出新帧钳在末帧，绝不外推")


func _t_puppet() -> void:
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 20:
		await get_tree().physics_frame
	if arena.sim == null:
		_check(false, "对局场景建出 sim")
		arena.queue_free()
		return
	var specs: Array = arena.net_player_prefab()["specs"]
	var a1 = arena.sim.bake.spawn_component(specs)
	var a2 = arena.sim.bake.spawn_component(specs)
	arena.sim.assemblies.append(a1)
	arena.sim.assemblies.append(a2)
	if a1 == null or a2 == null:
		_check(false, "PuppetWorld 测试车造出来")
		arena.queue_free()
		return
	a1.global_position = Vector2(10, 20)
	a2.global_position = Vector2(200, 30)
	var snap := PuppetWorld.capture(arena)
	_check(snap["bodies"].size() >= 2, "PuppetWorld.capture 收齐装配体")
	a1.global_position = Vector2(999, 999)
	var hp0: float = float(a1.modules[0].hp)
	a1.modules[0].hp = 1.0
	PuppetWorld.apply(arena, snap)
	_check((a1.global_position - Vector2(10, 20)).length() < 0.1, "PuppetWorld.apply 还原位姿")
	_check(absf(float(a1.modules[0].hp) - hp0) < 0.01, "PuppetWorld.apply 还原血量")
	# 快照里有服务端独有 net_id：客户端就地建影子体并冻结
	var extra := snap.duplicate(true)
	var e: Dictionary = (extra["bodies"][0] as Dictionary).duplicate(true)
	e["id"] = 98765
	extra["bodies"].append(e)
	PuppetWorld.apply(arena, extra)
	var proxy = null
	for a in arena.sim.assemblies:
		if int(a.net_id) == 98765:
			proxy = a
	_check(proxy != null and proxy.freeze and proxy.collision_layer == 0,
		"PuppetWorld 为未知 net_id 建只读影子体")
	arena.queue_free()


func _t_netplay_view() -> void:
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 20:
		await get_tree().physics_frame
	if arena.sim == null:
		_check(false, "联机视图测试建出 sim")
		arena.queue_free()
		return
	var np := NetplayViewScript.new()
	np.setup(arena)
	NetSession.mode = NetSession.HOST
	var joined: Dictionary = np.join("unit-client")
	_check(int(joined.get("slot", -1)) >= 0 and int(joined.get("net_id", -1)) > 0,
		"服务端 join 分配槽位与 net_id")
	var ctrl = null
	for c in arena.sim.controllers:
		if int(c.slot) == int(joined["slot"]):
			ctrl = c
	_check(ctrl != null and ctrl.source is InputSources.Network,
		"新玩家挂 Network 输入源")
	var asm = ctrl.assemblies[0]
	var m = asm.modules[0]
	# T_REPAIR 只修 WRECK：先把它打成残骸再验裁决与执行
	arena.sim.lifecycle.damage(asm, m, float(m.hp) + 1.0)
	var cmd := Command.make(Command.T_REPAIR, m.uid)
	_check(np.apply_command(int(joined["slot"]), cmd) == Command.OK,
		"服务端命令裁决 T_REPAIR 放行")
	_check(np.apply_command(9999, cmd) == Command.NO_VEHICLE, "未知槽位命令被拒")
	var key_ev := InputEventKey.new()
	key_ev.physical_keycode = KEY_ENTER
	key_ev.pressed = true
	NetSession.mode = NetSession.CLIENT
	_check(np.client_key(key_ev), "客户端 A 类按键转命令")
	NetSession.mode = NetSession.SOLO
	np.stop()
	arena.queue_free()


func _t_entries() -> void:
	_check(ContentHostScript.PORT_OFFSET == 1, "内容通道与游戏端口分离")
	_check(ContentClient.IDLE_TIMEOUT > 0.0, "内容客户端有超时保护")
	_check(load("res://engine/net/lobby/lobby.tscn") != null, "lobby.tscn 存在")
	_check(load("res://engine/net/view/net_overlay.gd") != null, "联机状态条可加载")
	_check(ContentManifest.build(&"dock_demo")["missing"].is_empty(), "联机内容清单无缺文件")
