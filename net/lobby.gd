extends Control

## 入口场景：先选角色，再进同一个 arena。
##
## 三条分支只有一处不同——`NetSession.mode`：
##   单人   → 一切照旧，进程里没有 socket
##   服务端 → 开 UDP 端口，跑唯一一份真物理，每 50ms 广播一次世界快照
##   客户端 → **立刻冻结本地模拟**（观看模式）；"连接"按钮在进场之后
##            （按需求：先进去，再连；见 net/net_overlay.gd）
##
## 关卡内容两端读同一份 JSON，所以客户端不需要服务器发地图。

const NetSession = preload("res://net/net_session.gd")
const ARENA := "res://arena.tscn"

var _status: Label
var _ip: LineEdit
var _port: LineEdit


func _ready() -> void:
	var col := VBoxContainer.new()
	col.set_anchors_preset(Control.PRESET_CENTER)
	col.grow_horizontal = Control.GROW_DIRECTION_BOTH
	col.grow_vertical = Control.GROW_DIRECTION_BOTH
	col.add_theme_constant_override("separation", 10)
	add_child(col)

	var title := Label.new()
	title.text = "THE ARTIFACT · 联机入口"
	title.add_theme_font_size_override("font_size", 26)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	col.add_child(title)

	col.add_child(_btn("单人（本机）", _on_solo))
	col.add_child(_btn("做服务（房主）", _on_host))
	col.add_child(_btn("做客户端（观看）", _on_client))

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	col.add_child(row)
	var lab := Label.new()
	lab.text = "服务器地址"
	row.add_child(lab)
	_ip = LineEdit.new()
	_ip.text = "127.0.0.1"
	_ip.custom_minimum_size = Vector2(160.0, 0.0)
	row.add_child(_ip)

	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 8)
	col.add_child(row2)
	var lab2 := Label.new()
	lab2.text = "端口"
	row2.add_child(lab2)
	_port = LineEdit.new()
	_port.text = str(NetSession.DEFAULT_PORT)
	_port.custom_minimum_size = Vector2(80.0, 0.0)
	row2.add_child(_port)

	_status = Label.new()
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.modulate = Color(1.0, 0.72, 0.5)
	col.add_child(_status)


func _btn(text: String, fn: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(240.0, 36.0)
	b.pressed.connect(fn)
	return b


func _on_solo() -> void:
	NetSession.stop()
	get_tree().change_scene_to_file(ARENA)


func _on_host() -> void:
	var err := NetSession.start_host(_port_value())
	if err != "":
		_status.text = err
		return
	get_tree().change_scene_to_file(ARENA)


func _on_client() -> void:
	# 只切角色、不建 socket：连接按钮在进场之后按
	NetSession.prepare_client(_port_value())
	NetSession.server_ip = _ip.text.strip_edges()
	get_tree().change_scene_to_file(ARENA)


func _port_value() -> int:
	var p := int(_port.text.strip_edges())
	return p if p > 0 and p < 65536 else NetSession.DEFAULT_PORT
