extends CanvasLayer

## 联机状态条（只有联机角色才存在）。服务端显示客户端数与命令统计，客户端显示连接按钮、
## 快照计数与**命令回执**（"我按的那一下服务器到底认不认"）。
##
## 客户端"先进场、后连接"：arena 已经按观看模式冻结在场上了，这里按下连接才开始收数据。
## 连接失败/对端没起来时画面不会动——这是预期，不是 bug。

const NetSession = preload("res://engine/net/session/net_session.gd")
const Command = preload("res://engine/net/session/command.gd")

## 宿主（netplay_view）：客户端进件状态（自带载具上传 / 等审批 / 已进场）
var npv = null

var _panel: PanelContainer
var _status: Label
var _ip: LineEdit
var _btn: Button
var _tick := 0.0


func _ready() -> void:
	layer = 12
	_panel = PanelContainer.new()
	_panel.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_panel.offset_top = 8.0
	add_child(_panel)

	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 8)
	_panel.add_child(margin)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	margin.add_child(row)

	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 13)
	row.add_child(_status)

	if NetSession.mode == NetSession.CLIENT:
		_ip = LineEdit.new()
		_ip.text = NetSession.server_ip
		_ip.custom_minimum_size = Vector2(130.0, 0.0)
		row.add_child(_ip)
		_btn = Button.new()
		_btn.text = "连接"
		_btn.pressed.connect(_on_connect)
		row.add_child(_btn)

	_refresh()


func _on_connect() -> void:
	var ip := _ip.text.strip_edges()
	if ip == "":
		_status.text = "填个服务器地址"
		return
	var err := NetSession.start_client(ip, NetSession.port)
	_status.text = "连接失败：%s" % err if err != "" else "已发出连接，等快照…"


func _process(delta: float) -> void:
	_tick += delta
	if _tick < 0.2:
		return
	_tick = 0.0
	_refresh()


func _refresh() -> void:
	if NetSession.mode == NetSession.HOST:
		_status.text = "服务端 · 端口 %d · 客户端 %d · 上行 %d · 快照 %d 字节 · 命令 收 %d 成 %d 拒 %d" % [
			NetSession.port, NetSession.clients.size(), NetSession.rx_inputs,
			NetSession.last_snapshot_bytes, NetSession.rx_commands,
			NetSession.cmd_acked, NetSession.cmd_rejected,
		]
		return
	if NetSession.peer == null:
		_status.text = "未连接 · 本地模拟已冻结（只观看）"
		return
	var cmd_txt := _command_text()
	var js: String = npv.client_join_status() if npv != null else ""
	if not js.is_empty():
		cmd_txt += " · " + js
	var who := ""
	if NetSession.my_net_id >= 0:
		who = " · 我的车 #%d（槽位 %d）" % [NetSession.my_net_id, NetSession.my_slot]
	if NetSession.connected:
		_status.text = "已连接 %s · 快照 %d%s%s" % [
			NetSession.server_ip, NetSession.snapshots, who, cmd_txt]
		if _btn != null:
			_btn.text = "重连"
	else:
		_status.text = "等服务器响应…（%s:%d）%s%s" % [
			NetSession.server_ip, NetSession.port, who, cmd_txt]


## 命令上行这一路的状态：发出多少、重发多少、最后一条回执是什么。
## 回执是"服务器真的执行了"的唯一证据（快照里看不到开关状态）。
func _command_text() -> String:
	if NetSession.outbox == null:
		return ""
	var ob = NetSession.outbox
	var txt := " · 命令 发 %d 重发 %d 待确认 %d" % [
		ob.sent, ob.retransmits, ob.pending()]
	if NetSession.last_ack_seq > 0:
		txt += " · 回执 #%d %s" % [
			NetSession.last_ack_seq, Command.reason(NetSession.last_ack_code)]
	return txt
