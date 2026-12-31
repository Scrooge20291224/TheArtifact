extends "res://tools/tests/test_kit.gd"

## 【测试工装 · 不属于引擎】v0.0.5 联机栈回归（从 0.0.6 搬运后适配新分层）。
##
## 覆盖：内容同步协议、命令/快照编解码、插值缓冲、PuppetWorld 捕获/套用/影子体、
## NetplayView 的 join / 命令裁决 / 客户端按键 / 快照广播、联机入口与内容主机组件、
## 自带载具进件（协议 / 房主规则 / 临时缓存 / 审批 / 锻造件内存注册 / 管理面板）。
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
const JoinProto = preload("res://engine/net/session/join_proto.gd")
const HostRules = preload("res://engine/net/session/host_rules.gd")
const JoinStore = preload("res://engine/net/session/join_store.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")
const ServerPanelScript = preload("res://engine/view/hud/server_panel.gd")
const InputCodec = preload("res://engine/net/session/input_codec.gd")

## 测试车：车体 + 油箱（与 stage55_light.json 同款最小配置）
const TEST_BUILD := {
	"modules": [
		{"module": "core:hull_track", "role": "hull", "pos": [0, 0], "rot": 0},
		{"module": "core:m4_fuel", "pos": [0, -32], "rot": 0},
	],
}
## 测试锻造件：合法的最小条目（polygon ≥ 3 点）
const FORGED_DEF := {"label": "测试装甲", "hp": 55.0,
	"polygon": [[0, 0], [16, 0], [16, 16], [0, 16]]}


func _ready() -> void:
	_tag = "netplay"
	NetSession.stop()
	ContentResolver.set_level_file("")
	ContentResolver.set_session_root("")
	# 落盘全部引到隔离目录，测完清掉——不碰真实内容根
	ContentCache._root = "user://unit_join_cache"
	await _t_protocol()
	await _t_codecs()
	_t_buffer()
	await _t_puppet()
	await _t_watch_ids()
	await _t_join_proto()
	_t_host_rules()
	_t_register_strict()
	await _t_join_store()
	await _t_netplay_view()
	await _t_udp_loopback()
	_t_entries()
	NetSession.stop()
	JoinStore.clear_all()
	ContentCache._root = ""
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
	# v6：模块数 u16——规则上限允许 10000 模块，u8 的 255 会静默截断
	var big_mods: Array = []
	for i in 300:
		big_mods.append({"uid": 1000 + i, "hp": 10.0, "state": 0})
	var big := {"bodies": [{"id": 1, "pos": Vector2.ZERO, "rot": 0.0,
		"vel": Vector2.ZERO, "modules": big_mods, "ov": []}], "effects": []}
	var db := SnapshotCodec.decode(SnapshotCodec.encode(big, 1))
	_check(not (db["bodies"] as Array).is_empty()
		and int((db["bodies"][0]["modules"] as Array).size()) == 300,
		"快照模块数超 255 不截断（u16）")
	# 进件帧头边界：帧头3+总块数2+块序号2=7，6 字节必须整包拒收（不越界读）
	_check(not bool(JoinProto.decode_req(
		PackedByteArray([65, 74, 1, 1, 0, 0]))["ok"]), "进件 REQ 缺字节包拒收")
	# DENY 同理：帧头3+长度2=5，4 字节拒收；5 字节合法（空原因）
	_check(not bool(JoinProto.decode_deny(
		PackedByteArray([65, 74, 2, 0]))["ok"]), "进件 DENY 缺字节包拒收")
	var deny_ok := JoinProto.decode_deny(PackedByteArray([65, 74, 2, 0, 0]))
	_check(bool(deny_ok["ok"]) and String(deny_ok["reason"]).is_empty(),
		"进件 DENY 空原因往返")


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


