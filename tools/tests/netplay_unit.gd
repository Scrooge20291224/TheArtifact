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

const ViewBuilder = preload("res://engine/view/model/view_builder.gd")
const SignalPanelScript = preload("res://engine/view/hud/signal_panel.gd")
const PowerConsoleScript = preload("res://engine/view/hud/power_console.gd")
const InputCodec = preload("res://engine/net/session/input_codec.gd")
const InputInbox = preload("res://engine/net/session/input_inbox.gd")
const SnapshotCodec = preload("res://engine/net/session/snapshot_codec.gd")
const SnapshotBuffer = preload("res://engine/net/session/snapshot_buffer.gd")
const PuppetWorld = preload("res://engine/net/view/puppet_world.gd")
const Fx = preload("res://engine/net/view/fx.gd")
const CommandScript = preload("res://engine/net/session/command.gd")
const NetSession = preload("res://engine/net/session/net_session.gd")
const DefRegistry = preload("res://engine/net/content/def_registry.gd")
const CommandOutbox = preload("res://engine/net/session/command_outbox.gd")
const CommandInbox = preload("res://engine/net/session/command_inbox.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const ContentProtocol = preload("res://engine/net/content/content_protocol.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")
const ContentHost = preload("res://engine/net/content/content_host.gd")
const ContentClient = preload("res://engine/net/content/content_client.gd")
const LevelLoader = preload("res://game/prefabs/level_loader.gd")
const Mothership = preload("res://game/prefabs/mothership.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const BuildFile = preload("res://game/prefabs/build_file.gd")
const ForgeRules = preload("res://game/prefabs/forge_rules.gd")
const ForgeFile = preload("res://game/prefabs/forge_file.gd")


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
	await _t_hull_blueprint()
	await _t_content_protocol()
	await _t_content_channel()
	await _t_content_landing()
	await _t_ports_and_mirror()
	await _t_mirror_axes()
	await _t_garage_snap()
	await _t_destroy_keeps_hub()
	# 这两条会真往内容目录写文件、再真拼一台车出来，放最后跑，免得留下东西影响前面
	await _t_module_catalog()
	await _t_build_file()
	# 锻造间同样会写内容目录（data/forged），也放最后
	await _t_forge_rules()
	await _t_forge_file()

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


# ---------------------------------------------------------------- 装配台：拖拽 → 吸附 → 拆下

## 装配台是纯 Control 的配置界面（没有物理），所以可以在无头里直接驱动它的输入函数：
## 拖近空闲端口必须自动吸附；落位后两端端口都占用（1:1）；再抓起那块必须把端口释放。
func _t_garage_snap() -> void:
	var g = load("res://game/scenes/garage.tscn").instantiate()
	add_child(g)
	await get_tree().process_frame
	_ok(g._placed.size() == 1, "装配台只有一块基准车体（%d）" % g._placed.size())
	var hull: Dictionary = g._placed[0]
	var rear = hull.def.port(&"rear")
	if rear == null:
		_ok(false, "基准车体有 rear 端口（没有就跳过）")
		g.queue_free()
		return

	# 从托盘点一块侧裙 → 它跟着鼠标走
	g._spawn(&"core:skirt")
	_ok(not g._held.is_empty(), "点托盘后手上有一块模块")
	# 鼠标拖到 rear 端口附近（差 6px）→ 不按键也该自动吸附
	var target: Vector2 = g._center + Vector2(hull.xform * rear.pos) + Vector2(0.0, 6.0)
	g._input(_motion(target))
	_ok(g._held.has("snap"), "靠近空闲端口就吸附")
	g._drop()
	_ok(g._placed.size() == 2, "松手落位（%d 块）" % g._placed.size())
	_ok(g._used.size() == 2, "两端端口都占用（%d）" % g._used.size())

	# 1:1：已经用掉的端口不再出现在空闲表里
	var reused := false
	for f in g._free_ports():
		if int(f["uid"]) == int(hull.uid) and String(f["id"]) == "rear":
			reused = true
	_ok(not reused, "已占用的端口从空闲表里消失（1:1）")

	# 按住已装好的那块拖远 → 端口释放、变回手上的模块
	var placed: Dictionary = g._placed[1]
	g._grab_at(g._center + Vector2(placed.xform.origin))
	_ok(not g._held.is_empty(), "按在已装好的模块上就把它拿起来")
	_ok(g._placed.size() == 1, "拿起来后车上只剩车体（%d）" % g._placed.size())
	_ok(g._used.is_empty(), "拿起来后端口全部释放（%d）" % g._used.size())
	# 拖远到吸附半径外：没有吸附，松手即丢弃
	g._input(_motion(g._center + Vector2(0.0, 400.0)))
	_ok(not g._held.has("snap"), "拖远之后不再吸附")
	g._drop()
	_ok(g._held.is_empty() and g._placed.size() == 1, "空白处松手 = 丢弃")

	# 基准车体是固定的：按在它身上不会把它拿起来
	g._grab_at(g._center)
	_ok(g._held.is_empty(), "基准车体抓不动")

	# 旋转决定"用哪张脸"：转 180° 之后贴上去的端口应当换一个
	g._spawn(&"core:crane")
	var near: Vector2 = g._center + Vector2(hull.xform * rear.pos) + Vector2(4.0, 0.0)
	g._input(_motion(near))
	var face1: String = String(g._held["snap"]["self_port"]) if g._held.has("snap") else ""
	g._rotate_held(180.0)
	g._input(_motion(near))
	var face2: String = String(g._held["snap"]["self_port"]) if g._held.has("snap") else ""
	_ok(not face1.is_empty() and not face2.is_empty() and face1 != face2,
		"转 180° 换一张脸贴上去（%s → %s）" % [face1, face2])
	g._drop()
	_ok(g._placed.size() == 2, "吊臂落位（%d 块）" % g._placed.size())

	# 空手滚轮缩放：放大只影响画，点选仍按屏幕坐标换算
	g._zoom_by(1.5)
	_ok(absf(g._zoom - 1.5) < 0.001, "空手滚轮放大（%.2f）" % g._zoom)
	var arm: Dictionary = g._placed[1]
	g._grab_at(g._center + Vector2(arm.xform.origin) * g._zoom)
	_ok(not g._held.is_empty(), "放大后仍点得中（拿起来了）")
	g._drop()
	# 镜像件吸附：翻哪个轴由插座自动决定（用户报的"两根翅膀一前一后"就是这里）
	var bot = hull.def.port(&"bottom")
	if bot != null:
		g._spawn(&"core:armor_L")
		g._flip_held()
		g._input(_motion(g._center + Vector2(hull.xform * bot.pos)))
		_ok(g._held.has("snap"), "镜像件吸得到车底")
		if g._held.has("snap"):
			var want := ModuleDefs.upright_axis(
				&"core:armor_L", StringName(String(g._held["snap"]["self_port"])), bot.normal)
			_ok(String(g._held.def.mirror_axis) == String(want),
				"翻哪个轴由插座自动选（%s）" % String(g._held.def.mirror_axis))
			var xf: Transform2D = g._held["snap"]["xform"]
			var rot := absf(wrapf(rad_to_deg(xf.get_rotation()), -180.0, 180.0))
			_ok(rot < 179.0, "镜像件不会被转成 180°（炮管朝后），实际 %.1f°" % rot)
		g._drop()
	# 立刻 free（queue_free 要等下一帧，无头退出时会剩两个孤儿实例）
	remove_child(g)
	g.free()


func _motion(pos: Vector2) -> InputEventMouseMotion:
	var e := InputEventMouseMotion.new()
	e.position = pos
	return e


# ---------------------------------------------------------------- 结构对接端口与镜像（DESIGN §23）

## 镜像有两个轴（§23.8）：左右翻（Y）用于挂另一舷，上下翻（X）用于挂车顶/车底。
## 用户口径："上面一根翅膀、下面一根一模一样的翅膀，两根炮管都朝前"——这只有上下翻能做，
## 因为反射是反定向的：左右翻的件拿去挂车底，端口法线是反的，`mated_xform` 会把它转 180°，
## 炮管就朝后了。
func _t_mirror_axes() -> void:
	# ① 轴的定义与老数据兼容：true 仍然是左右翻
	var sy = ModuleDefs.get_module(&"core:glacis", {}, -1, true)
	var sx = ModuleDefs.get_module(&"core:glacis", {}, -1, "x")
	var sn = ModuleDefs.get_module(&"core:glacis", {}, -1, false)
	_ok(sy != null and String(sy.mirror_axis) == "y", "true 仍按老语义 = 左右翻")
	_ok(sx != null and String(sx.mirror_axis) == "x" and sx.mirrored, "\"x\" = 上下翻且带镜像标记")
	_ok(sn != null and String(sn.mirror_axis).is_empty() and not sn.mirrored, "false = 不翻")

	# ② 上下翻只动 y：多边形 y 取反、面积不变
	var plain = ModuleDefs.get_module(&"core:glacis")
	_ok(absf(sx.area() - plain.area()) < 0.001, "上下翻面积不变（%.3f）" % sx.area())
	var mirrored_y := true
	for i in plain.polygon.size():
		var q: Vector2 = sx.polygon[plain.polygon.size() - 1 - i]
		if q.distance_to(Vector2(plain.polygon[i].x, -plain.polygon[i].y)) > 0.01:
			mirrored_y = false
	_ok(mirrored_y, "上下翻 = 关于 X 轴反射（y 取反、点序反转）")

	# ③ 关键一条：两种翻法挂到"对面"之后，炮管朝哪
	#    本体端口在底面（90°）→ 挂车顶；上下翻后端口在顶面（-90°）→ 挂车底，都不需要额外旋转。
	var up := _make_test_wing()
	var xf_up: Transform2D = ModuleDef.mated_xform(
		up.port(&"root"), Vector2(0.0, -20.0), Vector2.UP)
	_ok(xf_up.basis_xform(Vector2.RIGHT).dot(Vector2.RIGHT) > 0.99,
		"上面那根翅膀：炮管朝前")
	var low := _make_test_wing()
	low.mirror_in_place(&"x")
	var xf_low: Transform2D = ModuleDef.mated_xform(
		low.port(&"root"), Vector2(0.0, 20.0), Vector2.DOWN)
	_ok(xf_low.basis_xform(Vector2.RIGHT).dot(Vector2.RIGHT) > 0.99,
		"上下翻后挂到车底：炮管仍朝前（这才是用户要的）")
	var wrong := _make_test_wing()
	wrong.mirror_in_place(&"y")
	var xf_wrong: Transform2D = ModuleDef.mated_xform(
		wrong.port(&"root"), Vector2(0.0, 20.0), Vector2.DOWN)
	_ok(xf_wrong.basis_xform(Vector2.RIGHT).dot(Vector2.RIGHT) < -0.99,
		"左右翻的件挂车底会被转 180°（炮管朝后）——所以必须上下翻")

	# ④ 自动选轴：同一个件挂车顶 vs 挂车底，正确答案正好相反（玩家不用记 H/J）
	#    这是用户报的 bug：镜像件挂车底，炮管朝后。
	_ok(String(ModuleDefs.upright_axis(&"core:armor_L", &"bottom", Vector2.DOWN)) == "x",
		"挂车底（插座法线朝下）→ 自动改判成上下翻，避免被转 180°")
	_ok(String(ModuleDefs.upright_axis(&"core:armor_L", &"front", Vector2.RIGHT)) == "y",
		"挂车尾（插座法线朝前）→ 左右翻就够")
	_ok(String(ModuleDefs.upright_axis(&"core:nope", &"nope", Vector2.DOWN)).is_empty(),
		"不存在的模块不瞎选轴（返回空）")
	# 不变量：不管挂哪一面，自动选的轴都让模块"正着贴"（自身旋转 0 = +X 仍朝前）
	for combo in [[&"front", Vector2.RIGHT], [&"rear", Vector2.LEFT],
			[&"top", Vector2.UP], [&"bottom", Vector2.DOWN]]:
		var ax := ModuleDefs.upright_axis(&"core:armor_L", combo[0], combo[1])
		var dd = ModuleDefs.get_module(&"core:armor_L", {}, -1, ax)
		var xf: Transform2D = ModuleDef.mated_xform(dd.port(combo[0]), Vector2.ZERO, combo[1])
		_ok(absf(wrapf(rad_to_deg(xf.get_rotation()), -180.0, 180.0)) < 0.01,
			"镜像件贴到 %s 面：正着贴，方向不会被转反" % String(combo[0]))

	# ⑤ 幂等 + 不会翻第二次（界面会跳）
	low.mirror_in_place(&"x")
	_ok(String(low.mirror_axis) == "x", "重复镜像不再翻（轴不变）")


## 测试用"带一根炮管的翅膀"：矩形 + 底面一个端口（就是挂车体的那个面）。
func _make_test_wing() -> ModuleDef:
	var w := ModuleDef.new()
	w.polygon = PackedVector2Array([
		Vector2(-20.0, -6.0), Vector2(20.0, -6.0), Vector2(20.0, 6.0), Vector2(-20.0, 6.0)])
	w.barrel_len = 18.0
	w.add_mount_port(&"root", 90.0)
	w.solve_ports()
	return w


## 端口只用角度描述：位置 = 质心射线与边界的**最近交点**，朝向 = 该边的**外法线**。
## 镜像则是"同一条定义翻面"：多边形、推进器、舷别、端口角度一起翻，
## 面积/质量不变，`local_xform` 仍是纯旋转（引擎全程不知道自己在用镜像件）。
func _t_ports_and_mirror() -> void:
	var hull := ModuleDefs.get_module(&"core:hull_track")
	_ok(hull != null, "车体造得出来")
	if hull == null:
		return
	_ok(hull.ports.size() == 4, "车体 4 个端口（%d）" % hull.ports.size())
	var front = hull.port(&"front")
	_ok(front != null, "front 端口存在")
	if front != null:
		_ok(front.pos.distance_to(Vector2(26.0, 0.0)) < 0.01, "front 落在右边中点（%s）" % front.pos)
		_ok(front.normal.dot(Vector2.RIGHT) > 0.99, "front 法线朝外（%s）" % front.normal)
	var top = hull.port(&"top")
	_ok(top != null and top.normal.dot(Vector2.UP) > 0.99, "top 法线朝外（-90° = 屏幕上方）")

	# 角度 = 轮廓上的一个方向：45° 落在下右角那条边上，法线朝下
	var diag := ModuleDefs.get_module(&"core:hull_track")
	var d45 = diag.add_mount_port(&"diag", 45.0)
	var derr := diag.solve_ports()
	_ok(derr == "", "后加的 45° 端口解得出（%s）" % derr)
	_ok(d45.pos.distance_to(Vector2(17.0, 17.0)) < 0.01, "45° 落在下边（%s）" % d45.pos)
	_ok(d45.normal.dot(Vector2.DOWN) > 0.99, "45° 的法线朝下（%s）" % d45.normal)

	# 端口为空不是错误：弹药/雷达本来就不装配，编辑器按"有没有端口"筛托盘
	var bullet := ModuleDefs.get_module(&"core:bullet")
	_ok(bullet != null and bullet.ports.is_empty(), "弹药没有端口（本来就不装配）")

	# 镜像：同一份定义就地翻面
	var plain := ModuleDefs.get_module(&"core:glacis")
	var mir := ModuleDefs.get_module(&"core:glacis", {}, -1, true)
	_ok(mir != null and mir.mirrored, "镜像件带 mirrored 标记")
	if mir == null or plain == null:
		_ok(false, "镜像件与本体都要造得出来")
		return
	_ok(absf(mir.area() - plain.area()) < 0.001,
		"镜像后面积不变（%.3f / %.3f）" % [mir.area(), plain.area()])
	_ok(mir.polygon[0].distance_to(Vector2(6.0, 13.0)) < 0.01,
		"多边形 x 取反且点序反转（首点 %s）" % mir.polygon[0])
	var mfront = mir.port(&"front")
	_ok(mfront != null, "镜像件的端口还在")
	if mfront != null:
		_ok(mfront.pos.distance_to(Vector2(-4.0, 0.0)) < 0.01, "端口翻到对面（%s）" % mfront.pos)
		_ok(mfront.normal.dot(Vector2.LEFT) > 0.99, "端口法线一起翻（%s）" % mfront.normal)

	# 推进器：受力点与推力方向 x 取反、舷别互换、质量（面积 × 密度）不变
	var hm := ModuleDefs.get_module(&"core:hull_track", {}, -1, true)
	_ok(hm.thrusters.size() == hull.thrusters.size(), "推进器数量不变")
	if hm.thrusters.size() == hull.thrusters.size() and hm.thrusters.size() > 0:
		var a0 = hull.thrusters[0]
		var b0 = hm.thrusters[0]
		_ok(absf(b0.offset.x + a0.offset.x) < 0.001 and absf(b0.offset.y - a0.offset.y) < 0.001,
			"受力点 x 取反（%s → %s）" % [a0.offset, b0.offset])
		_ok(absf(b0.direction.x + a0.direction.x) < 0.001, "推力方向 x 取反（%s）" % b0.direction)
		_ok(b0.side != a0.side, "舷别互换")
	hull.apply_physical_model()
	hm.apply_physical_model()
	_ok(absf(hm.mass - hull.mass) < 1e-9, "镜像件质量不变（%.4f / %.4f）" % [hm.mass, hull.mass])

	# 幂等：同一份镜像件不会被翻第二次（否则"点了两次翻转"会回到原样，界面会跳）
	mir.mirror_in_place()
	_ok(mir.polygon[0].distance_to(Vector2(6.0, 13.0)) < 0.01, "重复镜像不再翻（幂等）")

	# 吸附公式（配置器与以后的自动拼装共用同一份）：端口点重合、法线相反
	var rear = hull.port(&"rear")
	var glacis := ModuleDefs.get_module(&"core:glacis")
	var gport = glacis.port(&"front")
	if rear != null and gport != null:
		var gx: Transform2D = ModuleDef.mated_xform(gport, rear.pos, rear.normal)
		_ok((gx * gport.pos).distance_to(rear.pos) < 0.001,
			"吸附后端口点重合（%s / %s）" % [gx * gport.pos, rear.pos])
		_ok(gport.normal.rotated(gx.get_rotation()).dot(rear.normal) < -0.99,
			"吸附后两法线相反（%s）" % gport.normal.rotated(gx.get_rotation()))

	# 左手件（给 H 翻转看的）：轮廓本身左右不对称，而且四个面都有端口
	for id in [&"core:armor_L", &"core:turret_offset", &"core:crane"]:
		var a = ModuleDefs.get_module(id)
		if a == null:
			_ok(false, "%s 造得出来" % String(id))
			continue
		_ok(a.ports.size() == 4, "%s 四个面都有端口（%d）" % [String(id), a.ports.size()])
		var sym := true
		for p in a.polygon:
			var found := false
			for q in a.polygon:
				if q.distance_to(Vector2(-p.x, p.y)) < 0.01:
					found = true
					break
			if not found:
				sym = false
				break
		_ok(not sym, "%s 轮廓左右不对称（镜像看得出来）" % String(id))
		# 镜像后端口仍要落在新轮廓上：位置反号、法线反向
		var b = ModuleDefs.get_module(id, {}, -1, true)
		var ap = a.port(&"front")
		var bp = b.port(&"front")
		_ok(ap != null and bp != null and absf(bp.pos.x + ap.pos.x) < 0.01,
			"%s 镜像后端口 x 反号（%s → %s）" % [String(id), ap.pos if ap else Vector2.ZERO,
				bp.pos if bp else Vector2.ZERO])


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
	var pck := "res://game"
	var roots: PackedStringArray = ContentResolver.roots()
	_ok(roots.size() >= 3 and roots[roots.size() - 1] == pck, "pck 永远是最后一个根（兜底）")
	_ok(roots.has("user://content"), "user://content 在根列表里")
	# 造一份"外置模块表"：内容只要能被原样读回，就说明解析顺序生效了
	var dir := "user://test_content"
	DirAccess.make_dir_recursive_absolute(dir.path_join("data/units"))
	var f := FileAccess.open(dir.path_join("data/units/modules.json"), FileAccess.WRITE)
	if f == null:
		_ok(false, "写得进临时内容目录（%s）" % dir)
		return
	f.store_string("{\"modules\": [], \"marker\": \"session-wins\"}")
	f.close()
	ContentResolver.set_session_root(dir)
	_ok(ContentResolver.source_of("data/units/modules.json") == dir, "会话缓存的同名文件优先于 pck")
	_ok(ContentResolver.read_text("data/units/modules.json").contains("session-wins"),
		"读到的确实是外部那一份")
	_ok(ContentResolver.source_of("data/units/vehicles.json") != dir,
		"会话根里没有的文件回落到更低优先级的根（不一定是 pck：本机内容目录也会命中）")
	_ok(ContentResolver.read_text("data/no_such_file.json").is_empty(),
		"哪儿都没有的文件读成空串（交给 loader 报错）")
	ContentResolver.set_session_root("")
	_ok(ContentResolver.source_of("data/units/modules.json") != dir, "撤掉会话缓存后不再从会话根读")
	DirAccess.remove_absolute(dir.path_join("data/units/modules.json"))
	DirAccess.remove_absolute(dir.path_join("data"))
	DirAccess.remove_absolute(dir)


## 内容清单（NETPLAY 第 3 步）：一关要哪些文件、每个文件什么角色/多大、
## 引用断了能不能顺着祖先链找到"是谁引用的"。
func _t_content_manifest() -> void:
	var m: Dictionary = ContentManifest.build(&"dock_demo")
	var names: PackedStringArray = ContentManifest.names(m)
	_ok(names.size() == 8, "清单覆盖 8 个内容文件（当前 %d）" % names.size())
	for want in ["data/levels.json", "data/world/maps.json", "data/units/npcs.json", "data/units/vehicles.json",
			"data/units/modules.json", "data/units/evolutions.json",
			"data/units/artifact_materials.json", "data/world/nature_materials.json"]:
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
	_ok(chain.has("data/levels.json"), "未知关卡的链从 data/levels.json 起")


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
	_write_text(src.path_join("data/units/npcs.json"), ContentResolver.read_text("data/units/npcs.json") + "\n")
	ContentResolver.set_level_file(path)
	_ok(ContentResolver.level_file() == path, "关卡文件记住的是挑中的那个路径")
	var d: Dictionary = LevelLoader.level_def(&"dock_demo")
	_ok(String(d.get("id", "")) == "alt_level" and String(d.get("_marker", "")) == "file",
		"关卡定义来自选中的文件（id=%s）" % String(d.get("id", "")))
	_ok(ContentResolver.source_of("data/units/npcs.json") == src, "子 json 先找关卡所在目录")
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
	_ok(ContentResolver.source_of("data/units/npcs.json") != src, "关卡目录也一起撤了")
	_rm_tree(src)


## 船体蓝图 + 关卡摆放（DESIGN §25.11）：大船是数据，关卡只说"哪一型、摆哪儿"。
func _t_hull_blueprint() -> void:
	var bp: Dictionary = Mothership.blueprint(&"core:mothership_corvette")
	_ok(not bp.is_empty() and Mothership.size_of(bp) == Vector2(1800.0, 1800.0),
		"蓝图表里查得到母舰（占地 %.0f²）" % Mothership.size_of(bp).x)
	_ok(Mothership.blueprint(&"core:no_such_hull").is_empty(), "查不到的蓝图返回空，不瞎猜")
	var lv: Dictionary = LevelLoader.level_def(&"mothership")
	_ok(String(lv.get("map", "")) == "shipyard", "母舰关放在空船坞地图上")
	var hs = lv.get("hulls", [])
	_ok(hs is Array and hs.size() == 1
		and String(hs[0].get("blueprint", "")) == "core:mothership_corvette",
		"关卡用 blueprint + pos 摆船，不写死几何")
	var m: Dictionary = ContentManifest.build(&"mothership")
	_ok(ContentManifest.names(m).has("data/units/hulls.json"), "清单把船体蓝图算进依赖")
	_ok(ContentManifest.is_clean(m), "母舰关的引用完整（地图 / 蓝图 / 炮件都在）")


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
	var rel := "data/units/modules.json"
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


# ---------------------------------------------------------------- 模块清单与 build 文件（DESIGN §23.9）

## 托盘里每一件都必须是"真能装"的：端口写得出来、解得出位置、镜像后一个不少。
## 加模块是这一节最常做的事——少这条，坏端口要等玩家把件拖上去才发现，而且只是"吸不住"。
func _t_module_catalog() -> void:
	var with_ports := 0
	var kinds := {}
	for id in ModuleDefs.ids():
		var d = ModuleDefs.get_module(id)
		if d == null:
			_ok(false, "模块 %s 造不出来" % String(id))
			continue
		if d.ports.is_empty():
			continue
		with_ports += 1
		kinds[d.ports.size()] = true
		var solved := true
		for p in d.ports:
			if p.pos.length() < 0.001:
				solved = false
		_ok(solved, "%s 的 %d 个端口都解得出位置" % [String(id), d.ports.size()])
		var mir = ModuleDefs.get_module(id, {}, -1, true)
		_ok(mir != null and mir.ports.size() == d.ports.size(),
			"%s 镜像后端口一个不少" % String(id))
	_ok(with_ports >= 18, "可装配模块 ≥ 18 件（%d 件）" % with_ports)
	_ok(kinds.size() >= 4, "端口个数至少有 4 种取值（%d 种）" % kinds.size())


## 装配台产物：导出 → 回读 → 进场用的形状；坏配置必须在 `check()` 就挡住。
## 这条链路是"配置台"与"战场"之间唯一的缝，缝漏了就是"玩家配的车进游戏变成别的车"。
func _t_build_file() -> void:
	var g = load("res://game/scenes/garage.tscn").instantiate()
	add_child(g)
	await get_tree().process_frame
	var hull: Dictionary = g._placed[0]
	# 一件普通件接车尾
	g._spawn(&"core:demo_pod")
	g._input(_motion(g._center + Vector2(hull.xform * hull.def.port(&"rear").pos) + Vector2(-6.0, 0.0)))
	g._drop()
	_ok(g._placed.size() == 2, "装配台摆好一件（%d 块）" % g._placed.size())
	# 一件镜像件接车头：H 之后还吸得住，说明端口角度确实跟着翻了
	g._spawn(&"core:demo_fin")
	g._flip_held()
	g._input(_motion(g._center + Vector2(hull.xform * hull.def.port(&"front").pos) + Vector2(6.0, 0.0)))
	g._drop()
	_ok(g._placed.size() == 3, "镜像件也吸得上（%d 块）" % g._placed.size())
	var mirrored := 0
	for it in g._placed:
		if bool(it.def.mirrored):
			mirrored += 1
	_ok(mirrored == 1, "车上有且只有一件镜像件（%d）" % mirrored)

	var err: String = g._export_json("__unit_build")
	_ok(err == "", "导出成功（%s）" % err)
	_ok(BuildFile.exists("__unit_build"),
		"导出文件在内容根里读得到（%s）" % BuildFile.rel_path("__unit_build"))
	# 入口那个下拉框就是从这条清单建起来的：列不出来 = 玩家选不到自己的车
	_ok(ContentResolver.list_files(BuildFile.DIR).has(BuildFile.rel_path("__unit_build")),
		"载具下拉框能列出刚导出的车")
	var again: String = BuildFile.check("__unit_build")
	_ok(again == "", "导出文件自己校验通过（%s）" % again)

	var b: Dictionary = BuildFile.load_build("__unit_build", Types.Faction.PLAYER)
	_ok(not b.is_empty(), "能载入成进场用的 specs")
	if not b.is_empty():
		var specs: Array = b["specs"]
		_ok(specs.size() == 3, "载入的模块数与装配台一致（%d）" % specs.size())
		_ok(int(b["hull_index"]) == 0 and String(specs[0]["def"].id) == "core:demo_hull",
			"车体排在第一位（%s）" % String(specs[0]["def"].id))
		var m := 0
		for s in specs:
			if bool(s["def"].mirrored):
				m += 1
		_ok(m == 1, "mirror 跟着 JSON 走（%d 件镜像）" % m)
		_ok(is_equal_approx(float(b["vision"]), BuildFile.DEFAULT_VISION), "视野半径是内容数据")
		_ok((b["wiring"] as Array).size() == 1, "车体带鼠标瞄准就给一条出厂接线")

	# 坏配置：四种典型，全部要在 check()/validate() 这一步就拒绝
	_ok(BuildFile.validate({"modules": [{"module": "core:demo_skirt", "pos": [0, 0]}]}) != "",
		"缺 role=hull 报错")
	_ok(BuildFile.validate({"modules": [{"module": "core:nope", "role": "hull", "pos": [0, 0]}]}) != "",
		"未登记的模块报错")
	_ok(BuildFile.validate({"modules": []}) != "", "空 modules 报错")
	var dup := {"modules": [
		{"module": "core:demo_hull", "role": "hull", "pos": [0, 0],
			"mate": {"to": 1, "self": "rear", "other": "front"}},
		{"module": "core:demo_skirt", "pos": [-40, 0],
			"mate": {"to": 0, "self": "front", "other": "rear"}},
		{"module": "core:demo_skirt", "pos": [-70, 0],
			"mate": {"to": 0, "self": "front", "other": "rear"}},
	]}
	_ok(BuildFile.validate(dup) != "", "同一个端口接两次报错")

	# 非法 JSON：文件在，但读不成对象 —— 入场界面必须拦在门外
	var bad_path := BuildFile.abs_path("__unit_bad")
	DirAccess.make_dir_recursive_absolute(bad_path.get_base_dir())
	var f := FileAccess.open(bad_path, FileAccess.WRITE)
	f.store_string("{ 这不是 JSON")
	f.close()
	_ok(BuildFile.check("__unit_bad") != "", "非法 JSON 在 check() 就被挡住")
	_ok(BuildFile.check("__unit_missing") == "", "没配过车不算失败（走出厂车）")

	# 真让引擎走一遍进场那条路：`selected` 指向这份配置，玩家车就该从它拼出来
	BuildFile.selected = "__unit_build"
	var asm = game._make_player_assembly(DemoDefs.demo_hull(), Vector2(600.0, 600.0), 0.0, false)
	var n: int = asm.modules.size() if is_instance_valid(asm) else -1
	_ok(n == 3, "进场的车就是从 build 拼出来的（%d 块）" % n)
	if is_instance_valid(asm):
		_ok(String(asm.modules[0].def.id) == "core:demo_hull", "车体仍然排第一（控制器挂它）")
		asm.queue_free()
	BuildFile.selected = BuildFile.DEFAULT_NAME

	# 收尸：测试产物不能留在玩家内容目录里，否则下一局默认车会变成它
	# （顺便走一遍入口「删除」按钮用的那条 API）
	for n2 in ["__unit_build", "__unit_bad"]:
		_ok(BuildFile.discard(n2) == "", "删除 %s 成功" % n2)
	_ok(not BuildFile.exists("__unit_build"), "删掉之后这个载具就查不到了")
	_ok(BuildFile.discard("__unit_none") != "", "删不存在的载具会报原因，不静默")
	remove_child(g)
	g.free()


# ---------------------------------------------------------------- 锻造间（DESIGN §24）

## 锻造间的几何规则：这些判断是玩家唯一能感受到的"能不能造"，错了就是造出来一块废铁。
## 削角 / 自交 / 圆的内切与互斥 / 正向归一化 / 产物条目，五件事一次测完。
func _t_forge_rules() -> void:
	# 凹角：五边形里有一个内凹的顶点，削角必须把形状绷直成矩形
	var dent := PackedVector2Array([
		Vector2(-60, -30), Vector2(60, -30), Vector2(60, 30), Vector2(-60, 30), Vector2(20, 10)])
	_ok(ForgeRules.reflex_index(dent) == 4, "能指出凹角在哪（%d）" % ForgeRules.reflex_index(dent))
	var fixed := ForgeRules.carve(dent)
	_ok(fixed.size() == 4, "削角后是 4 个顶点（%d）" % fixed.size())
	_ok(ForgeRules.reflex_index(fixed) < 0, "削完没有凹角了")
	_ok(is_equal_approx(absf(ForgeRules.signed_area(fixed)), 7200.0),
		"削角后面积是矩形（%.1f）" % absf(ForgeRules.signed_area(fixed)))
	var res := ForgeRules.fix_shape(dent)
	_ok(int(res["carved"]) == 1 and String(res["error"]) == "",
		"fix_shape 报出削了 1 个凹角且没有错误（%s）" % String(res["error"]))

	# 自交：像蝴蝶结那样画，削角救不了，必须拒收
	var bowtie := PackedVector2Array([
		Vector2(-60, -30), Vector2(60, 30), Vector2(60, -30), Vector2(-60, 30)])
	_ok(not ForgeRules.crossings(bowtie).is_empty(), "自交能被查出来")
	var bad := ForgeRules.fix_shape(bowtie)
	_ok(String(bad["error"]) != "" and not (bad["crossings"] as Array).is_empty(),
		"自交轮廓给出错误（%s）" % String(bad["error"]))

	# 太小的形状：面积下限之外的不收
	var tiny := PackedVector2Array([Vector2(0, 0), Vector2(10, 0), Vector2(10, 10), Vector2(0, 10)])
	_ok(String(ForgeRules.fix_shape(tiny)["error"]) != "", "面积太小的轮廓被拒")

	# 圆：整圆在内 + 圆之间不相交
	var box := PackedVector2Array([
		Vector2(-50, -25), Vector2(50, -25), Vector2(50, 25), Vector2(-50, 25)])
	var r := ForgeRules.radius_of(&"turret")
	_ok(ForgeRules.circle_inside(box, Vector2.ZERO, r), "居中放得下炮塔（半径 %.0f）" % r)
	_ok(not ForgeRules.circle_inside(box, Vector2(46.0, 0.0), r), "贴到右边缘就露出来了")
	_ok(not ForgeRules.circle_inside(box, Vector2(60.0, 0.0), r), "圆心在形状外直接不算")
	var placed := [{"type": &"turret", "at": Vector2.ZERO}]
	_ok(not ForgeRules.circle_fits(box, placed, Vector2(10.0, 0.0), 4.0), "两个圆压住了就不行")
	_ok(ForgeRules.circle_fits(box, placed, Vector2(40.0, 0.0), 4.0), "隔开了就能放第二个")

	# 端口：位置由质心射线现算（与进场后是同一份代码）
	var right := ForgeRules.port_pos(box, 0.0)
	_ok(absf(right.x - 50.0) < 0.01 and absf(right.y) < 0.01,
		"0° 端口落在 +X 那条边上（%s）" % str(right))

	# 正向归一化：把"朝上"的形状转到 +X，端口角度一起转
	var tall := PackedVector2Array([
		Vector2(-10, -50), Vector2(10, -50), Vector2(10, 50), Vector2(-10, 50)])
	var norm := ForgeRules.normalize_forward(tall, [{"id": "p1", "angle": 90.0}], 90.0)
	var np: PackedVector2Array = norm["polygon"]
	var minx := INF
	var maxx := -INF
	for v in np:
		minx = minf(minx, v.x)
		maxx = maxf(maxx, v.x)
	_ok(absf((maxx - minx) - 100.0) < 0.01, "归一化后长边朝 +X（%.1f）" % (maxx - minx))
	_ok(absf(float(norm["ports"][0]["angle"])) < 0.01,
		"指向正前方的端口归一化后是 0°（%.2f）" % float(norm["ports"][0]["angle"]))

	# 产物条目：功能 → 能力/推进器，功能圆位置只作记录
	var entry := ForgeRules.build_entry("样例", np, &"alloy",
		norm["ports"], [{"type": &"turret", "at": Vector2.ZERO},
			{"type": &"thruster", "at": Vector2(0, 5)}])
	_ok(String(entry["id"]) == "forged:样例", "条目 id 带 forged: 前缀（%s）" % String(entry["id"]))
	_ok(String(entry["material"]) == "alloy", "材质写进条目")
	var sim: Dictionary = entry["sim"]
	var has_turret := false
	for ab in sim.get("abilities", []):
		if String(ab.get("type", "")) == "turret_ai":
			has_turret = true
	_ok(has_turret, "炮塔功能变成 turret_ai 能力")
	# 炮塔必须**自己扫雷达**：写 false 时它只会等外部塞 target（那是 AI 车干的活），
	# 玩家车上没人塞，表现就是"不转也不开火"（用户报的 bug）
	for ab in sim.get("abilities", []):
		if String(ab.get("type", "")) == "turret_ai":
			_ok(bool(ab.get("use_radar", false)), "炮塔自力扫雷达（use_radar = true）")
			_ok(float(ab.get("scan_radius", 0.0)) >= float(ab.get("range_max", 0.0)),
				"探测半径不小于射程（看得见就打得到）")
	var thr: Array = sim.get("thrusters", [])
	_ok(thr.size() == 2, "一个推进器功能 = 一对喷口（%d 个）" % thr.size())
	_ok((entry["forge"]["functions"] as Array).size() == 2, "功能圆位置记在 forge.functions 里")
	_ok((entry["mount"]["ports"] as Array).size() == 1, "端口写进 mount.ports")
	_ok((entry["draw"]["polygon"] as Array).size() == 4, "多边形写进 draw.polygon")
	# 两路接线分开留：**瞄** = aim_point（默认来源是玩家 hub 的鼠标世界坐标），
	# **打** = fire。玩家车上是"鼠标指哪打哪"，AI 车拿不到鼠标就落到雷达。
	var ins: Array = (entry.get("wiring", {}) as Dictionary).get("inputs", [])
	var sems := {}
	for i2 in ins:
		sems[String(i2.get("semantic", ""))] = true
	_ok(sems.has("aim_point"), "炮塔留出瞄准接线（aim_point → 玩家鼠标）")
	_ok(sems.has("fire"), "炮塔留出扳机接线（fire）")
	_ok(Abilities.TurretAI.new().aim_port == &"aim", "TurretAI 的瞄准口默认叫 aim")


## 锻造间那条真链路：画 → 闭合 → 放功能 → 加端口 → 锻造 → 回读 → 装配间能拿到。
## 这条缝一漏，玩家就是"以为自己造好了，托盘里却没有"。
func _t_forge_file() -> void:
	var g = load("res://game/scenes/forge.tscn").instantiate()
	add_child(g)
	await get_tree().process_frame

	# 画一个 120×60 的矩形；最后一下是手抖的凹角，应当被自动削掉
	for p in [Vector2(-60, -30), Vector2(60, -30), Vector2(60, 30), Vector2(-60, 30)]:
		g._add_point(p)
	g._add_point(Vector2(20, 10))
	_ok(g._points.size() == 4, "手抖的凹角被自动削掉（%d 个顶点）" % g._points.size())
	g._close_shape()
	_ok(g._closed, "形状闭合成功（%s）" % String(g._hint.text))

	# 功能：炮塔半径 8，120×60 的矩形内切半径 30，放得下；第二个同尺寸的就压上了
	g._add_function(&"turret")
	_ok(g._functions.size() == 1, "放了一个炮塔圆")
	g._add_function(&"turret")
	_ok(g._functions.size() == 1, "第二个炮塔圆压在第一个上，被拒（%d 个）" % g._functions.size())
	_ok(g._bad_function() < 0, "已放的功能圆全部合规")

	# 端口：点右边缘 → 角度约 0°
	g._add_port(g._center + Vector2(60.0, 0.0))
	_ok(g._ports.size() == 1 and absf(float(g._ports[0]["angle"])) < 1.0,
		"点边缘加了一个 0° 端口（%.1f）" % float(g._ports[0]["angle"]))

	# 自交的形状不能闭合（同一个界面，换一份数据）
	g._reset()
	for p in [Vector2(-60, -30), Vector2(60, 30), Vector2(60, -30), Vector2(-60, 30)]:
		g._add_point(p)
	_ok(not g._crossings.is_empty(), "自交的边被标出来")
	g._close_shape()
	_ok(not g._closed, "自交形状挡在闭合这一步")

	# 回到合法形状真锻造一次
	g._reset()
	for p in [Vector2(-60, -30), Vector2(60, -30), Vector2(60, 30), Vector2(-60, 30)]:
		g._add_point(p)
	g._close_shape()
	g._add_function(&"turret")
	# 底盘圆半径 6：放在炮塔右边（同一个位置会被"圆与圆不相交"挡住）
	var c_at := Vector2(40.0, 0.0)
	_ok(g._placeable(&"chassis", c_at), "底盘圆放在炮塔右侧放得下")
	g._functions.append({"type": &"chassis", "at": c_at})
	_ok(g._bad_function() < 0, "两个功能圆都不相交")
	g._name_edit.text = "__unit_forged"
	g._on_forge()
	_ok(ForgeFile.exists("__unit_forged"), "锻造文件落在内容目录里（%s）" % ForgeFile.rel_path("__unit_forged"))

	var id := StringName("forged:__unit_forged")
	_ok(ModuleDefs.has(id), "ModuleDefs 认得这件锻造件（托盘的来源）")
	var d = ModuleDefs.get_module(id)
	_ok(d != null, "锻造件能造出模块定义")
	if d != null:
		_ok(d.polygon.size() == 4, "形状是玩家画的 4 边形（%d）" % d.polygon.size())
		_ok(d.ports.size() == 0, "这份没加端口，就不该有端口（%d）" % d.ports.size())
		_ok(d.abilities.size() >= 1, "炮塔功能变成了能力（%d 个）" % d.abilities.size())
		_ok(d.chassis == ModuleDef.CHASSIS_TRACK, "底盘功能写进了 chassis（%s）" % String(d.chassis))
		_ok(d.area() > ForgeRules.MIN_AREA, "面积过了下限（%.0f）" % d.area())

	# 收尸：锻造件不能留在玩家内容目录里，否则托盘里会多一件假零件
	# （走的正是锻造间界面上那个「删除」按钮同一条 API）
	_ok(ForgeFile.discard("__unit_forged") == "", "删除锻造件成功")
	_ok(ForgeFile.discard("__unit_nope") != "", "删不存在的零件会报原因，不静默")
	ModuleDefs.reload()
	_ok(not ModuleDefs.has(id), "删掉文件后托盘里也不再有了")
	_ok(not ContentResolver.list_files(ForgeFile.DIR).has(ForgeFile.rel_path("__unit_forged")),
		"锻造间的零件列表里也消失了")
	remove_child(g)
	g.free()

