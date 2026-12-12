extends CanvasLayer

## 联机状态条（只有联机角色才存在）。服务端显示客户端数，客户端显示连接按钮与快照计数。
##
## 客户端"先进场、后连接"：arena 已经按观看模式冻结在场上了，这里按下连接才开始收数据。
## 连接失败/对端没起来时画面不会动——这是预期，不是 bug。

const NetSession = preload("res://net/net_session.gd")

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
		_status.text = "服务端 · 端口 %d · 客户端 %d · 上行 %d · 快照 %d 字节" % [
			NetSession.port, NetSession.clients.size(), NetSession.rx_inputs,
			NetSession.last_snapshot_bytes,
		]
		return
	if NetSession.peer == null:
		_status.text = "未连接 · 本地模拟已冻结（只观看）"
		return
	if NetSession.connected:
		_status.text = "已连接 %s · 快照 %d · 只观看" % [NetSession.server_ip, NetSession.snapshots]
		if _btn != null:
			_btn.text = "重连"
	else:
		_status.text = "等服务器响应…（%s:%d）" % [NetSession.server_ip, NetSession.port]