## 客户端进观看模式后，本地冻结尸体必须改挂**负数** net_id（2026-12-29 审计）：
## net_id 是每进程独立自增，两端撞号时 PuppetWorld.apply 会把服务端实体套到
## 尸体上并把它取消隐藏——"场上有两辆车"的真根因。服务端 id 恒为正，负号段
## 永不进快照，撞号从此不可能。
func _t_watch_ids() -> void:
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 20:
		await get_tree().physics_frame
	if arena.sim == null:
		_check(false, "观看模式测试建出 sim")
		arena.queue_free()
		return
	var specs: Array = arena.net_player_prefab()["specs"]
	var corpse = arena.sim.bake.spawn_component(specs)
	if corpse == null:
		_check(false, "观看模式测试车造出来")
		arena.queue_free()
		return
	arena.sim.assemblies.append(corpse)
	NetSession.mode = NetSession.CLIENT
	var np := NetplayViewScript.new()
	np.setup(arena)
	np.enter_watch()
	var all_negative := true
	for a in arena.sim.assemblies:
		all_negative = all_negative and is_instance_valid(a) and int(a.net_id) < 0
	_check(all_negative, "进观看模式：本地尸体全部改挂负数 net_id")
	# 面板写回调必须真挂上（2026-12-29 实锤：赋给 SignalView 本体是静默
	# 失败——SCRIPT ERROR 后本地 _apply_override 照旧，上行一次发不出）。
	# 断言：panel 的回调已不是 SignalView 的本地方法（被接管成上行 lambda）。
	var sig = arena.get("_signal")
	var panel = sig.get("panel") if sig != null else null
	var rewired := false
	if panel != null:
		var cb = panel.get("on_signal_apply")
		rewired = cb is Callable and cb != sig._apply_override
	_check(rewired, "观看模式：信号面板写回调被接管为上行（不再落本地）")
	# 撞号场景：快照带一个 id 恰好等于尸体旧号（≥1）的实体——绝不能套到尸体上。
	# 模块表带真实 def id，影子体才烘得出来。
	var old_id := 1
	var snap := {"bodies": [{"id": old_id, "pos": Vector2(777, 888), "rot": 0.0,
		"vel": Vector2.ZERO,
		"modules": [{"uid": 50001, "hp": 30.0, "state": 0,
			"def": String(corpse.modules[0].def.id),
			"xf": corpse.modules[0].local_xform, "h": false}],
		"ov": []}], "effects": []}
	PuppetWorld.apply(arena, snap)
	var proxy = null
	for a in arena.sim.assemblies:
		if int(a.net_id) == old_id:
			proxy = a
	_check(proxy != null and proxy != corpse and proxy.freeze
		and int(proxy.modules[0].uid) == 50001,
		"服务端同号实体建影子体，不套本地尸体")
	NetSession.mode = NetSession.SOLO
	NetSession.stop()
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
	# 本段联机流程的公共出生标记（放到远离地图主体的空旷区）：新口径下
	# 「关卡没有标记」= 直接拒收进件，不给标记前面的 join 全会死。
	# ⑦¾ 出生点专项会先拆掉它再自建场景。
	var join_marker := preload("res://game/prefabs/player_spawn_nature.gd").new()
	join_marker.setup(Rect2(9500, 9500, 600, 600))
	arena.sim.add_child(join_marker)

	# ① 没有进件的 join：只算心跳，绝不白给车
	var joined: Dictionary = np.join("unit-c0")
	_check(int(joined.get("slot", 0)) == -1, "没有进件的 join 只算心跳不给车")

	# ①½ 无车申请：零自定义内容，不走审批直接出厂车上场（0.0.6 行为）
	var net_c8 := _net_controllers(arena)
	_feed_join(np, "unit-c8", _join_chunks("", null, {}))
	var c8: Dictionary = np.join("unit-c8")
	_check(int(c8.get("slot", -1)) >= 0 and int(c8.get("net_id", -1)) > 0,
		"无车申请不进审批，直接出厂车上场")
	_check(_net_controllers(arena) == net_c8 + 1, "出厂车挂 Network 输入源")
	_check(np.pending_summary().is_empty(), "无车申请不进待审批队列")
	# 重发护栏：已在场的 key 再喂进件，不重复注册（token 不递增、不出第二台车）
	var seq0 := np._token_seq
	_feed_join(np, "unit-c8", _join_chunks("", null, {}))
	_check(np._token_seq == seq0 and _net_controllers(arena) == net_c8 + 1,
		"已在场客户端的重发进件被忽略")

	# ①⅔ 鼠标转向整链（真服务端车 + 假上行帧）：Network 源把上行瞄准点写进
	# body.mouse_world → aim 口默认链（_default_point，要求核心绑进 players）
	# → MouseAim 出舵量 → turn ← steer 出厂接线变成真实转向。鼠标驾驶断在哪
	# 一环，这条用例就在哪一环挂。
	var c8_ctrl = null
	for c in arena.sim.controllers:
		if int(c.slot) == int(c8["slot"]):
			c8_ctrl = c
	_check(c8_ctrl != null and c8_ctrl.source is InputSources.Network,
		"c8 出厂车挂 Network 输入源")
	if c8_ctrl != null:
		var asm_net = c8_ctrl.assemblies[0]
		var core_net = asm_net.controller_module
		# 鼠标放在车正上方（车头朝 +x）：要转弯，cw/ccw 必然出非零舵量
		var aim_point: Vector2 = asm_net.global_position + Vector2(0, -300)
		var up := InputFrame.new()
		up.mouse_world = aim_point
		NetSession.input_inbox.receive(int(c8["slot"]),
			InputCodec.encode(up, 1), -1)
		for _i in 8:
			await get_tree().physics_frame
		_check(asm_net.mouse_world.is_finite()
				and asm_net.mouse_world.distance_to(aim_point) < 1.0,
			"上行瞄准点写进服务端车（Network 源 → body.mouse_world）")
		_check(asm_net.point_value(core_net, &"aim").is_finite(),
			"aim 口默认链给出瞄准点（核心绑定 players 守卫通过）")
		var steer_val: float = asm_net._module_output(core_net, &"steer")
		_check(absf(steer_val) > 0.01,
			"mouse_aim 出非零舵量（鼠标转向整链贯通）")
		# 最终裁决：转向轴读数（推进混控真正吃的就是这个）。出厂接线
		# turn ← hull.steer 若没落上，这里恒等于上行帧的 A/D（0），舵量再大也白搭。
		var turn_out = asm_net.get_signal_override(core_net, &"turn")
		_check(turn_out != null, "出厂接线 turn ← hull.steer 落到联机出厂车")
		var axes: Dictionary = asm_net.module_axes(core_net)
		_check(absf(float(axes.get("steer", 0.0))) > 0.01,
			"转向轴读数随鼠标偏移（联机客户端鼠标驾驶真生效）")

	# ①¾ 客户端发送路径：_begin_join 成功后必须推进到 uploading。曾经停在
	# 空状态让 _client_join 每帧 return——进件永远发不出去（真机卡死根因）
	var saved_mode := NetSession.mode
	NetSession.mode = NetSession.CLIENT
	np._begin_join()
	_check(np._join_state == "uploading" \
			and not (np._join_chunks as Array).is_empty(),
		"客户端 _begin_join 成功后状态推进到 uploading")
	NetSession.mode = saved_mode
	np._join_state = ""
	np._join_chunks = []

	# ② 默认不放行：进件齐了也先不给车，进待审批队列（带载具名/统计/血量清单）
	HostRules.default_allow = false
	var net_before := _net_controllers(arena)
	_feed_join(np, "unit-c1", _join_chunks("带件车",
		_forged_build(), {"unit_armor_a": FORGED_DEF}))
	joined = np.join("unit-c1")
	_check(int(joined.get("slot", 0)) == -1, "默认不放行：进件齐了也先不给车")
	var pend: Array = np.pending_summary()
	_check(pend.size() == 1 and String(pend[0]["name"]) == "带件车"
		and int(pend[0]["modules"]) == 2 and float(pend[0]["area"]) > 0.0,
		"待审批队列登记载具名/模块数/总面积")
	_check(not (pend[0]["list"] as Array).is_empty(), "待审批带逐模块血量清单")

	# ③ 房主手动放行：锻造件注册进内存、build 的锻造 id 已重写，当场烘车进场
	var err := np.approve("unit-c1")
	_check(err.is_empty(), "房主手动放行成功")
	_check(_net_controllers(arena) == net_before + 1, "放行后挂上 Network 输入源的控制器")
	var forged_ok := false
	for c in arena.sim.controllers:
		if c.source is InputSources.Network and not c.assemblies.is_empty():
			for m in c.assemblies[0].modules:
				if String(m.def.id).contains("unit_armor_a"):
					forged_ok = true
	_check(forged_ok, "上传的锻造件经内存注册烘进了车")
	_check(np.pending_summary().is_empty(), "放行后请求出队")
	_check(_temp_count(JoinStore.BUILD_TEMP) >= 1, "批准的 build 落盘 temporary")
	_check(_temp_count(JoinStore.FORGED_TEMP) >= 1, "批准的锻造件逐个落盘 temporary")

	# ④ 拒绝路径：房主点拒绝，请求出队（客户端会收到 DENY 帧）
	_feed_join(np, "unit-c2", _join_chunks("拒收车", TEST_BUILD, {}))
	_check(np.pending_summary().size() == 1, "第二辆车照常进队")
	np.deny("unit-c2")
	_check(np.pending_summary().is_empty(), "拒绝后请求出队")

	# ⑤ 规则自动放行：默认放行 + 上限内 → join 当场给车
	HostRules.default_allow = true
	HostRules.max_modules = 2
	_feed_join(np, "unit-c3", _join_chunks("自动车", TEST_BUILD, {}))
	var auto: Dictionary = np.join("unit-c3")
	_check(int(auto.get("slot", -1)) >= 0 and int(auto.get("net_id", -1)) > 0,
		"规则放行：join 分配槽位与 net_id")
	var ctrl = null
	for c in arena.sim.controllers:
		if int(c.slot) == int(auto["slot"]):
			ctrl = c
	_check(ctrl != null and ctrl.source is InputSources.Network, "新玩家挂 Network 输入源")

	# ⑥ 上限挡下：规则放行开着，超限照样进待审批
	HostRules.max_modules = 1
	_feed_join(np, "unit-c4", _join_chunks("超限车", TEST_BUILD, {}))
	joined = np.join("unit-c4")
	_check(int(joined.get("slot", 0)) == -1 and np.pending_summary().size() == 1,
		"模块数超上限：自动放行也被挡进待审批")
	np.deny("unit-c4")

	# ⑥½ 同包自定义弹：炮引用同包上传的弹种是**合法数据引用**，
	# 进件侧要按 idmap 重写成 token id 后放行，烘出来的炮真能吃到弹
	HostRules.max_modules = 2
	var c5_forged := {
		"unit_bullet_a": {"label": "测试弹", "hp": 1.0, "ballistic": true,
			"polygon": [[0, 0], [4, 0], [4, 4], [0, 4]]},
		"unit_gun_a": {"label": "测试炮", "hp": 30.0,
			"polygon": [[0, 0], [16, 0], [16, 16], [0, 16]],
			"abilities": [{"type": "weapon", "bullet": "forged:unit_bullet_a"}]},
	}
	var c5_build := {"modules": [
		{"module": "core:hull_track", "role": "hull", "pos": [0, 0], "rot": 0},
		{"module": "forged:unit_gun_a", "pos": [0, -32], "rot": 0},
	]}
	_feed_join(np, "unit-c5", _join_chunks("自定义弹车", c5_build, c5_forged))
	var c5: Dictionary = np.join("unit-c5")
	_check(int(c5.get("slot", -1)) >= 0, "同包弹种引用重写后放行进场")
	var bullet_ok := false
	for c in arena.sim.controllers:
		if int(c.slot) != int(c5.get("slot", -1)):
			continue
		for m in c.assemblies[0].modules:
			if not String(m.def.id).contains("unit_gun_a"):
				continue
			for ab in m.def.abilities:
				if ab is Abilities.Weapon and ab.bullet_def != null \
						and String(ab.bullet_def.id).contains("unit_bullet_a"):
					bullet_ok = true
	_check(bullet_ok, "炮的弹种引用随 token 重写并解析到位")

	# ⑥⅓ 自带车鼠标驾驶整链（2026-12-29 真机 F6 诊断实锤的两处断点）：
	# demo_hull 自带车走 from_parsed 进件（**没有 roles 数组**），出厂接线
	# 必须按 hull_index 解析落上（0.0.6 _prefab_role_module 口径），核心经
	# _open_hub 同帧绑进槽位，上行鼠标帧在转向轴读出非零舵量。
	HostRules.max_modules = 4
	var mouse_build := {"modules": [
		{"module": "core:demo_hull", "role": "hull", "pos": [0, 0], "rot": 0},
		{"module": "core:m4_fuel", "pos": [0, -32], "rot": 0},
	]}
	_feed_join(np, "unit-mouse", _join_chunks("鼠标车", mouse_build, {}))
	var mj: Dictionary = np.join("unit-mouse")
	_check(int(mj.get("slot", -1)) >= 0, "自带 demo_hull 车规则放行进场")
	var mctrl = null
	for c in arena.sim.controllers:
		if int(c.slot) == int(mj["slot"]):
			mctrl = c
	_check(mctrl != null and mctrl.source is InputSources.Network, "鼠标车挂 Network 输入源")
	if mctrl != null:
		var masm = mctrl.assemblies[0]
		var mcore = masm.controller_module
		_check(String(mcore.def.id) == "core:demo_hull", "自带车核心是 demo_hull")
		_check(masm.get_signal_override(mcore, &"turn") != null,
			"自带车出厂接线落上（roles 缺失按 hull_index 解析，修「接线=无」）")
		_check(arena.sim.players.slot_of_core(mcore) == int(mj["slot"]),
			"自带车核心绑进玩家槽位（0.0.6 _open_hub 同帧绑定）")
		var maim: Vector2 = masm.global_position + Vector2(0, -300)
		var mup := InputFrame.new()
		mup.mouse_world = maim
		NetSession.input_inbox.receive(int(mj["slot"]), InputCodec.encode(mup, 5), -1)
		for _i in 8:
			await get_tree().physics_frame
		var maxes: Dictionary = masm.module_axes(mcore)
		_check(absf(float(maxes.get("steer", 0.0))) > 0.01,
			"自带车转向轴随鼠标偏移（自带车鼠标驾驶整链贯通）")
	HostRules.max_modules = 2

	# ⑥¾ 数值护栏（防君子不防小人，只碰引擎认识的字段键）：
	# clamp = 越界压回边界照常走规则；deny = 压回后仍进待审批等房主确认
	HostRules.max_modules = 0
	var over := {"label": "离谱弹", "hp": 1.0, "ballistic": true,
		"polygon": [[0, 0], [8, 0], [8, 8], [0, 8]],
		"explode_radius": 999999.0}
	var over_build := {"modules": [
		{"module": "core:hull_track", "role": "hull", "pos": [0, 0], "rot": 0},
		{"module": "core:m4_fuel", "pos": [0, -32], "rot": 0},
		{"module": "forged:unit_over", "pos": [0, -64], "rot": 0},
	]}
	HostRules.param_mode = "clamp"
	_feed_join(np, "unit-c6", _join_chunks("离谱弹车", over_build,
		{"unit_over": over}))
	var c6: Dictionary = np.join("unit-c6")
	_check(int(c6.get("slot", -1)) >= 0, "clamp 模式：越界弹压回边界照常进场")
	var clamped := false
	for c in arena.sim.controllers:
		if int(c.slot) != int(c6.get("slot", -1)):
			continue
		for m in c.assemblies[0].modules:
			if String(m.def.id).contains("unit_over"):
				clamped = absf(float(m.def.explode_radius) - 500.0) < 0.01
	_check(clamped, "explode_radius 999999 被钳到 500")
	HostRules.param_mode = "deny"
	_feed_join(np, "unit-c7", _join_chunks("越界待审车", over_build,
		{"unit_over": over}))
	var c7: Dictionary = np.join("unit-c7")
	_check(int(c7.get("slot", -1)) == -1 and np.pending_summary().size() == 1,
		"deny 模式：参数越界压回后进待审批等房主确认")
	var pend_c7: Array = np.pending_summary()
	_check(bool(pend_c7[0].get("violated", false)) if not pend_c7.is_empty() else false,
		"待审批请求带越界标记（面板可见）")
	_check(np.approve("unit-c7").is_empty(), "deny 模式下房主仍可手动放行")
	HostRules.param_mode = "clamp"

	# ⑦ 命令裁决（跑在规则放行的那台车上，沿用既有口径）
	var asm = ctrl.assemblies[0]
	var m = asm.modules[0]
	arena.sim.lifecycle.damage(asm, m, float(m.hp) + 1.0)
	var cmd := Command.make(Command.T_REPAIR, m.uid)
	_check(np.apply_command(int(auto["slot"]), cmd) == Command.OK,
		"服务端命令裁决 T_REPAIR 放行")
	_check(np.apply_command(9999, cmd) == Command.NO_VEHICLE, "未知槽位命令被拒")
	var key_ev := InputEventKey.new()
	key_ev.physical_keycode = KEY_ENTER
	key_ev.pressed = true
	NetSession.mode = NetSession.CLIENT
	_check(np.client_key(key_ev), "客户端 A 类按键转命令")

	# ⑦½ 模块开关命令（信号面板 ⏻）：只许动自己树上的模块，往返生效
	var mm = asm.modules[asm.modules.size() - 1]
	_check(np.apply_command(int(auto["slot"]), Command.make(
		Command.T_MODULE_ENABLE, mm.uid, "", -1, "off")) == Command.OK,
		"模块开关 off 裁决放行")
	_check(not asm.module_enabled(mm), "关掉的模块 module_enabled=false")
	_check(np.apply_command(int(auto["slot"]), Command.make(
		Command.T_MODULE_ENABLE, mm.uid, "", -1, "on")) == Command.OK,
		"模块开关 on 裁决放行")
	_check(asm.module_enabled(mm), "重开后 module_enabled=true")
	_check(np.apply_command(int(auto["slot"]), Command.make(
		Command.T_MODULE_ENABLE, 424242, "", -1, "off")) == Command.NO_TARGET,
		"开关别家树的模块被拒")

	# ⑦¾ 出生点选择（2026-12-29 用户口径）：标记矩形内**随机取点放框**，
	# 框与载具/墙/地形重叠就再取一次（每标记最多 30 次），全放不下返回
	# 拒绝原因（调用方拒收并提示客户端）。层级必须仿真机：level_loader 的
	# host = **sim**，标记挂在 sim 下（旧测试挂在 arena 下，恰好迁就了
	# "只扫直接子节点"的 bug，测试全过真机全挂）。
	join_marker.queue_free()
	var SpawnMarker := preload("res://game/prefabs/player_spawn_nature.gd")
	# ① 空标记：落点必须在某个标记的全局矩形内（不再保证正中心）
	var mk1 := SpawnMarker.new()
	mk1.setup(Rect2(9000, 9000, 600, 600))
	var mk2 := SpawnMarker.new()
	mk2.setup(Rect2(9000, -9000, 600, 600))
	var wrapper := Node2D.new()
	wrapper.add_child(mk2)
	arena.sim.add_child(wrapper)
	arena.sim.add_child(mk1)
	var why := String(np._place_at_spawn(asm))
	var inside := why.is_empty() and (
		Rect2(mk1.global_position - Vector2(300, 300), Vector2(600, 600)).has_point(asm.global_position)
		or Rect2(mk2.global_position - Vector2(300, 300), Vector2(600, 600)).has_point(asm.global_position))
	_check(inside, "新车落在空标记矩形内的随机点（sim 层 + 嵌套层都找得到）")
	# remove_child 立即生效；queue_free 要等帧末——场景间会互相污染
	arena.sim.remove_child(mk1)
	mk1.queue_free()
	arena.sim.remove_child(wrapper)
	wrapper.queue_free()
	# ② 标记全被墙盖死：30 次随机点必然全部重叠 → 拒收原因（结果与随机
	# 种子无关，确定性的）。墙以**标记中心**为心（标记节点站在矩形中心）
	var mkA := SpawnMarker.new()
	mkA.setup(Rect2(8000, 8000, 600, 600))
	var mkB := SpawnMarker.new()
	mkB.setup(Rect2(8000, -8000, 600, 600))
	arena.sim.add_child(mkA)
	arena.sim.add_child(mkB)
	var wallA = arena.sim._add_wall(mkA.global_position, Vector2(900, 900), 20.0, 0.0)
	var wallB = arena.sim._add_wall(mkB.global_position, Vector2(900, 900), 20.0, 0.0)
	# 刚加进树的物理体要等一次物理步进才进 space 状态——不等的话
	# intersect_shape 根本看不见这面墙（真机里墙是关卡加载时就有的，无此问题）
	for _i in 2:
		await get_tree().physics_frame
	_check(String(np._place_at_spawn(asm)) == "你选用的载具太大了，出生点无法容纳",
		"出生点全部被墙占据：重试 30 次后拒收（原因直达客户端）")
	# ③ 一占一空：占满的标记整个跳过，落进空的那个（标记级轮换）
	var mkC := SpawnMarker.new()
	mkC.setup(Rect2(7000, 7000, 600, 600))
	arena.sim.add_child(mkC)
	var why3 := String(np._place_at_spawn(asm))
	var inside3 := why3.is_empty() and Rect2(mkC.global_position - Vector2(300, 300),
		Vector2(600, 600)).has_point(asm.global_position)
	_check(inside3, "占满标记被跳过，新车落进唯一空标记")
	for n in [mkA, mkB, mkC, wallA, wallB]:
		if is_instance_valid(n):
			n.get_parent().remove_child(n)
			n.queue_free()

	# ⑦¾⁺ 标记的存亡契约（2026-12-29 真机实锤）：story=战役（从边界进场，
	# 不碰标记）；但非战役会话加载 story 关卡时，房主出生按 consume.story=true
	# 拆标记——联机直接开局正是这种情况，房主用 freeplay 加载（不拆），
	# 客户端进场才有标记可用。
	var SpawnMat := preload("res://game/prefabs/nature_materials.gd")
	_check(SpawnMat.consumes_spawn(&"player_spawn", "story"),
		"story 关卡非战役出生会拆标记（材质表声明）")
	_check(not SpawnMat.consumes_spawn(&"player_spawn", "freeplay"),
		"freeplay 不拆标记（联机加载的依据）")

	# ⑧ 摘要与面板冒烟
	var has_net := false
	for p in np.players_summary():
		has_net = has_net or not bool(p["local"])
	_check(has_net, "在玩玩家摘要含客户端（local=false）")
	var sp := ServerPanelScript.new()
	sp.npv = np
	add_child(sp)
	sp.toggle()
	_check(sp.visible, "服务端管理面板可开")
	sp.toggle()
	_check(not sp.visible, "服务端管理面板可关")
	sp.queue_free()

	# ⑨ 信号面板只列玩家逻辑树（0.0.6 口径）：场上别的车不进面板
	var sv := preload("res://engine/view/signal_view.gd").new()
	sv.setup(arena, arena.sim)
	var before := int(sv.view.signal_body_total)
	var prefab: Dictionary = arena.factory_net_prefab()
	var extra = arena.sim.bake.spawn_component(prefab["specs"])
	if extra != null and is_instance_valid(extra):
		arena.sim.assemblies.append(extra)
	sv.refresh()
	_check(before >= 1 and int(sv.view.signal_body_total) == before,
		"信号面板只列玩家逻辑树，场上别车不进面板（%d 体)" % before)
	if extra != null and is_instance_valid(extra):
		arena.sim.assemblies.erase(extra)
		extra.queue_free()

	# 还原全局规则，别污染别的用例
	HostRules.default_allow = false
	HostRules.max_modules = 0
	HostRules.max_area = 0.0
	HostRules.max_total_hp = 0.0
	HostRules.max_total_mass = 0.0
	HostRules.max_forged = 0
	HostRules.param_mode = "clamp"
	NetSession.mode = NetSession.SOLO
	np.stop()
	arena.queue_free()


