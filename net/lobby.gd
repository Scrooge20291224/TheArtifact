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
const ContentClient = preload("res://net/content_client.gd")
const ContentHostScript = preload("res://net/content_host.gd")
const ContentCache = preload("res://net/content_cache.gd")
const ContentManifest = preload("res://content/content_manifest.gd")
const ContentResolver = preload("res://content/content_resolver.gd")
const ARENA := "res://arena.tscn"

var _status: Label
var _ip: LineEdit
var _port: LineEdit
## 内容同步的进度条：只在"做客户端"按下之后出现，同步完就进 arena
var _bar: ProgressBar
var _sync = null
var _buttons: Array = []
## 关卡文件：可以从任意文件夹挑；留空 = 用内置关卡的 id 表
var _level_edit: LineEdit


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

	# 关卡从哪个文件加载：留空 = 内置；填了（或浏览选）就从那个文件读，
	# 它引用的子 json 先找它所在目录，再找 exe 根。
	var row3 := HBoxContainer.new()
	row3.add_theme_constant_override("separation", 8)
	col.add_child(row3)
	var lab3 := Label.new()
	lab3.text = "关卡文件"
	row3.add_child(lab3)
	_level_edit = LineEdit.new()
	_level_edit.placeholder_text = "留空 = 内置关卡"
	_level_edit.custom_minimum_size = Vector2(240.0, 0.0)
	row3.add_child(_level_edit)
	var browse := Button.new()
	browse.text = "浏览…"
	browse.pressed.connect(_on_browse)
	row3.add_child(browse)

	_status = Label.new()
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status.modulate = Color(1.0, 0.72, 0.5)
	col.add_child(_status)

	# 进度页：客户端按下之后先同步内容，齐了才进场（缺内容就进场只会画错）
	_bar = ProgressBar.new()
	_bar.min_value = 0.0
	_bar.max_value = 1.0
	_bar.value = 0.0
	_bar.custom_minimum_size = Vector2(240.0, 18.0)
	_bar.visible = false
	col.add_child(_bar)

	_maybe_auto_connect()


## 命令行直连（无头验收用）：`godot ... res://net/lobby.tscn -- --connect <ip>`
## 把"做客户端"整套流程直接走一遍（同步内容 → 挂缓存根 → 进 arena）；
## 不传这个参数时行为与以前完全一样。
func _maybe_auto_connect() -> void:
	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	for i in args.size():
		if String(args[i]) != "--connect":
			continue
		var ip := "127.0.0.1"
		if i + 1 < args.size() and not String(args[i + 1]).begins_with("--"):
			ip = String(args[i + 1])
		_ip.text = ip
		_on_client()
		return


func _btn(text: String, fn: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(240.0, 36.0)
	b.pressed.connect(fn)
	_buttons.append(b)
	return b


func _on_solo() -> void:
	NetSession.stop()
	# 单人不用服务器那份内容：撤掉上一次联机留下的会话根，免得缓存文件继续遮住 pck
	ContentResolver.set_session_root("")
	ContentResolver.set_level_file(_level_edit.text)
	get_tree().change_scene_to_file(ARENA)


func _on_browse() -> void:
	var dlg := FileDialog.new()
	dlg.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	dlg.access = FileDialog.ACCESS_FILESYSTEM
	dlg.filters = PackedStringArray(["*.json ; 关卡 JSON"])
	dlg.file_selected.connect(func(p: String) -> void: _level_edit.text = p)
	add_child(dlg)
	dlg.popup_centered(Vector2i(760, 520))


func _on_host() -> void:
	# 做服务端就是用本机内容：客户端同步过来的内容本来就落在这一份里（exe 同级 content/），
	# 所以不存在"用缓存还是用本机"的选择，也不该带着上一局的会话根。
	ContentResolver.set_session_root("")
	# 关卡：填了就从那个文件加载（任意文件夹），留空就用内置关卡的 id 表
	ContentResolver.set_level_file(_level_edit.text)
	var err := NetSession.start_host(_port_value())
	if err != "":
		_status.text = err
		return
	get_tree().change_scene_to_file(ARENA)


func _on_client() -> void:
	# 客户端：**先同步内容，再进场**（缺内容就进场只会画错，也解释不了 def）
	var ip := _ip.text.strip_edges()
	if ip.is_empty():
		_status.text = "填个服务器地址"
		return
	_begin_sync(ip, _port_value())


func _begin_sync(ip: String, p: int) -> void:
	if _sync != null:
		_sync.queue_free()
		_sync = null
	_set_busy(true)
	_bar.visible = true
	_bar.value = 0.0
	var cport := p + ContentHostScript.PORT_OFFSET
	_status.text = "正在从 %s:%d 同步内容…" % [ip, cport]
	_sync = ContentClient.new()
	add_child(_sync)
	_sync.progress.connect(_on_sync_progress)
	_sync.finished.connect(_on_sync_done)
	_sync.start(ip, cport)


func _on_sync_progress(ratio: float, text: String) -> void:
	_bar.value = ratio
	_status.text = text


func _on_sync_done(ok: bool, dir: String, message: String) -> void:
	if not ok:
		_status.text = "内容同步失败：%s" % message
		_bar.visible = false
		_set_busy(false)
		return
	# 内容已经落进本机内容目录（exe 同级 `content/`），它本来就是读根里优先级最高的一份：
	# 不需要挂会话根，把上一局可能留下的撤掉就行。
	ContentResolver.set_session_root("")
	# 服务端这一局若用的是某个关卡文件，清单里会多一条 `data/levels/<原名>.json`；
	# 它已经落在本机内容目录里了，这一局就加载它；没有就回内置关卡。
	var lvl_name := ContentManifest.level_entry(_sync.entries)
	ContentResolver.set_level_file("" if lvl_name.is_empty() else ContentCache.root().path_join(lvl_name))
	var err := NetSession.start_client(_ip.text.strip_edges(), _port_value())
	if err != "":
		_status.text = err
		_bar.visible = false
		_set_busy(false)
		return
	_status.text = "内容已就绪 · 进入战场"
	get_tree().change_scene_to_file(ARENA)


func _set_busy(on: bool) -> void:
	for b in _buttons:
		if is_instance_valid(b):
			b.disabled = on


func _port_value() -> int:
	var p := int(_port.text.strip_edges())
	return p if p > 0 and p < 65536 else NetSession.DEFAULT_PORT
