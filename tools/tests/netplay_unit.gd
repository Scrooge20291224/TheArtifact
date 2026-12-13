extends Node

## 【测试工装 · 不属于引擎】多人底层功能的单元测试（NETPLAY L1）。
##
## 这里只测"联机一定依赖、且错了会静默出错"的底层契约，不测玩法：
##   1) 槽位表：发放唯一、越界安全、核心→槽位→帧的取法
##   2) hub 身份：槽位互不相同、核心绑自己的槽位
##   3) 焦点转发：player_assembly 跟着焦点走，写回也只落到焦点
##   4) 输入隔离：只给一台车喂输入，另一台一像素都不许动
##   5) 车毁：只清掉那个 hub 的载具，hub 还在（重连夺回的地基）
##   6) 视图模型：HUD 的数据源里**不许出现引擎对象**（L5 的硬契约）
##   7) 输入上行：协议往返、坏包拒收、迟到包丢弃、包能真驱动服务器上的车
##   8) 快照下行：捕获→编码→解码→套用，位姿与血量能原样落到另一份世界
##
## 用法：godot --headless --path . res://tools/tests/netplay_unit.tscn
## 退出码 = 失败条数（0 = 全过），便于以后接 CI。
##
## 与 hub_playtest 一样：**引擎里没有本文件的任何引用**，删掉即恢复原样。

## 恒满油门：用来"只给一台车喂输入"。
class ConstantThrottle extends InputSource:
	var throttle := 1.0

	func poll(_delta: float) -> InputFrame:
		var f := InputFrame.new()
		f.throttle = throttle
		return f


var game = null
var _pass := 0
var _fail := 0

const ViewBuilder = preload("res://view/view_builder.gd")
const SignalPanelScript = preload("res://ui/signal_panel.gd")
const PowerConsoleScript = preload("res://ui/power_console.gd")
const InputCodec = preload("res://net/input_codec.gd")
const InputInbox = preload("res://net/input_inbox.gd")
const SnapshotCodec = preload("res://net/snapshot_codec.gd")
const SnapshotBuffer = preload("res://net/snapshot_buffer.gd")
const PuppetWorld = preload("res://net/puppet_world.gd")
const Fx = preload("res://net/fx.gd")
const CommandScript = preload("res://net/command.gd")
const NetSession = preload("res://net/net_session.gd")
const DefRegistry = preload("res://net/def_registry.gd")
const CommandOutbox = preload("res://net/command_outbox.gd")
const CommandInbox = preload("res://net/command_inbox.gd")
const ContentResolver = preload("res://content/content_resolver.gd")
const ContentManifest = preload("res://content/content_manifest.gd")
const ContentProtocol = preload("res://net/content_protocol.gd")
const ContentCache = preload("res://net/content_cache.gd")
const ContentHost = preload("res://net/content_host.gd")
const ContentClient = preload("res://net/content_client.gd")
const LevelLoader = preload("res://content/prefabs/level_loader.gd")