# ---------------------------------------------------------------- 进件链路用例

func _t_join_proto() -> void:
	# 含中文的载荷，块边界大概率切在 UTF-8 字符中间，重装必须还原原文
	var text := "甲乙丙丁・join-payload".repeat(120)
	var chunks: Array = JoinProto.split_payload(text)
	_check(chunks.size() > 1, "进件协议载荷分块（避开 MTU）")
	var reassembled := PackedByteArray()
	var ok := true
	for i in chunks.size():
		var d: Dictionary = JoinProto.decode_req(
			JoinProto.encode_req(chunks.size(), i, chunks[i]))
		ok = ok and bool(d.get("ok", false)) and int(d.get("index", -1)) == i
		reassembled.append_array(d.get("payload", PackedByteArray()))
	_check(ok, "进件 REQ 帧逐块往返")
	_check(reassembled.get_string_from_utf8() == text, "进件分块重装还原原文")
	var deny := JoinProto.decode_deny(JoinProto.encode_deny("载具太大"))
	_check(bool(deny.get("ok", false)) and String(deny["reason"]) == "载具太大",
		"进件 DENY 帧往返")
	_check(not bool(JoinProto.decode_req(
		PackedByteArray([1, 2, 3, 4, 5, 6, 7])).get("ok", false)), "进件坏魔数拒收")
	_check(not bool(JoinProto.decode_deny(
		PackedByteArray([JoinProto.MAGIC_A, JoinProto.MAGIC_J, 9]))
		.get("ok", false)), "进件 DENY 坏类型拒收")
	_check(JoinProto.split_payload(
		"x".repeat(JoinProto.MAX_CHUNKS * JoinProto.CHUNK_MAX + 1)).is_empty(),
		"超上限载荷拒切（调用方别再发）")


