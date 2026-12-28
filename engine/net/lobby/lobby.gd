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

const NetSession = preload("res://engine/net/session/net_session.gd")
const ContentClient = preload("res://engine/net/content/content_client.gd")
const ContentHostScript = preload("res://engine/net/content/content_host.gd")
const ContentCache = preload("res://engine/net/content/content_cache.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
## 装配台产物（`data/builds/<名字>.json`）：进场景前在这里过一道校验（DESIGN §23.9）
const BuildFile = preload("res://game/prefabs/build_file.gd")
const GameSession = preload("res://game/scenes/game_session.gd")
## 客户端自带载具的临时缓存：大厅也可能被命令行直进，同样做启动清空
const JoinStore = preload("res://engine/net/session/join_store.gd")
const ARENA := "res://game/scenes/arena_view.tscn"
const MENU_SCENE := "res://game/scenes/main_menu.tscn"
## 只为了调它的 static `reset_campaign()`（重置战役进度）
const StrategyMapScript = preload("res://game/scenes/strategy_map.gd")

var _status: Label
## 重置战役进度的确认框（第一次点重置时建）
var _reset_dialog: ConfirmationDialog
var _ip: LineEdit
var _port: LineEdit
## 内容同步的进度条：只在"做客户端"按下之后出现，同步完就进 arena
var _bar: ProgressBar
var _sync = null
var _buttons: Array = []
## 关卡文件：可以从任意文件夹挑；留空 = 用内置关卡的 id 表
var _level_edit: LineEdit
## 载具配置：装配台导出的那份车（`data/builds/<名字>.json`）；第一项「出厂模板」= 不配
var _build_pick: OptionButton


func _ready() -> void:
	JoinStore.clear_all()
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
	col.add_child(_btn("装配台（试验）", _on_garage))
	col.add_child(_btn("锻造间（试验）", _on_forge))
	col.add_child(_btn("战略地图（试验）", _on_strategy))
	col.add_child(_btn("重置战役进度", _on_reset_campaign))
	col.add_child(_btn("返回主菜单", _on_back_to_menu))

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

	# 载具配置：装配台导出的那份车（DESIGN §23.9）。**列出来选，不靠手打名字**——
	# 手打那版要玩家记住"装配台里起的名字"，打错一个字就静默回落到出厂车，
	# 表现就是"我明明指定了自己的车，进游戏还是默认的"。列表由内容目录现扫，
	# 从装配台返回时本场景会重建，新导出的车自动出现。
	var row4 := HBoxContainer.new()
	row4.add_theme_constant_override("separation", 8)
	col.add_child(row4)
	var lab4 := Label.new()
	lab4.text = "载具配置"
	row4.add_child(lab4)
	_build_pick = OptionButton.new()
	_build_pick.custom_minimum_size = Vector2(240.0, 0.0)
	_build_pick.tooltip_text = "装配台导出的车（data/builds/*.json）；出厂模板 = 不配"
	_fill_builds()
	row4.add_child(_build_pick)
	# 删除：玩家不该为了删一辆车去翻 AppData（那还是隐藏目录）
	var del := Button.new()
	del.text = "删除"
	del.tooltip_text = "把选中的这辆车从内容目录删掉（会二次确认，删了撤不回来）"
	del.pressed.connect(_on_delete_build)
	row4.add_child(del)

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


## 命令行直连（无头验收用）：`godot ... res://engine/net/lobby/lobby.tscn -- --connect <ip>`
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


func _on_back_to_menu() -> void:
	NetSession.stop()
	ContentResolver.set_session_root("")
	ContentResolver.set_level_file("")
	get_tree().change_scene_to_file(MENU_SCENE)


## 0.0.5 的对局视图经 GameSession 传递关卡上下文；联机入口也走同一道闸，
## 这样缺资源弹窗、Esc 返回都能原路退回本大厅。
func _enter_arena(external: String) -> void:
	GameSession.external_file = external
	var m := ContentManifest.build(&"dock_demo")
	GameSession.level_id = StringName(String(m.get("level", "dock_demo")))
	GameSession.return_scene = "res://engine/net/lobby/lobby.tscn"
	get_tree().change_scene_to_file(ARENA)


func _on_solo() -> void:
	if not _gate_build():
		return
	NetSession.stop()
	# 单人不用服务器那份内容：撤掉上一次联机留下的会话根，免得缓存文件继续遮住 pck
	ContentResolver.set_session_root("")
	ContentResolver.set_level_file(_level_edit.text)
	_enter_arena(_level_edit.text)


## 删除选中的那辆车。**必须先问一句**：文件删掉就找不回来了。
func _on_delete_build() -> void:
	var name := String(_build_pick.get_item_metadata(_build_pick.selected))
	if name.is_empty():
		_status.text = "「出厂模板」不是文件，没有可删的"
		return
	var dlg := ConfirmationDialog.new()
	dlg.title = "删除载具"
	dlg.dialog_text = "删除载具「%s」？\n\n文件：%s\n删掉之后撤不回来（要再造一辆得回装配台）。" % [
		name, BuildFile.rel_path(name)]
	dlg.ok_button_text = "删除"
	dlg.cancel_button_text = "算了"
	dlg.confirmed.connect(func() -> void:
		_delete_build(name)
		dlg.queue_free())
	dlg.canceled.connect(func() -> void: dlg.queue_free())
	add_child(dlg)
	dlg.popup_centered(Vector2i(460, 0))


func _delete_build(name: String) -> void:
	var err := BuildFile.discard(name)
	if not err.is_empty():
		_status.text = "删除失败：%s" % err
		return
	# 删掉的正好是这局要用的那辆：把选择清掉，免得下一个进场的门去读一个已经不存在的文件
	if String(BuildFile.selected) == name:
		BuildFile.selected = ""
	_fill_builds()
	_status.text = "已删除 %s" % BuildFile.rel_path(name)


## 把内容目录里现有的 build 列进下拉框：第 0 项「出厂模板」的 metadata 是 ""。
## 默认选中上次用过的那份（没有就选 `player`，再没有就选第一份 build）——
## 玩家只要**不主动改**，开的就是自己造的车，不会再悄悄回落到出厂车。
func _fill_builds() -> void:
	_build_pick.clear()
	_build_pick.add_item("出厂模板")
	_build_pick.set_item_metadata(0, "")
	var want := String(BuildFile.selected)
	if want.is_empty():
		want = BuildFile.DEFAULT_NAME
	var picked := -1
	for f in ContentResolver.list_files(BuildFile.DIR):
		var n := f.get_file().get_basename()
		var idx := _build_pick.item_count
		_build_pick.add_item(n)
		_build_pick.set_item_metadata(idx, n)
		if n == want:
			picked = idx
	if picked < 0 and _build_pick.item_count > 1:
		picked = 1
	_build_pick.select(picked if picked >= 0 else 0)


## 载具配置这一道门（DESIGN §23.9）：选了车就**必须**读得动。
## 读不动 = 停在入口、只报原因，不进战场（"带半台车进场"比"进不去"难查得多）。
## 选「出厂模板」不是失败，那是明确的"这局不配车"。
func _gate_build() -> bool:
	var name := String(_build_pick.get_item_metadata(_build_pick.selected))
	if name.is_empty():
		BuildFile.selected = ""
		return true
	if not BuildFile.exists(name):
		BuildFile.selected = ""
		_status.text = "没有 %s，用出厂车进场" % BuildFile.rel_path(name)
		return true
	var err := BuildFile.check(name)
	if err.is_empty():
		BuildFile.selected = name
		return true
	BuildFile.selected = ""
	_status.text = "载具配置加载失败：%s —— 已停在入口，未进入战场。" % err
	return false


func _on_browse() -> void:
	var dlg := FileDialog.new()
	dlg.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	dlg.access = FileDialog.ACCESS_FILESYSTEM
	dlg.filters = PackedStringArray(["*.json ; 关卡 JSON"])
	dlg.file_selected.connect(func(p: String) -> void: _level_edit.text = p)
	add_child(dlg)
	dlg.popup_centered(Vector2i(760, 520))


func _on_host() -> void:
	if not _gate_build():
		return
	# 做服务端就是用本机内容：客户端同步过来的内容本来就落在这一份里（exe 同级 content/），
	# 所以不存在"用缓存还是用本机"的选择，也不该带着上一局的会话根。
	ContentResolver.set_session_root("")
	# 关卡：填了就从那个文件加载（任意文件夹），留空就用内置关卡的 id 表
	ContentResolver.set_level_file(_level_edit.text)
	var err := NetSession.start_host(_port_value())
	if err != "":
		_status.text = err
		return
	_enter_arena(_level_edit.text)


## 装配台（DESIGN §23 · 实验版）：纯配置界面，目前不落盘，只看拖拽/吸附的手感。
func _on_garage() -> void:
	NetSession.stop()
	ContentResolver.set_session_root("")
	get_tree().change_scene_to_file("res://game/scenes/garage.tscn")


## 锻造间（DESIGN §24 · 实验版）：玩家自己画零件，产物进装配间托盘。
func _on_forge() -> void:
	NetSession.stop()
	ContentResolver.set_session_root("")
	get_tree().change_scene_to_file("res://game/scenes/forge.tscn")


## 战略地图（DESIGN §25.12 · 实验版）：独立的局外层，不是关卡；
## 从它按 Enter 进战术关时才会 `set_level_file`，所以这里先把上一局留下的关卡文件撤掉。
func _on_strategy() -> void:
	NetSession.stop()
	ContentResolver.set_session_root("")
	ContentResolver.set_level_file("")
	get_tree().change_scene_to_file("res://game/scenes/strategy_map.tscn")


## 重置战役进度：删光所有已生成的战略格副本（战役存档 = 会变化的那个地图），
## 模板不动。走一次确认框——这是不可逆操作，误点一下就把整局战役打回起点。
func _on_reset_campaign() -> void:
	if _reset_dialog == null:
		_reset_dialog = ConfirmationDialog.new()
		_reset_dialog.title = "重置战役进度"
		_reset_dialog.dialog_text = "删除所有已生成的战略格（敌人死活、墙体破坏、关卡进度）。\n关卡模板不受影响，下次访问会重新生成。\n\n确定重置？"
		_reset_dialog.ok_button_text = "重置"
		_reset_dialog.cancel_button_text = "取消"
		_reset_dialog.confirmed.connect(_do_reset_campaign)
		add_child(_reset_dialog)
	_reset_dialog.popup_centered(Vector2i(460, 200))


func _do_reset_campaign() -> void:
	ContentResolver.set_level_file("")
	var n := StrategyMapScript.reset_campaign()
	if _status != null:
		_status.text = "已重置战役进度：删除 %d 个关卡副本" % n
	print("[lobby] 重置战役进度：删除 %d 个副本" % n)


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
	# 客户端本机也有一台"影子车"要摆：配置读不动同样不进场
	if not _gate_build():
		_bar.visible = false
		_set_busy(false)
		return
	var err := NetSession.start_client(_ip.text.strip_edges(), _port_value())
	if err != "":
		_status.text = err
		print("[lobby] 连接失败：%s" % err)
		_bar.visible = false
		_set_busy(false)
		return
	_status.text = "内容已就绪 · 进入战场"
	_enter_arena(ContentResolver.level_file())


func _set_busy(on: bool) -> void:
	for b in _buttons:
		if is_instance_valid(b):
			b.disabled = on


func _port_value() -> int:
	var p := int(_port.text.strip_edges())
	return p if p > 0 and p < 65536 else NetSession.DEFAULT_PORT