func _ready() -> void:
	# 第一行就要有输出：如果连这句都看不到，说明场景没跑起来（cwd / --path 不对）
	print("[test] 启动 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	game = get_parent()
	# 子节点的 _ready 先于父节点：等引擎摆完场、开完 hub 再测。
	# 用轮询而不是 `await game.ready`：父节点万一卡在摆场里，这里能超时报错而不是静默挂死。
	var guard := 0
	while game != null and not game.is_node_ready():
		await get_tree().process_frame
		guard += 1
		if guard > 300:
			push_error("[test] 引擎 5 秒内没有 ready，放弃（检查 arena 摆场是否报错）")
			get_tree().quit(98)
			return
	if game == null or not ("hubs" in game):
		push_error("[test] 父节点不是 arena（game.gd），测试无法运行")
		get_tree().quit(99)
		return
	_ensure_second_hub()

	await _t_slots()
	await _t_player_prefab()
	await _t_bind()
	await _t_hub_identity()
	await _t_focus_forwarding()
	await _t_input_isolation()
	await _t_view_model()
	await _t_local_vehicle_gate()
	await _t_input_uplink()
	await _t_snapshot()
	await _t_snapshot_buffer()
	await _t_bullet_proxy()
	await _t_proxy_uid()
	await _t_fx()
	await _t_commands()
	await _t_join()
	await _t_leave()
	await _t_client_vision()
	await _t_client_panel()
	await _t_override_loop()
	await _t_content_resolver()
	await _t_content_manifest()
	await _t_external_level()
	await _t_level_file()
	await _t_content_protocol()
	await _t_content_channel()
	await _t_content_landing()
	await _t_destroy_keeps_hub()

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	# 退出前收尸：声卡上还挂着的播放流会报 "ObjectDB instances were leaked"
	_silence()
	# 不要在物理回调里退出：那会让引擎报 "resources still in use at exit"
	await get_tree().process_frame
	get_tree().quit(_fail)


## 停掉场上所有播放器并摘掉 stream 引用，让音频流在退出前被释放。
## 暂停不够：sfx 是对象池，quit 时还挂着的播放流会被算成泄漏。
func _silence() -> void:
	var root := get_tree().get_root()
	for n in root.find_children("*", "AudioStreamPlayer", true, false):
		var p := n as AudioStreamPlayer
		p.stop()
		p.stream = null
	for n in root.find_children("*", "AudioStreamPlayer2D", true, false):
		var p2 := n as AudioStreamPlayer2D
		p2.stop()
		p2.stream = null


# ---------------------------------------------------------------- 用例

## 出厂内容：概念示例关的玩家车必须真是 `vehicles.json` 里那张清单
## （模块、顺序、出厂接线、视野半径）。内容搬家时漏一块，这里当场报。
func _t_player_prefab() -> void:
	var asm = game.player_assembly
	_ok(is_instance_valid(asm) and asm.modules.size() >= 5, "玩家车清单至少 5 块模块")
	if not is_instance_valid(asm) or asm.modules.size() < 5:
		return
	var want := [
		"core:demo_hull", "core:demo_cannon", "core:demo_skirt",
		"core:demo_skirt", "core:demo_glacis",
	]
	var got: Array = []
	for i in 5:
		got.append(String(asm.modules[i].def.id))
	_ok(got == want, "模块与顺序和 vehicles.json 一致")
	var hull = asm.modules[0]
	var w = asm.get_signal_override(hull, &"turn")
	_ok(w != null and String(w["semantic"]) == "steer" and w["module"] == hull,
		"出厂接线 turn ← 自己的 steer（鼠标驾驶）")
	_ok(is_equal_approx(float(game._vision_radius), 1500.0),
		"视野半径从载具模板读出来（1500）")


## 槽位表：顺序发放、越界不崩、取帧不串。
func _t_slots() -> void:
	var p = game.players
	var a: int = p.claim_slot()
	var b: int = p.claim_slot()
	_ok(b == a + 1, "槽位按顺序发放（%d → %d）" % [a, b])

	_ok(p.frame(-1).is_idle(), "越界槽位取帧返回全零帧")
	_ok(p.frame(9999).is_idle(), "超大槽位取帧返回全零帧")
	p.set_frame(9999, InputFrame.new())          # 不该崩，也不该扩表
	_ok(p.frame(9999).is_idle(), "越界槽位写入被忽略")

	var f := InputFrame.new()
	f.throttle = 0.5
	p.set_frame(a, f)
	_ok(p.frame(a) == f, "写入的帧能被原样取回")
	_ok(p.frame(b) != f, "相邻槽位不受影响")


## 核心 → 槽位 → 帧：两条映射各自独立，未绑定回落到 null。
func _t_bind() -> void:
	var p = game.players
	var a: int = p.claim_slot()
	var b: int = p.claim_slot()
	var core_a := Node.new()
	var core_b := Node.new()
	p.bind_core(core_a, a)
	p.bind_core(core_b, b)
	_ok(p.slot_of_core(core_a) == a and p.slot_of_core(core_b) == b, "两颗核心各绑各的槽位")

	var fa := InputFrame.new()
	fa.throttle = 0.75
	p.set_frame(a, fa)
	_ok(p.frame_of_core(core_a) == fa, "核心 A 读到槽位 A 的帧")
	_ok(p.frame_of_core(core_b) != fa, "核心 B 不会被 A 的帧串味")
	_ok(p.frame_of_core(null) == null, "未绑定核心回落 null（走本刚体帧）")
	_ok(p.slot_of_core(null) == -1, "空核心查槽位得到 -1")

	core_a.free()
	core_b.free()


## hub 身份：每个 hub 一个槽位，核心绑到自己的槽位——这是联机"谁在开哪台"的唯一依据。
func _t_hub_identity() -> void:
	_ok(game.hubs.size() >= 2, "场上至少两个 hub（当前 %d）" % game.hubs.size())
	var seen := {}
	for h in game.hubs:
		_ok(h.slot >= 0 and not seen.has(h.slot), "%s 持有唯一槽位（%d）" % [h.display_name, h.slot])
		seen[h.slot] = true
		if is_instance_valid(h.asm):
			var core = h.asm.controller_module
			_ok(game.players.slot_of_core(core) == h.slot,
				"%s 的核心绑在自己的槽位上" % h.display_name)


## 焦点转发：读只读焦点 hub；写也只写到焦点 hub。
func _t_focus_forwarding() -> void:
	var h0 = game.hubs[0]
	var h1 = game.hubs[1]
	game._focus_hub(1)
	_ok(game.player_assembly == h1.asm, "焦点切到 P2 后 player_assembly 指向 P2 的车")
	game._focus_hub(0)
	_ok(game.player_assembly == h0.asm, "焦点切回 P1 后指回 P1 的车")

	game._focus_hub(1)
	var own = h1.asm
	game.player_assembly = null                 # 往"当前玩家"写空
	_ok(h1.asm == null and is_instance_valid(h0.asm), "写回只落到焦点 hub，不碰别人")
	h1.asm = own                                # 还原，后面的用例还要用
	game._focus_hub(0)


## 输入隔离：只给 P2 喂满油门，P1 必须纹丝不动。这是"两台车各吃各的输入"的硬证据。
func _t_input_isolation() -> void:
	var h0 = game.hubs[0]
	var h1 = game.hubs[1]
	if not (is_instance_valid(h0.asm) and is_instance_valid(h1.asm)):
		_ok(false, "两台测试车都在场（缺车，跳过隔离测试）")
		return
	_freeze_others([h0.asm, h1.asm])
	# 先把被喂输入的那台挪到空地：贴着墙起步，"没动"分不清是输入没到还是被墙顶住
	h1.asm.global_position = _clear_spot(h1.asm.global_position, [h0.asm])
	h1.asm.linear_velocity = Vector2.ZERO
	for _i in 2:
		await get_tree().physics_frame
	h1.controller.source = ConstantThrottle.new()

	var p0: Vector2 = h0.asm.global_position
	var p1: Vector2 = h1.asm.global_position
	for _i in 30:
		await get_tree().physics_frame
	var d1: float = h1.asm.global_position.distance_to(p1)
	var d0: float = h0.asm.global_position.distance_to(p0)
	_ok(d1 > 5.0, "被喂输入的车真的动了（%.1f px，末速 %.1f）" % [d1, h1.asm.linear_velocity.length()])
	_ok(d0 < 2.0, "另一台车没被串到（%.2f px）" % d0)


## 车毁不等于人没：只清掉那个 hub 的载具，hub 留着等重连。
## 可见性归客户端（DESIGN：服务端只广播坐标，镜头与遮挡各端自己算）。
## 黑幕的眼睛必须是"本机玩家那台车"，联机客户端就是 hello 分给我的影子体。
func _t_client_vision() -> void:
	if game._fog == null:
		_ok(false, "有黑幕层可测（缺，跳过）")
		return
	if not game.vision_limited():
		_ok(true, "本关不限制视野（黑幕本就不该出现）")
		return
	var prev_mode: int = NetSession.mode
	var asm = game.hubs[0].asm
	NetSession.mode = NetSession.CLIENT
	NetSession.my_net_id = 4242
	game._net_my_body = asm
	game._update_player_vision(0.016)
	_ok(game._fog.enabled, "客户端：黑幕按自己那台车在本地算（不靠服务端）")
	# 没有自己的车 = 不画黑幕（否则会拿别人车的位置当眼睛）
	game._net_my_body = null
	game._update_player_vision(0.016)
	_ok(not game._fog.enabled, "客户端还没有自己的车时不画黑幕")
	NetSession.my_net_id = -1
	NetSession.mode = prev_mode


## 客户端面板：影子体必须能"改接线"——行是 default/override，不是一片"未接入"。
func _t_client_panel() -> void:
	var prev_mode: int = NetSession.mode
	var src = game.hubs[0].asm
	var e: Dictionary = {}
	for b in PuppetWorld.capture(game)["bodies"]:
		if int(b["id"]) == int(src.net_id):
			e = b.duplicate(true)
	if e.is_empty():
		_ok(false, "抓得到本机车的快照体（缺，跳过）")
		return
	e["id"] = 9090
	PuppetWorld.apply(game, {"bodies": [e]})
	var proxy = null
	for a in game.assemblies:
		if is_instance_valid(a) and int(a.net_id) == 9090:
			proxy = a
	_ok(proxy != null, "自己的车作为影子体建出来了")
	if proxy == null:
		return
	NetSession.mode = NetSession.CLIENT
	NetSession.my_net_id = 9090
	game._net_my_body = null
	game._net_track_my_body()
	_ok(game._net_my_body == proxy and bool(proxy.controlled),
		"客户端认领自己的车，并恢复控制权语义")
	# 认领之后必须可编辑：不再是一片"未接入"（off）
	var v2 = ViewBuilder.build(proxy, {"model_name": "X"}, game._signal_tree_groups())
	var off := 0
	for row in v2.signal_inputs:
		if String(row["state"]) == "off":
			off += 1
	_ok(v2.signal_inputs.size() > 0 and off == 0,
		"客户端自己的车：面板行都可编辑（%d 行，%d 行未接入）" % [v2.signal_inputs.size(), off])
	# 收尾：相机搬回本机车、恢复可见性
	var cam = game.hubs[0].camera
	if is_instance_valid(cam) and is_instance_valid(game.hubs[0].asm):
		cam.reparent(game.hubs[0].asm, false)
		cam.position = Vector2.ZERO
	game._net_my_body = null
	NetSession.my_net_id = -1
	NetSession.mode = prev_mode
	for a in game.assemblies:
		if is_instance_valid(a):
			a.visible = true


## 接线的完整回路：服务端改 → 捕获 → 编码 → 解码 → 影子体写回。
## 任何一环断了，客户端就是"车按新接线开，面板还显示旧的"。
func _t_override_loop() -> void:
	var asm = game.hubs[1].asm
	if not is_instance_valid(asm):
		_ok(false, "P2 有车可改接线（缺，跳过）")
		return
	var core = asm.controller_module
	asm.set_signal_override(core, &"turn", core, &"steer")
	var snap: Dictionary = PuppetWorld.capture(game)
	var keep: Array = []
	for b in snap["bodies"]:
		if int(b["id"]) == int(asm.net_id):
			var c: Dictionary = b.duplicate(true)
			c["id"] = 8080
			keep.append(c)
	_ok(keep.size() == 1 and keep[0]["ov"].size() == 1, "捕获里带上了接线覆盖")
	var back = SnapshotCodec.decode(SnapshotCodec.encode({"bodies": keep}, 1))
	_ok(back["ok"] and back["bodies"][0]["ov"].size() == 1
		and String(back["bodies"][0]["ov"][0]["port"]) == "turn",
		"接线覆盖经过编解码还在")
	PuppetWorld.apply(game, back)
	var proxy = null
	for a in game.assemblies:
		if is_instance_valid(a) and int(a.net_id) == 8080:
			proxy = a
	_ok(proxy != null and proxy.get_signal_override(proxy.modules[0], &"turn") != null,
		"接线覆盖落到影子体（面板读到的就是它）")
	# 收尾
	asm.set_signal_override(core, &"turn", null, &"")
	for a in game.assemblies:
		if is_instance_valid(a):
			a.visible = true
	if proxy != null:
		proxy.visible = false


func _t_destroy_keeps_hub() -> void:
	var h1 = game.hubs[1]
	var asm = h1.asm
	if not is_instance_valid(asm):
		_ok(false, "P2 有车可毁（缺车，跳过）")
		return
	# 直接调引擎的处理函数，不走 bus：bus 会触发音效，headless 退出时播放中的流会报"资源仍在使用"
	game._on_assembly_destroyed(asm)
	_ok(h1.asm == null, "P2 的车毁了，hub 的装配体置空")
	_ok(game.hubs.size() >= 2, "hub 数量不变（人还在）")
	_ok(is_instance_valid(game.hubs[0].asm), "P1 的车完全不受影响")


## 视图模型（L5）：HUD 唯一的数据源必须是**纯数据**。
## 这一条不是形式主义：客户端上没有刚体也没有模块对象，视图里漏进一个引用，
## 联机时 HUD 就会在"这台车还没同步到"的那一帧崩掉。
func _t_view_model() -> void:
	var asm = game.player_assembly
	if not is_instance_valid(asm):
		_ok(false, "焦点玩家有车（缺车，跳过视图模型测试）")
		return
	var session := {"model_name": "X", "score": 3, "kills_goal": 4, "destroyed": 5}
	var v = ViewBuilder.build(asm, session, game._signal_tree_groups())

	_ok(v.has_vehicle, "视图模型认得出焦点玩家有车")
	_ok(v.model_name == "X" and v.score == 3 and v.kills_goal == 4 and v.destroyed == 5,
		"会话级读数原样带进视图")
	_ok(v.module_count == asm.modules.size(), "模块数与刚体一致（%d）" % v.module_count)
	_ok(absf(v.speed - asm.linear_velocity.length()) < 0.01, "速度与刚体一致")
	_ok(v.modules.size() == asm.modules.size(), "逐模块快照块数一致")

	# 硬契约：视图里一个引擎对象都不许有（含嵌套的数组 / 字典）
	var leaked := ""
	for p in v.get_property_list():
		if (int(p["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		var val = v.get(p["name"])
		if _holds_object(val):
			leaked += String(p["name"]) + " "
	_ok(leaked == "", "视图模型不含任何对象引用%s" % ("" if leaked == "" else "（漏了：%s）" % leaked))

	# 车被打爆后：会话读数还在，车的部分清空
	var dead = ViewBuilder.build(null, session, [])
	_ok(not dead.has_vehicle and dead.model_name == "X", "没有车时视图仍带会话读数")

	# 面板只读视图：真建一次控件，确认行数与视图行数对得上
	var panel = SignalPanelScript.new()
	add_child(panel)
	panel.view = v
	SignalPanelScript._collapsed = false
	panel.refresh()
	_ok(panel._in_box.get_child_count() == v.signal_inputs.size(),
		"信号面板输入行数与视图一致（%d）" % panel._in_box.get_child_count())
	_ok(panel._out_box.get_child_count() == v.signal_outputs.size(),
		"信号面板输出行数与视图一致（%d）" % panel._out_box.get_child_count())
	panel.queue_free()
	SignalPanelScript._collapsed = true

	# 出力控制台：读数来自视图，写走回调（面板不认刚体）
	var console = PowerConsoleScript.new()
	add_child(console)
	console.view = v
	var written := [-1.0]
	console.on_output_scale = func(x: float) -> void: written[0] = x
	console._refresh_fuel()
	console._on_master(0.5)
	_ok(written[0] > 0.49 and written[0] < 0.51, "总出力滑条经回调写出（%.2f）" % written[0])
	console._sig = ""
	console._rebuild_if_changed()
	var rows := 0
	for m in v.modules:
		if bool(m["thrusters"]):
			rows += 1
	_ok(console._detail_box.get_child_count() == rows,
		"分模块限幅行数 = 带推进器的模块数（%d）" % rows)
	console.queue_free()

	# 写路径：面板只报"哪块模块哪个口接到了哪"，引擎按 uid 落笔（联机时这里是发命令）
	var slot: Dictionary = {}
	var opts: Array = []
	for e in v.signal_inputs:
		var o: Array = game._signal_pick_options(int(e["uid"]), String(e["port"]))
		if not o.is_empty():
			slot = e
			opts = o
			break
	if slot.is_empty():
		_ok(false, "逻辑树上至少有一个能改接线的输入槽")
		return
	_ok(true, "下拉候选按 uid 取得到（%d 条）" % opts.size())
	game._apply_signal_override(int(slot["uid"]), String(slot["port"]),
		int(opts[0]["uid"]), String(opts[0]["semantic"]))
	var v2 = ViewBuilder.build(asm, session, game._signal_tree_groups())
	_ok(_input_state(v2, int(slot["uid"]), String(slot["port"])) == "override",
		"改接线后视图里这一路变成 override")
	game._apply_signal_override(int(slot["uid"]), String(slot["port"]), -1, "")
	var v3 = ViewBuilder.build(asm, session, game._signal_tree_groups())
	_ok(_input_state(v3, int(slot["uid"]), String(slot["port"])) == "default",
		"取消接线后回到 default（视图跟着回落）")


## 「我的车」的边界：hub 不是本地人时，本机**没有**载具。
## HUD / 信号面板 / 出力控制台都以它为准——没有车就必须是空的，
## 绝不能拿"正在观看的那台车"冒充（否则客户端的接线会写到房主车上）。
func _t_local_vehicle_gate() -> void:
	var h0 = game.hubs[0]
	var was := bool(h0.is_local)
	h0.is_local = false
	_ok(game._local_assembly() == null, "hub 不是本地人时本机没有载具")
	_ok(game._signal_tree_groups().is_empty(), "没有本机载具时信号树为空（面板没有行）")
	_ok(game._console_target() == null, "没有本机载具时出力控制台没有目标")
	game._update_hud()
	_ok(game._view != null and not game._view.has_vehicle, "没有本机载具时视图模型为空（HUD 不崩）")
	_ok(game.signal_panel != null and not game.signal_panel.view.has_vehicle,
		"客户端信号面板跟着变空")
	_ok(game.power_console != null and not game.power_console.view.has_vehicle,
		"客户端出力控制台跟着变空")
	_ok(game._net_apply_command(-1, CommandScript.make(CommandScript.T_REPAIR))
		== CommandScript.NO_HUB, "没有槽位的连接发命令一律被拒（不会落到别人的车上）")

	h0.is_local = was
	game._update_hud()
	_ok(game._local_assembly() == game.player_assembly, "恢复 is_local 后仍是焦点那台车")


func _input_state(v, uid: int, port: String) -> String:
	for e in v.signal_inputs:
		if int(e["uid"]) == uid and String(e["port"]) == port:
			return String(e["state"])
	return ""


## 递归找"这坨数据里有没有引擎对象"。
func _holds_object(val) -> bool:
	match typeof(val):
		TYPE_OBJECT:
			return true
		TYPE_DICTIONARY:
			for k in val.keys():
				if _holds_object(val[k]):
					return true
		TYPE_ARRAY:
			for e in val:
				if _holds_object(e):
					return true
	return false


## 输入上行（L2）：协议往返 → 收件箱语义 → 真的驱动服务器上的一台车。
## 这一层之后，"客户端按键 → 服务器上的车动"就只剩传输实现了。
func _t_input_uplink() -> void:
	var f := InputFrame.new()
	f.throttle = 0.6
	f.steer = -0.4
	f.strafe = 0.2
	f.fire = true
	f.handbrake = true
	var buf := InputCodec.encode(f, 42)
	_ok(buf.size() == InputCodec.SIZE, "输入包定长（%d 字节）" % buf.size())
	var r := InputCodec.decode(buf)
	_ok(r["ok"] and int(r["tick"]) == 42, "往返后 tick 不变（%d）" % int(r["tick"]))
	var g: InputFrame = r["frame"]
	_ok(is_equal_approx(g.throttle, 0.6) and is_equal_approx(g.steer, -0.4)
		and is_equal_approx(g.strafe, 0.2), "往返后油门/转向/横移一致")
	_ok(g.fire and g.handbrake, "按键位往返正确")
	# 瞄准点（v2）：世界坐标随帧上行，服务端拿它替玩家瞄准（绝不拿自己的鼠标）
	var fa := InputFrame.new()
	fa.mouse_world = Vector2(120.0, -40.0)
	var ra := InputCodec.decode(InputCodec.encode(fa, 44))
	_ok(ra["ok"] and Vector2(ra["frame"].mouse_world).distance_to(Vector2(120.0, -40.0)) < 0.01,
		"瞄准点随输入帧往返")
	_ok(not InputFrame.new().has_aim(), "没有瞄准点的帧 = 不提供鼠标（回落到空帧语义）")

	# 坏包 = "这一帧没收到"，不是"收到一堆零"，更不能崩
	var bad1 := buf.duplicate()
	bad1[0] = 0
	_ok(not InputCodec.decode(bad1)["ok"], "魔数不对的包被拒收")
	var bad2 := buf.duplicate()
	bad2[2] = InputCodec.VERSION + 1
	_ok(not InputCodec.decode(bad2)["ok"], "版本不对的包被拒收")
	_ok(not InputCodec.decode(buf.slice(0, 10))["ok"], "截断包被拒收（不崩）")
	# NaN 绝不能进物理：位置会被算爆，整块画面跟着失效
	var nan_buf := InputCodec.encode(f, 43)
	nan_buf.encode_float(8, NAN)
	_ok(not InputCodec.decode(nan_buf)["ok"], "含 NaN 的包被拒收")

	var inbox = InputInbox.new()
	_ok(inbox.latest(3).is_idle(), "没收到过包时交空帧（松开一切，不沿用别人的输入）")
	_ok(inbox.receive(3, InputCodec.encode(_throttle_frame(1.0), 7)), "第一个包被采纳")
	_ok(not inbox.receive(3, InputCodec.encode(_throttle_frame(-1.0), 7)), "同一 tick 的重复包被丢（幂等）")
	_ok(not inbox.receive(3, InputCodec.encode(_throttle_frame(-1.0), 2)), "迟到的旧包被丢")
	_ok(is_equal_approx(inbox.latest(3).throttle, 1.0), "旧包不覆盖已生效的新帧")
	_ok(inbox.receive(3, InputCodec.encode(_throttle_frame(0.5), 12)),
		"跳号的包照样采纳（丢包只是少一次覆盖）")
	_ok(inbox.last_tick(3) == 12 and inbox.dropped == 2, "统计对得上（丢 %d 个）" % inbox.dropped)

	# 端到端：把字节喂给收件箱，服务器上那台车真的动起来
	var h1 = game.hubs[1]
	if not is_instance_valid(h1.asm) or h1.controller == null:
		_ok(false, "第二台车与控制器在场（缺车，跳过端到端）")
		return
	_freeze_others([game.hubs[0].asm, h1.asm])
	h1.asm.global_position = _clear_spot(h1.asm.global_position, [game.hubs[0].asm])
	h1.asm.linear_velocity = Vector2.ZERO
	var net_src := InputSources.Network.new()
	net_src.inbox = inbox
	net_src.slot = h1.slot
	h1.controller.source = net_src
	for _i in 2:
		await get_tree().physics_frame

	var start: Vector2 = h1.asm.global_position
	_ok(inbox.receive(h1.slot, InputCodec.encode(_throttle_frame(1.0), 100)), "端到端包被采纳")
	for _i in 30:
		await get_tree().physics_frame
	var moved: float = h1.asm.global_position.distance_to(start)
	_ok(moved > 5.0, "客户端发包后服务器上的车真的动（%.1f px）" % moved)


func _throttle_frame(t: float) -> InputFrame:
	var f := InputFrame.new()
	f.throttle = t
	return f


## 快照下行（L4 最小版）：捕获 → 编码 → 解码 → 套用。
## 这就是"客户端只观看"的全部数学：服务器说它在哪，客户端就把车摆在哪。
func _t_snapshot() -> void:
	var asm = game.player_assembly
	if not is_instance_valid(asm):
		_ok(false, "焦点玩家有车（缺车，跳过快照测试）")
		return
	asm.global_position = Vector2(140.0, -60.0)
	asm.rotation = 0.5
	var snap = PuppetWorld.capture(game)
	var found := {}
	for e in snap["bodies"]:
		if int(e["id"]) == int(asm.net_id):
			found = e
	_ok(not found.is_empty(), "快照里有这台车（net_id=%d）" % asm.net_id)
	_ok(found["modules"].size() == asm.modules.size(), "快照带的模块数与刚体一致")

	var buf := SnapshotCodec.encode(snap, 7)
	var back := SnapshotCodec.decode(buf)
	_ok(back["ok"] and int(back["tick"]) == 7 and back["bodies"].size() == snap["bodies"].size(),
		"快照往返：tick 与实体数不变")
	_ok(not SnapshotCodec.decode(buf.slice(0, 5))["ok"], "截断的快照被拒收（不崩）")

	# 套用：先把车挪走，再套回快照的值，位姿必须复原（smooth=1 = 直接落位）
	asm.global_position = Vector2(800.0, 800.0)
	asm.rotation = 0.0
	PuppetWorld.apply(game, back, 1.0)
	_ok(asm.global_position.distance_to(Vector2(140.0, -60.0)) < 0.01,
		"套用后位置复原（%.1f, %.1f）" % [asm.global_position.x, asm.global_position.y])
	_ok(absf(asm.rotation - 0.5) < 0.01, "套用后朝向复原（%.2f rad）" % asm.rotation)

	# 模块要带 def id 与局部变换：客户端只有这两项才能把"本端没有的实体"建出来
	var first_mod: Dictionary = {}
	for e in back["bodies"]:
		if int(e["id"]) == int(asm.net_id) and not e["modules"].is_empty():
			first_mod = e["modules"][0]
	_ok(not first_mod.is_empty() and String(first_mod["def"]) == String(asm.modules[0].def.id),
		"快照带着模块 def id（%s）" % String(first_mod.get("def", "")))
	_ok((first_mod["xf"] as Transform2D).origin.distance_to(asm.modules[0].local_xform.origin) < 0.01,
		"快照带着模块局部变换")

	# 客户端建影子体：本机没有的 id + 一个真实 def → 现场烘一个只显示不模拟的实体
	var fake_id := 4242
	PuppetWorld.apply(game, {"bodies": [{
		"id": fake_id, "pos": Vector2(50.0, 50.0), "rot": 0.0, "vel": Vector2.ZERO,
		"modules": [{"uid": 1, "hp": 1.0, "state": 0, "def": "core:bullet", "xf": Transform2D.IDENTITY}],
	}]}, 1.0)
	var proxy = null
	for a in game.assemblies:
		if is_instance_valid(a) and int(a.net_id) == fake_id:
			proxy = a
			break
	_ok(proxy != null, "客户端能按 def id 现场建出服务端新实体（影子体）")
	if proxy != null:
		_ok(proxy.freeze and proxy.collision_layer == 0, "影子体冻结且不参与碰撞")
		game.assemblies.erase(proxy)
		proxy.queue_free()


## 插值缓冲与实体增删（L4 的关键语义）：
## 画面永远显示"过去某一刻"，且服务端销毁的实体在客户端必须跟着消失。
func _t_snapshot_buffer() -> void:
	var buf = SnapshotBuffer.new()
	_ok(buf.sample(1000).is_empty(), "空缓冲取帧返回空（不冒充有数据）")
	buf.push({"bodies": [_body(5, Vector2(0, 0), 0.0)]}, 1000)
	buf.push({"bodies": [_body(5, Vector2(100, 0), PI)]}, 1050)
	var mid: Dictionary = buf.sample(1025, 0)
	var mx: float = (mid["bodies"][0]["pos"] as Vector2).x
	_ok(mid["bodies"].size() == 1 and mx > 49.0 and mx < 51.0, "两帧之间插值到中点（x≈%.0f）" % mx)
	var delayed: Dictionary = buf.sample(1125, 120)
	var dx: float = (delayed["bodies"][0]["pos"] as Vector2).x
	_ok(absf(dx - 10.0) < 1.5, "按 120ms 延迟取样（x≈%.0f）" % dx)
	var clamped: Dictionary = buf.sample(9000, 0)
	_ok((clamped["bodies"][0]["pos"] as Vector2).x > 99.0, "超出最新帧不外推（钳在最后一帧）")
	# 接线覆盖不是连续量，但插值也**不能丢**：丢了面板会一直显示旧接线（车却按新接线开）
	var wired := _body(5, Vector2(200, 0), 0.0)
	wired["ov"] = [{"uid": 1, "src": 1, "port": "turn", "sem": "steer"}]
	buf.push({"bodies": [wired]}, 1100)
	var mixed: Dictionary = buf.sample(1075, 0)
	_ok(mixed["bodies"][0].get("ov", []).size() == 1,
		"插值后接线覆盖还在（面板不会退回旧接线）")

	# 实体增删：快照里没有 = 服务端销毁了
	var asm = game.player_assembly
	if not is_instance_valid(asm):
		_ok(false, "焦点玩家有车（缺车，跳过去同步测试）")
		return
	asm.visible = true
	PuppetWorld.apply(game, {"bodies": []}, 1.0)
	_ok(not asm.visible, "快照里没有的实体 → 客户端隐藏（服务端销毁就跟着消失）")
	PuppetWorld.apply(game, {"bodies": [_body(asm.net_id, asm.global_position, 0.0)]}, 1.0)
	_ok(asm.visible, "同一 id 再次出现 → 重新显示")
	PuppetWorld.apply(game, {"bodies": [_body(999999, Vector2.ZERO, 0.0)]}, 1.0)
	_ok(PuppetWorld.unknown == 1, "本机没有的实体只记账不崩（未识别 %d）" % PuppetWorld.unknown)
	# 收尾：用真实快照把场上一切恢复显示，后面的用例还要用车
	PuppetWorld.apply(game, PuppetWorld.capture(game), 1.0)


## 真实子弹：服务端生成 → 快照 → 客户端（本机先删掉这颗弹）能按快照把它建回来。
## 这条用例把"看不见子弹"拆成两半来定位：能建 = 客户端侧没问题，问题在链路；
## 建不出来 = def 解析或烘体那条路有问题。
func _t_bullet_proxy() -> void:
	if game.combat == null:
		_ok(false, "战斗服务在场")
		return
	game.combat.spawn_bullet(
		Vector2(0.0, 300.0), Vector2.RIGHT, 300.0,
		DefRegistry.make(&"bullet"), Types.Faction.HOSTILE, null)
	var bullet = null
	for a in game.assemblies:
		if is_instance_valid(a) and a.modules.size() == 1 and bool(a.modules[0].def.ballistic):
			bullet = a
			break
	if bullet == null:
		_ok(false, "子弹被生成进 assemblies")
		return
	_ok(true, "子弹被生成进 assemblies（net_id=%d）" % bullet.net_id)
	var bid := int(bullet.net_id)
	var snap = PuppetWorld.capture(game)
	# 模拟"客户端根本没有这颗子弹"
	game.assemblies.erase(bullet)
	bullet.queue_free()
	await get_tree().process_frame
	PuppetWorld.apply(game, snap, 1.0)
	var back = null
	for a in game.assemblies:
		if is_instance_valid(a) and int(a.net_id) == bid:
			back = a
			break
	_ok(back != null, "客户端能按快照建出子弹（影子体）")
	_ok(back != null and back.modules.size() == 1 and String(back.modules[0].def.id) == "core:bullet",
		"影子体的模块 def 与快照一致")
	if back != null:
		game.assemblies.erase(back)
		back.queue_free()


## 特效通道：爆炸圈 / 激光是"服务端裁决的视觉后果"，必须按 scope 决定下不下发。
## 影子体的模块 uid 必须等于服务端快照里的 uid：
## hp/state 是按 uid 回写的，命令里的 uid 也要对得上服务器——错了就"看着有车，血条不动"。
func _t_proxy_uid() -> void:
	var src = game.hubs[0].asm.modules[0]
	var e := {
		"id": 4242, "pos": Vector2(400.0, 0.0), "rot": 0.0, "vel": Vector2.ZERO,
		"modules": [{
			"uid": 77777, "hp": 3.0, "state": 0, "def": String(src.def.id),
			"xf": Transform2D.IDENTITY,
		}],
	}
	PuppetWorld.apply(game, {"bodies": [e]})
	var proxy = null
	for a in game.assemblies:
		if is_instance_valid(a) and int(a.net_id) == 4242:
			proxy = a
			break
	_ok(proxy != null, "影子体按快照就地建出来了")
	if proxy == null:
		return
	_ok(int(proxy.modules[0].uid) == 77777,
		"影子体模块 uid 跟服务端一致（%d）" % int(proxy.modules[0].uid))
	_ok(absf(float(proxy.modules[0].hp) - 3.0) < 0.001,
		"影子体血量按快照写入（%.1f）" % float(proxy.modules[0].hp))
	# 接线随快照下来：客户端面板要显示"服务端真实接线"，自己推不出来
	var e2: Dictionary = e.duplicate(true)
	e2["ov"] = [{"uid": 77777, "src": 77777, "port": "turn", "sem": "steer"}]
	PuppetWorld.apply(game, {"bodies": [e2]})
	_ok(proxy.get_signal_override(proxy.modules[0], &"turn") != null,
		"快照里的接线覆盖写进了影子体")
	var port_turn = null
	for p in proxy.modules[0].def.input_ports:
		if p.id == &"turn":
			port_turn = p
	if port_turn != null:
		_ok(String(proxy.resolve_source(proxy.modules[0], port_turn)["state"]) == "override",
			"面板看到的是 override（不是本地默认值）")
	# 玩家车用的每一块 def 都必须在登记表里：缺一个，客户端就会把整块画成通用弹体
	# （症状：服务端车完整，客户端"只有几个点"）。
	var missing: Array = []
	for m in game.hubs[0].asm.modules:
		if DefRegistry.make(m.def.id) == null:
			missing.append(String(m.def.id))
	_ok(missing.is_empty(), "玩家车的每块 def 都登记过%s" % (
		"" if missing.is_empty() else "（缺：%s）" % String(", ".join(missing))))
	# 收尾：apply 会把快照里没有的实体隐藏，这里恢复，别影响后面的用例
	for a in game.assemblies:
		if is_instance_valid(a):
			a.visible = true
	proxy.queue_free()


func _t_fx() -> void:
	Fx.clear()
	Fx.blast(Vector2(10.0, 20.0), 30.0, Color(1.0, 0.5, 0.2, 0.3), 0.2, Fx.GLOBAL, 77)
	Fx.blast(Vector2(-5.0, 0.0), 8.0, Color.WHITE, 0.2, Fx.LOCAL, 78)
	_ok(Fx.net_list().size() == 1, "只有全局特效进下行表（本机可见的不占带宽）")

	var back := SnapshotCodec.decode(SnapshotCodec.encode({"bodies": [], "effects": Fx.net_list()}, 11))
	var fx: Array = back["effects"]
	_ok(back["ok"] and fx.size() == 1 and int(fx[0]["key"]) == 77, "特效随快照往返（key 不变）")
	_ok(absf(float(fx[0]["radius"]) - 30.0) < 0.01, "特效半径往返一致（%.1f）" % float(fx[0]["radius"]))

	Fx.clear()
	Fx.apply_remote(fx)
	Fx.apply_remote(fx)
	_ok(Fx.count() == 1, "客户端按 key 去重（同一条激光续命不重复建）")
	Fx.step(0.5)
	_ok(Fx.count() == 0, "超过 ttl 自动消失（不需要销毁包）")
	Fx.clear()


func _body(id: int, pos: Vector2, rot: float) -> Dictionary:
	return {"id": id, "pos": pos, "rot": rot, "vel": Vector2.ZERO, "modules": []}


## 命令层（L3）：协议往返 → 客户端停等 → 服务端有序幂等 → 真的落到引擎 → 越权拒绝。
## 这一层的核心不是"能发出去"，而是"重发不能把炮塔切两次、也不能切到别人的车上"。
func _t_commands() -> void:
	var cmd := CommandScript.make(CommandScript.T_SIGNAL_OVERRIDE, 77, "turn", 88, "steer")
	cmd["seq"] = 5
	var back := CommandScript.decode(CommandScript.encode(cmd))
	var g: Dictionary = back["cmd"]
	_ok(back["ok"] and int(g["seq"]) == 5 and int(g["type"]) == CommandScript.T_SIGNAL_OVERRIDE,
		"命令往返：seq / type 不变")
	_ok(int(g["uid"]) == 77 and String(g["port"]) == "turn"
		and int(g["src_uid"]) == 88 and String(g["semantic"]) == "steer",
		"命令往返：接线载荷不变")
	var plain := CommandScript.decode(CommandScript.encode(CommandScript.make(CommandScript.T_REPAIR)))
	_ok(plain["ok"] and int(plain["cmd"]["uid"]) == -1 and int(plain["cmd"]["src_uid"]) == -1,
		"不指定 uid 的命令往返后仍是 -1")
	var bad := CommandScript.encode(cmd)
	bad[0] = 0
	_ok(not CommandScript.decode(bad)["ok"], "魔数不对的命令包被拒收")
	_ok(not CommandScript.decode(CommandScript.encode(cmd).slice(0, 10))["ok"],
		"截断的命令包被拒收（不崩）")
	var ack := CommandScript.decode_ack(CommandScript.encode_ack(9, CommandScript.NOT_OWNED))
	_ok(ack["ok"] and int(ack["seq"]) == 9 and int(ack["code"]) == CommandScript.NOT_OWNED,
		"回执往返：seq + 结果码")
	var hello := CommandScript.decode_hello(CommandScript.encode_hello(3, 77))
	_ok(hello["ok"] and int(hello["slot"]) == 3 and int(hello["net_id"]) == 77,
		"hello 往返：槽位 + 载具 id")

	# 客户端停等：链路上同一时刻只有一条，回执队首才推进
	var ob = CommandOutbox.new()
	var s1: int = ob.push(CommandScript.make(CommandScript.T_REPAIR))
	var s2: int = ob.push(CommandScript.make(CommandScript.T_SWITCH_CIWS))
	_ok(s1 == 1 and s2 == 2, "seq 从 1 开始递增（%d, %d）" % [s1, s2])
	_ok(ob.tick(1000).size() == 1, "第一次只发队首")
	_ok(ob.tick(1050).size() == 0, "重发间隔没到不重复发")
	_ok(ob.tick(1200).size() == 1 and ob.retransmits == 1,
		"超时重发队首（重发 %d）" % ob.retransmits)
	_ok(not ob.on_ack(s2), "非队首的回执不推进队列")
	_ok(ob.on_ack(s1) and ob.tick(1300).size() == 1, "队首被确认后才发下一条")
	_ok(ob.on_ack(s2) and ob.pending() == 0, "全部确认后队列清空")

	# 服务端有序 + 幂等
	var ib = CommandInbox.new()
	_ok(ib.receive(_cmd_seq(1))["accept"], "seq=1 被采纳")
	var dup: Dictionary = ib.receive(_cmd_seq(1))
	_ok(not dup["accept"] and dup["ack"], "重复的 seq=1 不再执行，只补回执")
	var gap: Dictionary = ib.receive(_cmd_seq(3))
	_ok(not gap["accept"] and not gap["ack"], "跳号 seq=3 不执行也不回执（等前一条）")
	_ok(ib.receive(_cmd_seq(2))["accept"], "seq=2 到了就接着执行")
	_ok(ib.applied == 2 and ib.duplicates == 1 and ib.out_of_order == 1,
		"收件箱统计对得上（执行 %d · 重复 %d · 乱序 %d）" % [
			ib.applied, ib.duplicates, ib.out_of_order])

	# 真的落到引擎：把第二台车的一块打成残骸，用命令修回来
	var h = game.hubs[1] if game.hubs.size() > 1 else null
	if h != null and is_instance_valid(h.asm) and h.asm.modules.size() > 1:
		var m = h.asm.modules[h.asm.modules.size() - 1]
		game.lifecycle.damage(h.asm, m, m.hp + 1.0)
		_ok(m.state == Types.State.WRECK, "准备：末块模块被打成残骸")
		var code: int = game._net_apply_command(int(h.slot),
			CommandScript.make(CommandScript.T_REPAIR))
		_ok(code == CommandScript.OK and m.state == Types.State.ACTIVE,
			"修复命令真的落到服务器上的车（结果码 %d）" % code)
	else:
		_ok(false, "第二台车有可修复的模块（缺车，跳过落引擎测试）")

	_ok(game._net_apply_command(9999, CommandScript.make(CommandScript.T_REPAIR))
		== CommandScript.NO_HUB, "不存在的槽位被拒（NO_HUB）")
	if h != null and is_instance_valid(h.asm) and is_instance_valid(game.hubs[0].asm):
		var p1_uid: int = int(game.hubs[0].asm.modules[0].uid)
		var code2: int = game._net_apply_command(int(h.slot), CommandScript.make(
			CommandScript.T_SIGNAL_OVERRIDE, p1_uid, "turn", -1, ""))
		_ok(code2 == CommandScript.NOT_OWNED,
			"只能操作自己那棵树（拿 P1 的 uid 用 P2 的槽位 → %d）" % code2)
	_ok(game._net_apply_command(int(game.hubs[0].slot),
		CommandScript.make(CommandScript.T_RESERVED_DOCK)) == CommandScript.BAD_CMD,
		"B 类命令号保留但未实现（回 BAD_CMD）")


## 离开层（L6b 第一半）：掉线 = 那台车被回收。
## 不回收就会出现"旧的没消失、重连又来一台、两台都还挂着同一个客户端"。
func _t_leave() -> void:
	var hub_count: int = game.hubs.size()
	var slot := -1
	var asm = null
	if hub_count > 1:
		var h = game.hubs[hub_count - 1]
		slot = int(h.slot)
		asm = h.asm
	if slot < 0:
		_ok(false, "有可回收的远端 hub（缺，跳过离开测试）")
		return
	var core = asm.controller_module
	game._net_leave(slot)
	_ok(game.hubs.size() == hub_count - 1, "掉线后 hub 被回收（%d）" % game.hubs.size())
	var still := false
	for h in game.hubs:
		if int(h.slot) == slot:
			still = true
	_ok(not still, "槽位 %d 不再有 hub" % slot)
	_ok(not game.assemblies.has(asm), "那台车已从场上摘掉（快照里不会再出现）")
	_ok(game.players.slot_of_core(core) == -1, "核心与槽位的绑定也摘掉了（不留悬空引用）")


func _cmd_seq(seq: int) -> Dictionary:
	var c := CommandScript.make(CommandScript.T_REPAIR)
	c["seq"] = seq
	return c


## 加入层（L6a）：来了一条连接 → 服务端开一台**新的**车给他（不是把房主的车借出去），
## 槽位 / 载具 id 回传；他的输入帧进他自己的槽位；命令也只落在自己那台车上。
func _t_join() -> void:
	var hub_count: int = game.hubs.size()
	var r: Dictionary = game._net_join("127.0.0.1:9999")
	_ok(int(r["slot"]) >= 0 and int(r["net_id"]) >= 0,
		"加入：拿到槽位 %d · 载具 net_id %d" % [int(r["slot"]), int(r["net_id"])])
	_ok(game.hubs.size() == hub_count + 1, "加入：多了一个 hub（%d）" % game.hubs.size())
	if game.hubs.size() <= hub_count:
		return
	var hub = game.hubs[game.hubs.size() - 1]
	_ok(int(hub.slot) == int(r["slot"]) and is_instance_valid(hub.asm), "新 hub 有自己的车")
	_ok(not bool(hub.is_local), "远端玩家的车不是本机的（不抢相机 / HUD）")
	_ok(is_instance_valid(hub.camera) and not hub.camera.enabled,
		"远端玩家的相机不抢 current（房主视角不变）")
	_ok(is_instance_valid(game.hubs[0].asm)
		and hub.asm.global_position.distance_to(game.hubs[0].asm.global_position) > 100.0,
		"出生点没和 P1 叠在一起（%.0f px）" % (
			hub.asm.global_position.distance_to(game.hubs[0].asm.global_position)))

	# 输入上行：帧进收件箱 → 他自己的 Network 源立刻读到
	var f := InputFrame.new()
	f.throttle = 0.5
	f.steer = -0.25
	var t0 := Time.get_ticks_msec()
	NetSession.input_inbox.receive(int(hub.slot), InputCodec.encode(f, 1), t0)
	var got: InputFrame = hub.source.poll(0.0)
	_ok(absf(got.throttle - 0.5) < 0.001 and absf(got.steer + 0.25) < 0.001,
		"远端输入通过收件箱进了他自己的车（%.2f / %.2f）" % [got.throttle, got.steer])
	# 断链后不能拿"最后一帧满油门"一直开下去
	var stale: InputFrame = NetSession.input_inbox.latest(int(hub.slot), t0 + 600)
	_ok(absf(stale.throttle) < 0.001 and absf(stale.steer) < 0.001,
		"超过 %.0f 秒没新帧 = 松开一切（不保留旧油门）" % 0.5)
	var p1: InputFrame = game.hubs[0].source.poll(0.0)
	_ok(absf(p1.throttle) < 0.001 and absf(p1.steer) < 0.001, "P1 的输入不被串到")

	# 命令：落到他自己那台车上
	var m = hub.asm.modules[hub.asm.modules.size() - 1]
	game.lifecycle.damage(hub.asm, m, m.hp + 1.0)
	_ok(m.state == Types.State.WRECK, "准备：他的末块模块被打成残骸")
	var code: int = game._net_apply_command(int(hub.slot),
		CommandScript.make(CommandScript.T_REPAIR))
	_ok(code == CommandScript.OK and m.state == Types.State.ACTIVE,
		"命令落在自己那台车上（结果码 %d）" % code)


# ---------------------------------------------------------------- 工具

## 内容解析器（NETPLAY 第 2 步）：外部同名优先、缺文件回落 pck。
## 只测解析顺序本身；"loader 真的走它"由启动日志里的 `[content] ... ← 根` 验收。
func _t_content_resolver() -> void:
	var pck := "res://content"
	var roots: PackedStringArray = ContentResolver.roots()
	_ok(roots.size() >= 3 and roots[roots.size() - 1] == pck, "pck 永远是最后一个根（兜底）")
	_ok(roots.has("user://content"), "user://content 在根列表里")
	# 造一份"外置模块表"：内容只要能被原样读回，就说明解析顺序生效了
	var dir := "user://test_content"
	DirAccess.make_dir_recursive_absolute(dir.path_join("data"))
	var f := FileAccess.open(dir.path_join("data/modules.json"), FileAccess.WRITE)
	if f == null:
		_ok(false, "写得进临时内容目录（%s）" % dir)
		return
	f.store_string("{\"modules\": [], \"marker\": \"session-wins\"}")
	f.close()
	ContentResolver.set_session_root(dir)
	_ok(ContentResolver.source_of("data/modules.json") == dir, "会话缓存的同名文件优先于 pck")
	_ok(ContentResolver.read_text("data/modules.json").contains("session-wins"),
		"读到的确实是外部那一份")
	_ok(ContentResolver.source_of("data/vehicles.json") != dir,
		"会话根里没有的文件回落到更低优先级的根（不一定是 pck：本机内容目录也会命中）")
	_ok(ContentResolver.read_text("data/no_such_file.json").is_empty(),
		"哪儿都没有的文件读成空串（交给 loader 报错）")
	ContentResolver.set_session_root("")
	_ok(ContentResolver.source_of("data/modules.json") != dir, "撤掉会话缓存后不再从会话根读")
	DirAccess.remove_absolute(dir.path_join("data/modules.json"))
	DirAccess.remove_absolute(dir.path_join("data"))
	DirAccess.remove_absolute(dir)


## 内容清单（NETPLAY 第 3 步）：一关要哪些文件、每个文件什么角色/多大、
## 引用断了能不能顺着祖先链找到"是谁引用的"。
func _t_content_manifest() -> void:
	var m: Dictionary = ContentManifest.build(&"dock_demo")
	var names: PackedStringArray = ContentManifest.names(m)
	_ok(names.size() == 7, "清单覆盖 7 个内容文件（当前 %d）" % names.size())
	for want in ["data/level.json", "data/map.json", "data/npcs.json", "data/vehicles.json",
			"data/modules.json", "data/artifact_materials.json", "data/nature_materials.json"]:
		_ok(names.has(want), "清单含 %s" % want)
	var all_draw := true
	var size_ok := true
	for e in m["entries"]:
		if String(e["kind"]) != "draw":
			all_draw = false
		if int(e["size"]) <= 0:
			size_ok = false
	_ok(all_draw, "当前 7 个文件都是 draw（客户端缺了画不出来）")
	_ok(size_ok, "每个条目都带正的文件大小（指纹的地基）")
	_ok(ContentManifest.is_clean(m), "出厂内容没有缺文件 / 断引用")
	# 报错定位：不存在的关卡要被点名，并带上"从 level.json 走下来"的链
	var bad: Dictionary = ContentManifest.build(&"no_such_level")
	var broken: Array = bad["broken"]
	_ok(broken.size() == 1 and String(broken[0]["what"]).contains("no_such_level"),
		"未知关卡被点名（%s）" % (String(broken[0]["what"]) if broken.size() > 0 else "无"))
	var chain: PackedStringArray = broken[0]["chain"] if broken.size() > 0 else PackedStringArray()
	_ok(chain.has("data/level.json"), "未知关卡的链从 data/level.json 起")


## 单关文件（第 5 步的验收缺口）：一关可以只存在于 `data/levels/<id>.json`，
## 地图 / NPC / 载具 / 模块全部照旧复用。两条硬契约：
##   1) 有单关文件时关卡定义从它读（不再查 level.json）；
##   2) 清单必须把**这个文件本身**算进去——没有任何"引用"指向它，漏了客户端就不知道自己缺它。
func _t_external_level() -> void:
	var id := &"dock_demo"
	var lf := "data/levels/dock_demo.json"
	var base: Dictionary = ContentManifest.build(id)
	_ok(not ContentManifest.names(base).has(lf), "出厂内容没有单关文件（走 level.json 的表）")
	var dir := "user://test_level"
	_rm_tree(dir)
	var lv: Dictionary = LevelLoader.level_def(id).duplicate(true)
	lv["_marker"] = "external"
	if not _write_text(dir.path_join(lf), JSON.stringify(lv, "\t")):
		_ok(false, "写得进外部关卡文件（%s）" % dir)
		_rm_tree(dir)
		return
	ContentResolver.set_session_root(dir)
	_ok(String(LevelLoader.level_def(id).get("_marker", "")) == "external",
		"有单关文件时关卡定义从它读")
	var m: Dictionary = ContentManifest.build(id)
	_ok(ContentManifest.names(m).has(lf), "清单把单关文件算进去（%d 个文件）" % ContentManifest.names(m).size())
	_ok(ContentManifest.names(m).size() == ContentManifest.names(base).size() + 1,
		"只多这一个文件，其它引用全部复用")
	_ok(ContentManifest.is_clean(m), "外部关卡的引用完整（地图 / NPC / 载具都在）")
	ContentResolver.set_session_root("")
	_rm_tree(dir)
	_ok(String(LevelLoader.level_def(id).get("_marker", "")) == "", "撤掉会话根后回到内置关卡")


## 关卡文件（第 5 步补）：**一个 .json 就是一关的入口**，可以从任意文件夹加载。
## 三条契约：
##   1) 它引用的子 json 先找它所在目录，再找 exe 根 / pck；
##   2) 它**保留原名**发出去（`data/levels/<原名>`）并标 `kind=level`，客户端照名落、照标记加载；
##   3) 撤掉之后立刻回内置关卡，不残留在会话里。
func _t_level_file() -> void:
	var src := "user://test_lvlfile"
	_rm_tree(src)
	var lv: Dictionary = LevelLoader.level_def(&"dock_demo").duplicate(true)
	lv["id"] = "alt_level"
	lv["_marker"] = "file"
	var path := src.path_join("alt_level.json")
	if not _write_text(path, JSON.stringify(lv, "\t")):
		_ok(false, "写得进关卡文件（%s）" % path)
		_rm_tree(src)
		return
	# 同一目录里放一份"改过的" NPC 表：这一关必须用它，而不是 pck 那份
	_write_text(src.path_join("data/npcs.json"), ContentResolver.read_text("data/npcs.json") + "\n")
	ContentResolver.set_level_file(path)
	_ok(ContentResolver.level_file() == path, "关卡文件记住的是挑中的那个路径")
	var d: Dictionary = LevelLoader.level_def(&"dock_demo")
	_ok(String(d.get("id", "")) == "alt_level" and String(d.get("_marker", "")) == "file",
		"关卡定义来自选中的文件（id=%s）" % String(d.get("id", "")))
	_ok(ContentResolver.source_of("data/npcs.json") == src, "子 json 先找关卡所在目录")
	_ok(ContentResolver.level_name() == "data/levels/alt_level.json",
		"对外保留原名（%s）" % ContentResolver.level_name())
	_ok(ContentResolver.size_of(ContentResolver.level_name()) == ContentCache.file_size(path),
		"服务器按原名读得到那个文件")
	var m: Dictionary = ContentManifest.build(&"dock_demo")
	_ok(ContentManifest.names(m).has(ContentResolver.level_name()),
		"清单按原名发这一个文件（%d 个文件）" % ContentManifest.names(m).size())
	var kind := ""
	for e in m["entries"]:
		if String(e["name"]) == ContentResolver.level_name():
			kind = String(e["kind"])
	_ok(kind == "level", "这一条被标成 kind=level（客户端凭它知道加载哪个）")
	_ok(ContentManifest.level_entry(m["entries"]) == ContentResolver.level_name(),
		"客户端按目录就能认出这一局加载哪个（%s）" % ContentManifest.level_entry(m["entries"]))
	_ok(ContentManifest.is_clean(m), "关卡文件的引用完整（地图 / NPC / 载具都在）")
	ContentResolver.set_level_file("")
	_ok(String(LevelLoader.level_def(&"dock_demo").get("_marker", "")) == "", "撤掉关卡文件后回内置关卡")
	_ok(ContentResolver.source_of("data/npcs.json") != src, "关卡目录也一起撤了")
	_rm_tree(src)


## 内容协议（NETPLAY 第 4 步）：两类契约——消息往返、半帧/坏帧的边界。
func _t_content_protocol() -> void:
	var fp := "0123456789abcdef"
	var entries := [{"name": "data/a.json", "size": 123}, {"name": "data/b.json", "size": 456}]
	var w1 := ContentProtocol.take(ContentProtocol.welcome(fp, entries))
	var w := ContentProtocol.decode_welcome(w1["messages"][0]["body"])
	_ok(w["ok"] and String(w["fingerprint"]) == fp and (w["entries"] as Array).size() == 2,
		"WELCOME 往返（指纹 + 清单条数）")
	_ok(String(w["entries"][0]["name"]) == "data/a.json" and int(w["entries"][1]["size"]) == 456,
		"清单条目 name / size 原样带回")
	var rr := ContentProtocol.decode_request(
		ContentProtocol.take(ContentProtocol.request(3, 4096))["messages"][0]["body"])
	_ok(rr["ok"] and int(rr["index"]) == 3 and int(rr["offset"]) == 4096,
		"REQUEST 往返（index / offset）")
	var data := PackedByteArray([1, 2, 3, 4, 5])
	var cc := ContentProtocol.decode_chunk(
		ContentProtocol.take(ContentProtocol.chunk(2, 100, data, true))["messages"][0]["body"])
	_ok(int(cc["index"]) == 2 and int(cc["offset"]) == 100 and bool(cc["last"])
		and (cc["data"] as PackedByteArray) == data, "CHUNK 往返（含 last 与数据）")
	# 拆帧边界：半帧不许被当成一帧，补齐后才出一条消息
	var stream := ContentProtocol.request(1, 0)
	var cut := stream.size() - 2
	var r1 := ContentProtocol.take(stream.slice(0, cut))
	_ok((r1["messages"] as Array).is_empty(), "半帧留在缓冲里，不出消息")
	var r2 := ContentProtocol.take((r1["rest"] as PackedByteArray) + stream.slice(cut))
	_ok((r2["messages"] as Array).size() == 1, "补齐后半帧变成一条消息")
	var bad := stream.duplicate()
	bad[4] = 0x58
	_ok((ContentProtocol.take(bad)["messages"] as Array).is_empty(), "坏魔数的帧被丢掉，不炸")


## 内容通道（NETPLAY 第 4 步）：差集 + 真 TCP + 断线续传，全程本机 127.0.0.1。
## 落盘位置就是本机内容目录（exe 同级 `content/`），所以这里连"写坏了怎么办"一起测：
## 半截文件只能以 `.part` 存在 —— 内容目录是读根，绝不能让半截 JSON 露出去。
func _t_content_channel() -> void:
	var level := &"dock_demo"
	var m: Dictionary = ContentManifest.build(level)
	var dir: String = ContentCache.root()
	_wipe_cache(dir, m)
	var host = ContentHost.new()
	host.level_id = level
	host.port = 27411
	add_child(host)
	await get_tree().process_frame
	_ok(host.error == "", "内容服务端监听 :27411（%s）" % host.error)
	if host.error != "":
		return
	# 阶段 A：本机内容与服务器一致 → 差集应该一个字节都不走网络
	var c1 = ContentClient.new()
	add_child(c1)
	c1.start("127.0.0.1", 27411)
	await _await_client(c1, 900)
	_ok(c1.state == ContentClient.STATE_DONE, "第一次同步完成（%s）" % c1.error)
	_ok(c1.bytes_rx == 0, "内容一致时差集命中：网络传输 0 字节（实收 %d）" % c1.bytes_rx)
	_ok(c1.content_dir == dir, "落点是本机内容目录（%s）" % dir)
	# 本机已有同尺寸的文件：不下也不复制，内容目录里一个都不该多出来
	var extra := 0
	for e in m["entries"]:
		if ContentCache.file_size(dir.path_join(String(e["name"]))) >= 0:
			extra += 1
	_ok(extra == 0, "本机已有的文件既不下也不复制（内容目录新增 %d 个）" % extra)
	c1.queue_free()

	# 阶段 B：模拟"上次传到一半断线"——盘上只有一个半截 `.part`
	var rel := "data/modules.json"
	var want := ContentResolver.size_of(rel)
	var quarter := want / 4
	var path := dir.path_join(rel)
	var part := ContentCache.part_of(path)
	ContentCache.discard(path)
	ContentCache.discard(part)
	ContentCache.write_at(part, 0, ContentResolver.read_bytes(rel).slice(0, quarter))
	_ok(ContentCache.file_size(part) == quarter, "准备：半截文件只以 .part 存在（%d / %d）" % [quarter, want])

	# 阶段 C：新客户端开始续传，收到第一块就掐线
	var c2 = ContentClient.new()
	add_child(c2)
	c2.start("127.0.0.1", 27411)
	var guard := 0
	while c2.bytes_rx == 0 and guard < 600:
		await get_tree().process_frame
		guard += 1
	c2.stop()
	_ok(c2.bytes_rx > 0, "掐线前已经收到一块（%d 字节）" % c2.bytes_rx)
	var mid := ContentCache.file_size(part)
	_ok(mid > quarter and mid < want, "断线时盘上还是半截（%d / %d 字节）" % [mid, want])
	_ok(ContentCache.file_size(path) == -1, "没写完之前正式文件不会出现（读根看不到半截）")
	c2.queue_free()

	# 阶段 D：再连一次 → 从半截处接着要，收完才改名成正式文件
	var c3 = ContentClient.new()
	add_child(c3)
	c3.start("127.0.0.1", 27411)
	await _await_client(c3, 900)
	_ok(c3.state == ContentClient.STATE_DONE, "续传完成（%s）" % c3.error)
	_ok(c3.resumed_bytes >= quarter, "续传直接用上盘上的半截（%d 字节）" % c3.resumed_bytes)
	_ok(c3.bytes_rx > 0 and c3.bytes_rx < want, "只补了缺的那段（%d / %d 字节）" % [c3.bytes_rx, want])
	_ok(ContentCache.file_size(path) == want, "收完才从 .part 改名成正式文件")
	_ok(ContentCache.file_size(part) == -1, "半截文件不留在内容目录里")
	_ok(FileAccess.get_file_as_bytes(path) == ContentResolver.read_bytes(rel),
		"续传后的字节与服务器一致")
	c3.queue_free()
	host.queue_free()
	_wipe_cache(dir, m)


## 落盘位置（NETPLAY 第 5 步）：客户端缺的文件必须补进**本机内容目录**（exe 同级 `content/`），
## 补完撤掉关卡选择也照样读得到 —— 这既是"玩过的人握着完整内容"，也是"自己就能开服"。
## 注意：同进程里客户端与房主共用一个 ContentResolver，所以这里测的是**落盘与可读**；
## 真正的线上字节由上一个用例的掐线续传、以及 NETPLAY.md 里的双进程验收负责。
func _t_content_landing() -> void:
	var level := &"dock_demo"
	var base: Dictionary = ContentManifest.build(level)
	if not ContentManifest.is_clean(base):
		_ok(false, "出厂内容干净（缺文件，跳掉落盘测试）")
		return
	# 造一个"服务器点名要、本机哪儿都没有"的关卡文件（走关卡别名，不进任何读根）
	var src := "user://test_landing"
	_rm_tree(src)
	var lv: Dictionary = LevelLoader.level_def(level).duplicate(true)
	lv["id"] = "landing_level"
	lv["_marker"] = "landing"
	var path := src.path_join("landing_level.json")
	if not _write_text(path, JSON.stringify(lv, "\t")):
		_ok(false, "写得进关卡文件（%s）" % path)
		_rm_tree(src)
		return
	ContentResolver.set_level_file(path)
	var mod: Dictionary = ContentManifest.build(level)
	var lname := ContentResolver.level_name()
	var dir: String = ContentCache.root()
	var landed := dir.path_join(lname)
	ContentCache.discard(landed)
	ContentCache.discard(ContentCache.part_of(landed))
	_ok(ContentManifest.names(mod).has(lname),
		"服务器清单里有这个关卡文件（%d 个文件）" % ContentManifest.names(mod).size())

	var host = ContentHost.new()
	host.level_id = level
	host.port = 27412
	add_child(host)
	await get_tree().process_frame
	_ok(host.error == "", "内容服务端监听 :27412（%s）" % host.error)
	if host.error == "":
		# 模拟"客户端是另一个进程"：它看不到房主点名的那个文件（房主已经把内容读进内存）
		ContentResolver.set_level_file("")
		var c = ContentClient.new()
		add_child(c)
		c.start("127.0.0.1", 27412)
		await _await_client(c, 900)
		_ok(c.state == ContentClient.STATE_DONE, "客户端同步完成（%s）" % c.error)
		_ok(c.bytes_rx > 0, "缺的那份是真的走网络过来的（%d 字节）" % c.bytes_rx)
		_ok(ContentCache.file_size(landed) == ContentCache.file_size(path),
			"服务器独有的文件落进本机内容目录（%s）" % landed)
		c.queue_free()
	host.queue_free()
	# 这份内容已经是"本机的"，必须直接从内容目录读到
	_ok(ContentResolver.source_of(lname) == dir,
		"从本机内容目录读（%s）" % ContentResolver.source_of(lname))
	_ok(String(LevelLoader.level_def(&"landing_level").get("_marker", "")) == "landing",
		"落盘那份能直接当关卡用（不用挂缓存）")
	# 收尾：删掉这份"外来的"关卡文件与临时内容，别污染后面的冒烟
	ContentCache.discard(landed)
	ContentCache.discard(ContentCache.part_of(landed))
	DirAccess.remove_absolute(dir.path_join("data/levels"))
	_rm_tree(src)


func _write_bytes(path: String, data: PackedByteArray) -> bool:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer(data)
	f.close()
	return true


func _write_text(path: String, text: String) -> bool:
	return _write_bytes(path, text.to_utf8_buffer())


## 递归删目录（不存在也照跑）。缓存目录里有 data/ 子目录，不能只删顶层文件。
func _rm_tree(dir: String) -> void:
	var d := DirAccess.open(dir)
	if d == null:
		return
	for f in d.get_files():
		DirAccess.remove_absolute(dir.path_join(f))
	for sub in d.get_directories():
		_rm_tree(dir.path_join(sub))
	DirAccess.remove_absolute(dir)


## 等客户端跑到"完成"或"失败"（或超时放弃，交给断言报）
func _await_client(c, frames: int) -> void:
	var guard := 0
	while c.state < ContentClient.STATE_DONE and guard < frames:
		await get_tree().process_frame
		guard += 1


## 清掉内容目录里这几个文件的落盘副本（正式文件 + `.part`）。目录不存在也照跑。
func _wipe_cache(dir: String, m: Dictionary) -> void:
	for e in m["entries"]:
		var p := dir.path_join(String(e["name"]))
		ContentCache.discard(p)
		ContentCache.discard(ContentCache.part_of(p))


## 冻结除指定车以外的一切刚体：让物理隔离测试不被 NPC / 碎片干扰。
func _freeze_others(keep: Array) -> void:
	for a in game.assemblies:
		if is_instance_valid(a) and not keep.has(a):
			a.freeze = true


## 场地只有 1 个 hub 时补一台，测试才有"两个人"可对比。
func _ensure_second_hub() -> void:
	if game.hubs.size() >= 2:
		return
	var anchor = game.player_assembly
	var base: Vector2 = anchor.global_position if is_instance_valid(anchor) else Vector2.ZERO
	var rot: float = anchor.rotation if is_instance_valid(anchor) else 0.0
	var pos := _clear_spot(base, [anchor])
	var def: ModuleDef = DemoDefs.demo_hull() if game.TEST_STAGE == 25 \
		else DemoDefs.model_def(game._current_model, game._player_needs_pose())
	var asm = game._make_player_assembly(def, pos, rot, game._stage_builtin_wireless(), false)
	game._open_hub(asm, ConstantThrottle.new(), "T2")


## 找一块空地：网格扫描，离所有 Nature 阻挡块 ≥ 120px，并尽量离 avoid 里的车远。
## 物理隔离测试必须从空地起步，否则"没动"分不清是输入没到还是被墙顶住。
func _clear_spot(anchor: Vector2, avoid: Array) -> Vector2:
	var rects: Array = game.nature_rects()
	var best := anchor + Vector2(220.0, 0.0)
	var best_gap := -1.0
	for gx in range(-6, 7):
		for gy in range(-6, 7):
			var p: Vector2 = anchor + Vector2(float(gx), float(gy)) * 180.0
			if absf(p.x) > 1200.0 or absf(p.y) > 1200.0:
				continue
			var blocked := false
			for r in rects:
				if (r as Rect2).grow(120.0).has_point(p):
					blocked = true
					break
			if blocked:
				continue
			var gap := 9999.0
			for a in avoid:
				if is_instance_valid(a):
					gap = minf(gap, p.distance_to(a.global_position))
			if gap > best_gap:
				best_gap = gap
				best = p
	return best


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[test] PASS  %s" % what)
	else:
		_fail += 1
		print("[test] FAIL  %s" % what)