func _t_host_rules() -> void:
	# 备份现场，测完还原（规则是全局静态，别污染后续用例）
	var keep_allow := HostRules.default_allow
	var keep_mods := HostRules.max_modules
	var keep_area := HostRules.max_area
	HostRules.default_allow = false
	_check(HostRules.verdict({"modules": 1, "area": 10.0}) != "",
		"默认不放行：一律进待审批")
	HostRules.default_allow = true
	HostRules.max_modules = 0
	HostRules.max_area = 0.0
	_check(HostRules.verdict({"modules": 99, "area": 9e9}) == "",
		"默认放行且无上限：全过")
	HostRules.max_modules = 8
	_check(HostRules.verdict({"modules": 9, "area": 0.0}) != "", "模块数超上限被挡")
	_check(HostRules.verdict({"modules": 8, "area": 0.0}) == "", "模块数正好上限放行")
	HostRules.max_modules = 0
	HostRules.max_area = 100.0
	_check(HostRules.verdict({"modules": 1, "area": 100.5}) != "", "总面积超上限被挡")
	_check(HostRules.verdict({"modules": 1, "area": 100.0}) == "", "总面积正好上限放行")
	HostRules.max_area = 0.0
	HostRules.max_total_hp = 500.0
	_check(HostRules.verdict({"modules": 1, "hp": 500.5}) != "", "总血量超上限被挡")
	_check(HostRules.verdict({"modules": 1, "hp": 500.0}) == "", "总血量正好上限放行")
	HostRules.max_total_hp = 0.0
	HostRules.max_total_mass = 10.0
	_check(HostRules.verdict({"modules": 1, "mass": 10.1}) != "", "总质量超上限被挡")
	HostRules.max_total_mass = 0.0
	HostRules.max_forged = 3
	_check(HostRules.verdict({"modules": 1, "forged": 4}) != "", "锻造件数超上限被挡")
	HostRules.max_forged = 0
	_check(HostRules.PARAM_LIMITS.get("cooldown", [0, 0])[0] > 0.0,
		"参数区间表：冷却有下限（防 0 冷却死循环）")
	HostRules.default_allow = keep_allow
	HostRules.max_modules = keep_mods
	HostRules.max_area = keep_area


