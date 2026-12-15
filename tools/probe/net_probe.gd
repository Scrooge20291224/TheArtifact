extends Node2D

## 【测试工装 · 不属于引擎】联机探针，用来回答"客户端到底有没有这颗子弹"。
##
## 服务端分支：每秒自动打两发（内置弹 + 内容表弹种），不需要人操作。
## 客户端分支：
##   1) 在每颗影子子弹的位置画一个**红圈**（比 8×8 的弹体好认，也不会被车挡住）
##   2) 每 2 秒打一行"在场 N · 可见 M"，同时把 `未识别` 一起打出来
##
## 判读：红圈有、弹体没有 → 影子体建出来了但没画出来（绘制问题）；
##       红圈也没有 → 客户端根本没建出这颗弹（链路或 def 解析问题）。
##
## 删掉这个文件，引擎行为一字不差。

const NetSession = preload("res://engine/net/session/net_session.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const PuppetWorld = preload("res://engine/net/view/puppet_world.gd")
const Fx = preload("res://engine/net/view/fx.gd")
const CommandScript = preload("res://engine/net/session/command.gd")

var game = null
var _t := 0.0
var _fired := 0
## 客户端：每 2 秒发一条命令，用回执证明"按键 → 服务器执行 → 回执"整条链路通
var _cmd_t := 0.0
var _cmd_sent := 0
var _logged_body := -1


func _ready() -> void:
	game = get_parent().get_node_or_null("Arena")


func _process(_delta: float) -> void:
	if NetSession.mode == NetSession.CLIENT:
		queue_redraw()


func _physics_process(delta: float) -> void:
	if game == null or not game.is_node_ready():
		return
	if NetSession.mode == NetSession.CLIENT:
		_probe_client(delta)
		return
	if NetSession.mode != NetSession.HOST:
		return
	_t += delta
	if _t < 1.0:
		return
	_t = 0.0
	game.combat.spawn_bullet(
		Vector2(0.0, -200.0), Vector2.RIGHT, 400.0,
		ModuleDefs.get_module(&"bullet"), Types.Faction.HOSTILE, null)
	# 真实弹种（JSON 内容表）也打一发：内置 def 能过不代表内容表 def 能过
	var shell = ModuleDefs.get_module(&"shell_heavy")
	if shell != null:
		game.combat.spawn_bullet(
			Vector2(0.0, -240.0), Vector2.RIGHT, 400.0,
			shell, Types.Faction.HOSTILE, null)
	_fired += 1
	# 全局特效：模拟一次爆炸圈，验证特效通道（scope=GLOBAL 才会上行）
	Fx.blast(Vector2(0.0, -300.0), 60.0, Color(1.0, 0.55, 0.2, 0.3), 0.4, Fx.GLOBAL)
	print("[probe] 服务端打了第 %d 发" % _fired)


func _probe_client(delta: float) -> void:
	# 命令上行：不需要人按键，自动发"打残骸 / 修复"交替——回执码就是链路通不通的证据，
	# 而且这两条只会作用在服务端**给我开的那台车**上（不会碰房主的车）。
	_cmd_t += delta
	if _cmd_t >= 2.0:
		_cmd_t = 0.0
		var t := CommandScript.T_BREAK_WRECK if (_cmd_sent % 2) == 0 else CommandScript.T_REPAIR
		var seq := NetSession.send_command(CommandScript.make(t))
		if seq > 0:
			_cmd_sent += 1
			print("[probe] 客户端发了第 %d 条命令（%s seq=%d）" % [
				_cmd_sent, CommandScript.type_name(t), seq])
	if NetSession.my_net_id >= 0 and NetSession.my_net_id != _logged_body:
		_logged_body = NetSession.my_net_id
		print("[probe] 客户端拿到身份：槽位 %d · 我的车 net_id %d" % [
			NetSession.my_slot, NetSession.my_net_id])
	_t += delta
	if _t < 2.0:
		return
	_t = 0.0
	var total := 0
	var visible := 0
	for a in game.assemblies:
		if not is_instance_valid(a) or a.modules.size() != 1:
			continue
		if not bool(a.modules[0].def.ballistic):
			continue
		total += 1
		if a.visible:
			visible += 1
	print("[probe] 客户端子弹：在场 %d · 可见 %d · 特效收到 %d（当前 %d） · 未识别 %d" % [
		total, visible, Fx.received, Fx.count(), PuppetWorld.unknown])
	if NetSession.last_ack_seq > 0:
		print("[probe] 客户端回执：命令 #%d → %s（结果码 %d）· 待确认 %d" % [
			NetSession.last_ack_seq,
			CommandScript.reason(NetSession.last_ack_code),
			NetSession.last_ack_code,
			NetSession.outbox.pending() if NetSession.outbox != null else -1])


func _draw() -> void:
	if NetSession.mode != NetSession.CLIENT or game == null:
		return
	for a in game.assemblies:
		if not is_instance_valid(a) or a.modules.size() != 1:
			continue
		if not bool(a.modules[0].def.ballistic) or not a.visible:
			continue
		draw_circle(a.global_position, 7.0, Color(1.0, 0.25, 0.25))
