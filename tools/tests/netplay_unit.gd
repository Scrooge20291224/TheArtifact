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
const CommandOutbox = preload("res://net/command_outbox.gd")
const CommandInbox = preload("res://net/command_inbox.gd")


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
	await _t_fx()
	await _t_commands()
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
	_ok(game._net_assign_slot("127.0.0.1:1") == -1, "还没有加入层的服务端不给客户端分配载具槽位")
	_ok(game._net_apply_command(-1, CommandScript.make(CommandScript.T_REPAIR))
		== CommandScript.NO_HUB, "没有槽位的连接发命令一律被拒（不会落到房主车上）")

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
		"modules": [{"uid": 1, "hp": 1.0, "state": 0, "def": "bullet", "xf": Transform2D.IDENTITY}],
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
		DemoDefs.bullet(), Types.Faction.HOSTILE, null)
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
	_ok(back != null and back.modules.size() == 1 and String(back.modules[0].def.id) == "bullet",
		"影子体的模块 def 与快照一致")
	if back != null:
		game.assemblies.erase(back)
		back.queue_free()


## 特效通道：爆炸圈 / 激光是"服务端裁决的视觉后果"，必须按 scope 决定下不下发。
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


func _cmd_seq(seq: int) -> Dictionary:
	var c := CommandScript.make(CommandScript.T_REPAIR)
	c["seq"] = seq
	return c


# ---------------------------------------------------------------- 工具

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