## 进件严格校验：**代码引用认不出 = 整条拒绝**，绝不静默跳过。
## ability 的 type 是字符串枚举映射到本机代码；客户端带了服务端没有的
## ability mod 时，那种 type 在服务端落不到类，进件必须原路退回。
func _t_register_strict() -> void:
	var ok_def := {"label": "好件", "hp": 40.0,
		"polygon": [[0, 0], [16, 0], [16, 16], [0, 16]],
		"abilities": [{"type": "radar", "range": 900.0}],
		"ability": [{"type": "radar", "range": 1200.0}]}
	_check(ModuleDefs.register_runtime(&"forged:unit_ok_radar", ok_def).is_empty(),
		"进件锻造件：已知能力代码照常注册（ability 覆盖段不受影响）")
	var err := ModuleDefs.register_runtime(&"forged:unit_bad_type", {
		"label": "坏件", "polygon": [[0, 0], [16, 0], [16, 16], [0, 16]],
		"abilities": [{"type": "mod_laser_gun"}]})
	_check(not err.is_empty() and err.contains("能力代码"),
		"未知能力代码整条拒绝（不静默跳过）")
	err = ModuleDefs.register_runtime(&"forged:unit_bad_patch", {
		"label": "坏覆盖", "polygon": [[0, 0], [16, 0], [16, 16], [0, 16]],
		"ability": [{"type": "mod_laser_gun", "range": 5.0}]})
	_check(not err.is_empty() and err.contains("能力代码"),
		"覆盖段里的未知能力代码同样拒绝")
	_check(not ModuleDefs.has(&"forged:unit_bad_type"), "被拒的 id 不进注册表")
	# 弹种是**数据引用**，不挡注册（进件侧会先重写同包引用再验）：
	err = ModuleDefs.validate_ballistic_refs(
		{"abilities": [{"type": "weapon", "bullet": "core:not_a_bullet"}]})
	_check(not err.is_empty() and err.contains("弹种"), "未登记弹种：最终裁决拒绝")
	_check(ModuleDefs.validate_ballistic_refs(
		{"abilities": [{"type": "weapon", "bullet": "core:bullet"}]}).is_empty(),
		"已登记弹种放行")


func _t_join_store() -> void:
	JoinStore.clear_all()
	var err := JoinStore.save_approved("t9", "unit/veh:name",
		{"modules": []}, {"part_a": {"label": "x"}})
	_check(err.is_empty(), "放行落盘成功")
	_check(FileAccess.file_exists(ContentCache.root().path_join(
		JoinStore.BUILD_TEMP.path_join("t9_unit_veh_name.json"))),
		"build 落盘 temporary（名字已消毒）")
	_check(FileAccess.file_exists(ContentCache.root().path_join(
		JoinStore.FORGED_TEMP.path_join("t9_part_a.json"))), "锻造件逐个落盘 temporary")
	_check(JoinStore.clear_all() >= 2, "启动清空删掉 temporary 里的文件")


# ---------------------------------------------------------------- 测试工装

## 测试车（带锻造件引用）：车体 + 一块 forged:unit_armor_a
func _forged_build() -> Dictionary:
	var b: Dictionary = TEST_BUILD.duplicate(true)
	(b["modules"] as Array)[1] = {"module": "forged:unit_armor_a",
		"pos": [0, -32], "rot": 0}
	return b


## 进件载荷 → 分块（与客户端 _begin_join 同一套打包）
func _join_chunks(name: String, build, forged: Dictionary) -> Array:
	return JoinProto.split_payload(JSON.stringify(
		{"name": name, "build": build, "forged": forged}))


## 测试侧直喂进件帧：绕过 UDP socket，走的就是服务端同一入口
func _feed_join(np, key: String, chunks: Array) -> void:
	for i in chunks.size():
		np._on_join_frame(key, JoinProto.encode_req(chunks.size(), i, chunks[i]))


func _net_controllers(arena) -> int:
	var n := 0
	for c in arena.sim.controllers:
		if c.source is InputSources.Network:
			n += 1
	return n


func _temp_count(rel: String) -> int:
	var d := DirAccess.open(ContentCache.root().path_join(rel))
	if d == null:
		return 0
	d.list_dir_begin()
	var n := 0
	while not d.get_next().is_empty():
		n += 1
	d.list_dir_end()
	return n


## 真 UDP 回环：单进程里开真服务端 socket + 一个独立伪客户端 socket，
## 把「进件 → 生成 → hello → 快照广播 → 输入上行」整条链在真 UDP 上过一遍。
## 背景：真机首测（2026-12-28）客户端收到 hello 却一条快照都没解出、车动不了
## ——单测 _feed_join 直喂服务端，从未覆盖传输层，这类问题必须真 socket 才能暴露。
func _t_udp_loopback() -> void:
	var arena = ArenaScene.instantiate()
	add_child(arena)
	for _i in 20:
		await get_tree().physics_frame
	if arena.sim == null:
		_check(false, "回环测试建出 sim")
		arena.queue_free()
		return
	var np := NetplayViewScript.new()
	np.setup(arena)
	# 新口径：没有出生标记的关卡直接拒收进件——给回环场地放一块标记，
	# 出厂车才有地方落（dock 真机的标记由关卡自带，这里等效补齐）
	var loop_marker := preload("res://game/prefabs/player_spawn_nature.gd").new()
	loop_marker.setup(Rect2(9000, 9000, 600, 600))
	arena.sim.add_child(loop_marker)
	var err := NetSession.start_host(27415)
	if err != "":
		_check(false, "回环测试绑定端口（%s）" % err)
		arena.queue_free()
		return
	NetSession.on_arrival = Callable(np, "join")
	NetSession.on_join_frame = Callable(np, "_on_join_frame")
	# 伪客户端：独立 socket 走真 UDP，无车申请（出厂链路直通）
	var sock := PacketPeerUDP.new()
	sock.connect_to_host("127.0.0.1", 27415)
	var chunks := JoinProto.split_payload(JSON.stringify(
		{"name": "", "build": null, "forged": {}}))
	for i in chunks.size():
		sock.put_packet(JoinProto.encode_req(chunks.size(), i, chunks[i]))
	var hello := false
	var snaps := 0
	var client_key := ""
	for _f in 600:
		await get_tree().physics_frame
		np.host_step(1.0 / 60.0)
		while sock.get_available_packet_count() > 0:
			var b := sock.get_packet()
			if b.size() < 2:
				continue
			if b[0] == Command.MAGIC_A and b[1] == Command.MAGIC_H:
				hello = true
			elif b[0] == SnapshotCodec.MAGIC_A and b[1] == SnapshotCodec.MAGIC_S:
				snaps += 1
		if client_key.is_empty() and not NetSession.clients.is_empty():
			client_key = String(NetSession.clients.keys()[0])
		if hello and snaps > 5:
			break
	_check(hello, "真 UDP：hello 到达伪客户端")
	_check(snaps > 0, "真 UDP：快照广播到达伪客户端（实际 %d 条）" % snaps)
	_check(not client_key.is_empty()
			and int(NetSession.clients[client_key]["slot"]) >= 0,
		"延迟生成后回填 clients[key][slot]（不回填输入帧全被丢）")
	# 输入上行：slot 回填后服务端收件箱才采纳
	var rx0 := int(NetSession.input_inbox.accepted)
	sock.put_packet(InputCodec.encode(InputFrame.new(), 1))
	for _i in 3:
		await get_tree().physics_frame
		np.host_step(1.0 / 60.0)
	_check(int(NetSession.input_inbox.accepted) > rx0, "输入帧经真 UDP 被收件箱采纳")
	# 瞄准点比特经真 UDP 全链：上行帧带 mouse_world → 服务端车的 body 真拿到
	var slot := int(NetSession.clients[client_key]["slot"])
	var aim_body = null
	for c in arena.sim.controllers:
		if int(c.slot) == slot:
			aim_body = c.assemblies[0]
	var want: Vector2 = aim_body.global_position + Vector2(0, -300) \
			if aim_body != null else Vector2(42, 43)
	var aimf := InputFrame.new()
	aimf.mouse_world = want
	sock.put_packet(InputCodec.encode(aimf, 2))
	for _i in 5:
		await get_tree().physics_frame
		np.host_step(1.0 / 60.0)
	_check(aim_body != null and aim_body.mouse_world.is_finite()
			and (aim_body.mouse_world as Vector2).distance_to(want) < 1.0,
		"真 UDP：瞄准点写入服务端车（鼠标驾驶的数据链贯通）")
	# 模块开关命令经真 UDP 全链（面板 ⏻ 同款）：命令上行 → 服务端应用 →
	# ack 回执 → halted 落引擎 → 快照广播真值 → 重放幂等（补回执不重执行）
	var target_uid := -1
	if aim_body != null:
		for m in aim_body.modules:
			if is_instance_valid(m):
				target_uid = int(m.uid)
				break
	_check(target_uid >= 0, "真 UDP：服务端车有可开关的模块")
	if target_uid >= 0:
		var c := Command.make(Command.T_MODULE_ENABLE, target_uid, "", -1, "off")
		c["seq"] = 1
		sock.put_packet(Command.encode(c))
		var ack_code := -1
		for _i in 8:
			await get_tree().physics_frame
			np.host_step(1.0 / 60.0)
			while sock.get_available_packet_count() > 0:
				var ab := sock.get_packet()
				if ab.size() >= Command.ACK_SIZE and ab[0] == Command.MAGIC_A \
						and ab[1] == Command.MAGIC_K:
					var a := Command.decode_ack(ab)
					if bool(a["ok"]):
						ack_code = int(a["code"])
		_check(ack_code == Command.OK, "真 UDP：模块开关命令被执行并回执 OK")
		_check(aim_body != null and aim_body.module_halted(target_uid),
			"真 UDP：开关落到服务端车引擎（halted）")
		var found_h := false
		var snap: Dictionary = PuppetWorld.capture(arena)
		for e in snap["bodies"]:
			if int(e["id"]) == int(aim_body.net_id):
				for sm in e["modules"]:
					if int(sm["uid"]) == target_uid:
						found_h = bool(sm["h"])
		_check(found_h, "真 UDP：快照带回模块 halted 真值（客户端面板据此显示）")
		# 重放同一条（丢包重发的常态）：只补回执，绝不翻转第二次
		sock.put_packet(Command.encode(c))
		var replay_ack := -1
		for _i in 8:
			await get_tree().physics_frame
			np.host_step(1.0 / 60.0)
			while sock.get_available_packet_count() > 0:
				var rb := sock.get_packet()
				if rb.size() >= Command.ACK_SIZE and rb[0] == Command.MAGIC_A \
						and rb[1] == Command.MAGIC_K:
					var ra := Command.decode_ack(rb)
					if bool(ra["ok"]):
						replay_ack = int(ra["code"])
		_check(replay_ack == Command.OK and aim_body.module_halted(target_uid),
			"真 UDP：重放命令幂等——补回执且状态不翻转")
	sock.close()
	NetSession.stop()
	np.stop()
	arena.queue_free()


func _t_entries() -> void:
	_check(ContentHostScript.PORT_OFFSET == 1, "内容通道与游戏端口分离")
	_check(ContentClient.IDLE_TIMEOUT > 0.0, "内容客户端有超时保护")
	_check(load("res://engine/net/lobby/lobby.tscn") != null, "lobby.tscn 存在")
	_check(load("res://engine/net/view/net_overlay.gd") != null, "联机状态条可加载")
	_check(ContentManifest.build(&"dock_demo")["missing"].is_empty(), "联机内容清单无缺文件")
	_t_weapon_data()


## 武器弹药数据解耦（2026-12-29）：直射 weapon / 曲射 howitzer / 激光 laser
## 三类**逻辑**在代码里（abilities.gd），全部**参数**在 modules.json——
## 新武器只写数据不写代码。锁三类各一件 + 关键参数与弹种引用落位。
func _t_weapon_data() -> void:
	var defs = preload("res://game/prefabs/module_defs.gd")
	# 直射：机炮——弹种、射速、初速、散布全部来自数据
	var w = defs.get_module(&"core:w1_cannon")
	var gun = ModuleAbility.first_of(w, Abilities.Weapon) if w != null else null
	_check(gun != null and gun.bullet_def != null
		and String(gun.bullet_def.id) == "core:bullet"
		and absf(gun.cooldown - 0.14) < 0.001 and absf(gun.bullet_speed - 950.0) < 0.01,
		"直射机炮：逻辑落 weapon 类，弹种/冷却/初速来自 JSON")
	# 对空机炮：2026-12-31"一门炮一种弹"——对空/对地只切瞄准剖面，
	# bullet_aa 引用退役，弹种恒为主弹（JSON 里不再有 bullet_aa 键）
	var aa = ModuleAbility.first_of(defs.get_module(&"core:w1_cannon_aa"), Abilities.Weapon)
	_check(aa != null and aa.bullet_def != null
		and String(aa.bullet_def.id) == "core:bullet"
		and aa.aa_allowed(),
		"对空机炮：单弹种 + 仰角上限推导对空资格")
	# 霰弹：弹丸数是数据不是代码
	var sg = ModuleAbility.first_of(defs.get_module(&"core:w2_shotgun"), Abilities.Weapon)
	_check(sg != null and int(sg.pellets) == 6 and absf(sg.spread_deg - 16.0) < 0.01,
		"霰弹炮：pellets/spread 从 JSON 落位")
	# 曲射：榴弹炮——2026-12-31 三引用退役后单弹种：退化直射也用主弹
	var hz = ModuleAbility.first_of(defs.get_module(&"core:w10_howitzer"), Abilities.Howitzer)
	_check(hz != null and hz.bullet_def != null
		and String(hz.bullet_def.id) == "core:grenade"
		and absf(hz.gravity - 800.0) < 0.01
		and absf(hz.elev_min_deg - 10.0) < 0.01 and absf(hz.elev_max_deg - 85.0) < 0.01,
		"曲射榴弹炮：单弹种引用、重力与俯仰区间来自 JSON")
	# 激光：穿墙开关是数据
	var lb = ModuleAbility.first_of(defs.get_module(&"core:w5_laser_block"), Abilities.Laser)
	var lp = ModuleAbility.first_of(defs.get_module(&"core:w5_laser_pierce"), Abilities.Laser)
	_check(lb != null and lb.blocked_by_walls and lp != null and not lp.blocked_by_walls
		and absf(lb.dps - 140.0) < 0.01,
		"激光：blocked_by_walls 开关与 dps 从 JSON 落位")
	# 弹种本体也在 JSON（def_registry 兜底已删，两端解析只剩一个入口）
	for mid in [&"core:shell_pellet", &"core:shell_bouncer", &"core:test_slug", &"core:emp_round"]:
		_check(defs.is_ballistic(mid) and defs.get_module(mid) != null,
			"弹种 %s 已在内容表" % String(mid))
