extends Control

## 主菜单（v0.0.5 重构 view 层 M1 最小闭环）。
##
## 旧项目的入口散在 strategy_map / arena 两层 UI 里，重构后先从这里起步：
##   内置关卡表（data/levels.json）+ 单关文件（data/levels/*.json）列进清单，
##   选中 → 记进 GameSession → 切对局场景。对局里按 Esc 原路回来。
##
## 加关卡的方式只有一种：往内容目录放 JSON（内置表加一行，或丢一个单关文件），
## 菜单不用改——这是内容层"数据驱动"的直接体现。

const ContentResolver = preload("res://game/framework/content_resolver.gd")
const GameSession = preload("res://game/scenes/game_session.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const MissingResourceDialog = preload("res://game/framework/missing_resource_dialog.gd")
## 单机进关也能选自己的车（DESIGN §23.9）：下拉列 `data/builds/*.json`（装配台产物）。
const BuildFile = preload("res://game/prefabs/build_file.gd")
## 客户端自带载具的临时缓存：每次游戏启动清空一遍
const JoinStore = preload("res://engine/net/session/join_store.gd")
## 只为了调它的 static `reset_campaign()`（重置战役进度）。
const StrategyMapScript = preload("res://game/scenes/strategy_map.gd")
## 摩擦调试窗（§29.30）：写 ModuleDef.mu_override，装配体每帧刷新即时生效。
const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")

const MENU_SCENE := "res://game/scenes/main_menu.tscn"
const ARENA_SCENE := "res://game/scenes/arena_view.tscn"
## 战役地图（战略层）：进关 / 编队 / 装配间都从那里走，本菜单只留一个入口。
const STRATEGY_SCENE := "res://game/scenes/strategy_map.tscn"
const LOBBY_SCENE := "res://engine/net/lobby/lobby.tscn"
## 主菜单只挂"装配台"（搭车）。装配间（整队装配）属于战略地图的子功能，
## 锻造暂时留在这里，等战略地图迁过来再挪进去。
const GARAGE_SCENE := "res://game/scenes/garage.tscn"
const FORGE_SCENE := "res://game/scenes/forge.tscn"
const LEVELS_PATH := "data/levels.json"
## 单关文件目录：菜单把这里的 *.json 也列出来（每个文件就是一关）。
const LEVEL_DIR := "data/levels"
## 手测探针目录：引擎层手测场景（非关卡），按前缀白名单列进清单尾部，
## 双击直接 change_scene 进入（不走关卡装载器）。探针里 Esc 原路回本菜单。
## 前缀用 ew_l（L0/L1/L2…手测探针统一命名）——tools/tests 里 ew_ 开头的
## 还有自动化单测（ew_signal_unit 等，跑断言就退出），不能混进来。
const PROBE_DIR := "tools/tests"
const PROBE_PREFIX := "ew_l"

const C_BG := Color(0.07, 0.09, 0.12)
const C_TEXT := Color(0.92, 0.96, 1.0)
const C_DIM := Color(0.55, 0.63, 0.72)
const C_ACCENT := Color(0.35, 0.95, 0.85)

var _list: ItemList
## 探针列（另起一列）：引擎层手测场景，与关卡列表分开。
var _probe_list: ItemList
var _status: Label
var _open_btn: Button
var _dialog: FileDialog
## 载具下拉：第 0 项「出厂模板」，其余 = 装配台导出的 build 文件名。
var _vehicle_opt: OptionButton
## 载具下拉旁的「删除」按钮：删掉已导出的 build JSON（BuildFile.discard）。
var _del_vehicle_btn: Button
## 下拉第 1 项起对应的 build 名字（下标 0 是「出厂模板」，没有名字）。
var _vehicle_names: Array = []
## 重置战役的确认框：不可逆操作，误点一下就把整局战役打回起点。
var _reset_dialog: ConfirmationDialog
## 删除载具的确认框：删文件不可逆，误点一下玩家的车就没了。
var _delete_vehicle_dialog: ConfirmationDialog
## 清单条目：{id, label, external, path}。external = 用户点名的本地 JSON。
var _entries: Array = []

## —— 摩擦调试窗（debug，正式版连同本节一起撤）——
## 五档底盘 μ 各一条**对数**滑条：值域 0.01–100.0（四个数量级、细调与
## 极端实验都够），滑条本体拉长（320px）保证精度。写 ModuleDef.mu_override，
## 装配体摩擦权威每帧刷新——进对局、改值即刻生效。
const MU_LO := 0.01
const MU_HI := 100.0
## 五档：flag → 中文名（空串 = 无接地结构，弹体/纯喷气散件那一档）。
const MU_FLAGS: Array = [
	[&"walker", "步行"],
	[&"track", "履带"],
	[&"wheel", "轮式"],
	[&"hover", "悬浮"],
	[&"", "弹体/无底盘"],
]
var _mu_win: Window
## flag → HSlider（位置空间 0–1，对数映射）与值 Label。
var _mu_sliders: Dictionary = {}
var _mu_labels: Dictionary = {}


func _ready() -> void:
	# 客户端自带载具的临时缓存：每次游戏启动清空一遍（批准生成的车当场已
	# 烘进内存，缓存只是留档，清掉不影响任何一局）。
	JoinStore.clear_all()
	# 主菜单只列清单、不加载任何载具/地图/关卡——这里**不做**内容体检
	# （2027-01-01 用户定音）：以前在这里扫整份 levels.json，把第七码头等
	# 关卡引用的缺件全算到菜单头上，菜单就弹「资源校验失败」。真正的校验
	# 在进关那一刻做（arena_view 按这一关的实际引用走清单），坏了也只拦那关。
	_build_ui()
	_refresh_list()
	_refresh_vehicles()


# ---------------------------------------------------------------- 界面

func _build_ui() -> void:
	var bg := ColorRect.new()
	bg.color = C_BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)

	var title := Label.new()
	title.text = "TheArtifact · 选择关卡"
	title.add_theme_font_size_override("font_size", 30)
	title.add_theme_color_override("font_color", C_TEXT)
	title.position = Vector2(120, 64)
	add_child(title)

	var tip := Label.new()
	tip.text = "关卡是纯 JSON：往内容目录放一份就能被菜单列出来（双击开始，滚轮/拖右侧滚动条翻列表）"
	tip.add_theme_font_size_override("font_size", 14)
	tip.add_theme_color_override("font_color", C_DIM)
	tip.position = Vector2(122, 104)
	add_child(tip)

	# 载具选择（DESIGN §23.9）：第 0 项出厂模板，其余是 `data/builds/*.json`。
	# 装配台拼完导出，回到这里就能选到——进关时优先用这台车，不经过战役账本。
	var vrow := HBoxContainer.new()
	vrow.position = Vector2(120, 124)
	vrow.add_theme_constant_override("separation", 10)
	add_child(vrow)

	var vlabel := Label.new()
	vlabel.text = "载具"
	vlabel.add_theme_font_size_override("font_size", 15)
	vlabel.add_theme_color_override("font_color", C_DIM)
	vrow.add_child(vlabel)

	_vehicle_opt = OptionButton.new()
	_vehicle_opt.custom_minimum_size = Vector2(320, 32)
	_vehicle_opt.add_theme_font_size_override("font_size", 15)
	_vehicle_opt.item_selected.connect(_on_vehicle_selected)
	vrow.add_child(_vehicle_opt)

	_del_vehicle_btn = Button.new()
	_del_vehicle_btn.text = "删除"
	_del_vehicle_btn.tooltip_text = "删除下拉里选中的载具 JSON（data/builds/<名字>.json）"
	_del_vehicle_btn.custom_minimum_size = Vector2(70, 32)
	_del_vehicle_btn.pressed.connect(_on_delete_vehicle)
	vrow.add_child(_del_vehicle_btn)

	_list = ItemList.new()
	_list.set_anchors_preset(Control.PRESET_FULL_RECT)
	_list.offset_left = 120
	# 右侧留出探针列（另起一列，不混进关卡列表——关卡列表只放能玩的）。
	_list.offset_right = -430
	_list.offset_top = 176
	_list.offset_bottom = -96
	_list.add_theme_font_size_override("font_size", 17)
	# 行距收紧：默认窗口一屏放得下现存全部关卡，最后一条不会被裁半行，
	# 看起来就像「列表到这断了」。关卡再多时靠滚动，不靠裁切。
	_list.add_theme_constant_override("v_separation", 2)
	_list.item_selected.connect(func(_i: int) -> void: _on_start())
	add_child(_list)
	# 滚动条加宽到 14px：默认 ~8px 太细，很容易整个被忽略。
	# ItemList 自带滚轮滚动，条宽只是让它"看得见、抓得住"。
	var vbar := _list.get_v_scroll_bar()
	if vbar != null:
		vbar.custom_minimum_size.x = 14

	# 探针列：引擎层手测场景（非关卡），单独一列，双击直进、Esc 回本菜单。
	var probe_title := Label.new()
	probe_title.text = "手测探针（引擎层）"
	probe_title.add_theme_font_size_override("font_size", 15)
	probe_title.add_theme_color_override("font_color", C_DIM)
	probe_title.anchor_left = 1.0
	probe_title.anchor_right = 1.0
	probe_title.offset_left = -410
	probe_title.offset_right = -120
	probe_title.offset_top = 178
	add_child(probe_title)

	_probe_list = ItemList.new()
	# 右列锚点必须整体右锚（anchor_left/right = 1）：若用 FULL_RECT（左锚=0）
	# 配右偏移，坐标语义错位，整列会飞到屏幕左侧、横跨全屏，
	# 后加入场景又画在上层——点关卡实际点中的是它（真 bug，点击模拟已复现）。
	_probe_list.anchor_left = 1.0
	_probe_list.anchor_right = 1.0
	_probe_list.anchor_bottom = 1.0
	_probe_list.offset_left = -410
	_probe_list.offset_right = -120
	_probe_list.offset_top = 206
	_probe_list.offset_bottom = -96
	_probe_list.add_theme_font_size_override("font_size", 15)
	_probe_list.item_selected.connect(_on_probe_selected)
	add_child(_probe_list)
	var pbar := _probe_list.get_v_scroll_bar()
	if pbar != null:
		pbar.custom_minimum_size.x = 14

	var row := HBoxContainer.new()
	row.position = Vector2(120, 0)
	row.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
	row.offset_left = 120
	row.offset_right = -120
	row.offset_top = -84
	row.offset_bottom = -44
	row.add_theme_constant_override("separation", 14)
	add_child(row)

	var start := Button.new()
	start.text = "开始 (Enter)"
	start.custom_minimum_size = Vector2(160, 40)
	start.add_theme_font_size_override("font_size", 17)
	start.pressed.connect(_on_start)
	row.add_child(start)

	_open_btn = Button.new()
	_open_btn.text = "打开本地关卡 JSON…"
	_open_btn.custom_minimum_size = Vector2(200, 40)
	_open_btn.add_theme_font_size_override("font_size", 17)
	_open_btn.pressed.connect(_on_open)
	row.add_child(_open_btn)

	var strategy := Button.new()
	strategy.text = "战役地图"
	strategy.custom_minimum_size = Vector2(120, 40)
	strategy.add_theme_font_size_override("font_size", 17)
	strategy.pressed.connect(func() -> void: get_tree().change_scene_to_file(STRATEGY_SCENE))
	row.add_child(strategy)

	var forge := Button.new()
	forge.text = "锻造"
	forge.custom_minimum_size = Vector2(110, 40)
	forge.add_theme_font_size_override("font_size", 17)
	forge.pressed.connect(func() -> void: get_tree().change_scene_to_file(FORGE_SCENE))
	row.add_child(forge)

	var garage := Button.new()
	garage.text = "装配台"
	garage.custom_minimum_size = Vector2(110, 40)
	garage.add_theme_font_size_override("font_size", 17)
	garage.pressed.connect(func() -> void: get_tree().change_scene_to_file(GARAGE_SCENE))
	row.add_child(garage)

	var net := Button.new()
	net.text = "联机"
	net.custom_minimum_size = Vector2(90, 40)
	net.add_theme_font_size_override("font_size", 17)
	net.pressed.connect(func() -> void: get_tree().change_scene_to_file(LOBBY_SCENE))
	row.add_child(net)

	var reset := Button.new()
	reset.text = "重置战役"
	reset.custom_minimum_size = Vector2(120, 40)
	reset.add_theme_font_size_override("font_size", 17)
	reset.pressed.connect(_on_reset_campaign)
	row.add_child(reset)

	# 摩擦调试（debug，正式版撤）：开一个五档 μ 对数滑条的小窗。
	var mu_dbg := Button.new()
	mu_dbg.text = "摩擦调试"
	mu_dbg.custom_minimum_size = Vector2(110, 40)
	mu_dbg.add_theme_font_size_override("font_size", 17)
	mu_dbg.tooltip_text = "调五档底盘摩擦系数（对数滑条 0.01–100.0），进对局即时生效"
	mu_dbg.pressed.connect(_on_mu_debug)
	row.add_child(mu_dbg)

	var quit := Button.new()
	quit.text = "退出"
	quit.custom_minimum_size = Vector2(120, 40)
	quit.add_theme_font_size_override("font_size", 17)
	quit.pressed.connect(func() -> void: get_tree().quit())
	row.add_child(quit)

	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 14)
	_status.add_theme_color_override("font_color", C_DIM)
	_status.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_status.offset_left = 120
	_status.offset_top = -36
	add_child(_status)

	_dialog = FileDialog.new()
	_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	_dialog.filters = PackedStringArray(["*.json ; 关卡 JSON"])
	_dialog.file_selected.connect(_on_level_file)
	add_child(_dialog)


## 重建关卡清单：内置表 levels.json 里的每一关 + data/levels/ 下的单关文件。
func _refresh_list() -> void:
	_entries.clear()
	_list.clear()
	# 内置关卡表（外部关卡文件生效时置空，让位给用户点名的文件）
	ContentResolver.set_level_file("")
	var text := ContentResolver.read_text(LEVELS_PATH)
	var parsed = JSON.parse_string(text) if not text.is_empty() else null
	if parsed is Dictionary:
		for lv in parsed.get("levels", []):
			if not (lv is Dictionary) or not lv.has("id"):
				continue
			_entries.append({"id": String(lv["id"]), "label": String(lv.get("label", lv["id"])),
				"external": false, "path": ""})
	# 单关文件：每个文件就是一关，id 以文件内的字段为准
	for rel in ContentResolver.list_files(LEVEL_DIR):
		if not rel.ends_with(".json"):
			continue
		var t := ContentResolver.read_text(rel)
		var p = JSON.parse_string(t) if not t.is_empty() else null
		if not (p is Dictionary) or not p.has("id"):
			continue
		_entries.append({"id": String(p["id"]), "label": String(p.get("label", p["id"])),
			"external": false, "path": ""})
	for i in _entries.size():
		var e: Dictionary = _entries[i]
		_list.add_item("%s    —    %s" % [String(e["label"]), String(e["id"])])
	if _entries.size() > 0:
		_list.select(0)
	_status.text = "共 %d 关" % _entries.size()
	# 探针列：只列引擎层手测场景（ew_l 前缀 = L0/L1/L2…手测统一命名；
	# ew_ 开头的自动化单测 ew_signal_unit 等跑断言就退出，不列）。
	if _probe_list != null:
		_probe_list.clear()
		for n in _scan_probes():
			_probe_list.add_item(n)


## 扫手测探针：tools/tests/ 下 PROBE_PREFIX 开头的 .tscn，返回名字列表（无扩展名）。
## 排除 *_unit 结尾的自动化单测：它们 _ready 跑完断言就 quit 退出整个进程，
## 一旦混进探针列，点它 = 窗口直接关闭，看起来像 crash（真 bug）。
func _scan_probes() -> PackedStringArray:
	var out := PackedStringArray()
	var dir := DirAccess.open("res://" + PROBE_DIR)
	if dir == null:
		return out
	for f in dir.get_files():
		if f.begins_with(PROBE_PREFIX) and f.ends_with(".tscn") \
				and not f.get_basename().ends_with("_unit"):
			out.append(f.get_basename())
	out.sort()
	return out


## 探针双击直进：不走关卡装载器，直接切场景（探针自身 Esc 回本菜单）。
## 必须延迟切场景：双击的第二次事件还在处理中，立即 change_scene 会把
## ItemList 连同视口当场销毁，垂死控件再查鼠标位置就报
## 「get_viewport() is null」（真报错，非误报）。
func _on_probe_selected(idx: int) -> void:
	ContentResolver.set_level_file("")
	get_tree().change_scene_to_file.call_deferred(
		"res://%s/%s.tscn" % [PROBE_DIR, _probe_list.get_item_text(idx)])


# ---------------------------------------------------------------- 动作

## 载具下拉：现扫 `data/builds/*.json`（装配台产物）。选中的名字记进
## `BuildFile.selected`，跨场景存活，进关时 `arena_view` 优先用它。
## 选「出厂模板」= 清空，回落到关卡点名 / 战役编队 / 出厂 player_demo。
func _refresh_vehicles() -> void:
	if _vehicle_opt == null:
		return
	_vehicle_names.clear()
	_vehicle_opt.clear()
	_vehicle_opt.add_item("出厂模板")
	for rel in ContentResolver.list_files(BuildFile.DIR):
		if not rel.ends_with(".json"):
			continue
		var n := rel.get_file().get_basename()
		_vehicle_names.append(n)
		_vehicle_opt.add_item(n)
	var sel := 0
	var found := false
	for i in _vehicle_names.size():
		if String(_vehicle_names[i]) == BuildFile.selected:
			sel = i + 1
			found = true
			break
	# 上次选的那份已经不在了（删了 / 换机器）：清掉，别让一个不存在的名字一路传下去
	if not found:
		BuildFile.selected = ""
	_vehicle_opt.select(sel)
	if _del_vehicle_btn != null:
		_del_vehicle_btn.disabled = _vehicle_opt.selected <= 0


func _on_vehicle_selected(idx: int) -> void:
	BuildFile.selected = "" if idx <= 0 else String(_vehicle_names[idx - 1])
	if _del_vehicle_btn != null:
		_del_vehicle_btn.disabled = idx <= 0
	if BuildFile.selected.is_empty():
		_status.add_theme_color_override("font_color", C_DIM)
		_status.text = "载具：出厂模板"
		return
	var bad := BuildFile.check(BuildFile.selected)
	if bad.is_empty():
		_status.add_theme_color_override("font_color", C_DIM)
		_status.text = "载具：%s（%s）" % [BuildFile.selected, BuildFile.rel_path(BuildFile.selected)]
	else:
		_status.text = "载具 %s 不可用：%s" % [BuildFile.selected, bad]
		_status.add_theme_color_override("font_color", Color(1.0, 0.75, 0.4))


## 删掉下拉里选的那份载具 JSON。与锻造间的「删除」同一条纪律：
## 文件删掉就找不回来，所以走一次确认框，实际删除仍交给 BuildFile.discard。
func _on_delete_vehicle() -> void:
	var idx := _vehicle_opt.selected
	if idx <= 0 or idx > _vehicle_names.size():
		return
	var name := String(_vehicle_names[idx - 1])
	if _delete_vehicle_dialog == null:
		_delete_vehicle_dialog = ConfirmationDialog.new()
		_delete_vehicle_dialog.title = "删除载具"
		_delete_vehicle_dialog.ok_button_text = "删除"
		_delete_vehicle_dialog.cancel_button_text = "取消"
		_delete_vehicle_dialog.confirmed.connect(_do_delete_vehicle)
		add_child(_delete_vehicle_dialog)
	_delete_vehicle_dialog.dialog_text = "删除载具「%s」？\n\n文件：%s\n\n删掉之后撤不回来；引用了这台车的关卡会读不到它。" % [
		name, BuildFile.rel_path(name)]
	# 确认时按弹框那一刻点名的那份删，别因为中途改了下拉而误删别的车
	_delete_vehicle_dialog.set_meta(&"target", name)
	_delete_vehicle_dialog.popup_centered(Vector2i(460, 200))


func _do_delete_vehicle() -> void:
	var name := String(_delete_vehicle_dialog.get_meta(&"target", ""))
	if name.is_empty():
		return
	var err := BuildFile.discard(name)
	if not err.is_empty():
		_status.text = "删除失败：%s" % err
		_status.add_theme_color_override("font_color", Color(1.0, 0.55, 0.45))
		return
	if BuildFile.selected == name:
		BuildFile.selected = ""
	_refresh_vehicles()
	_status.text = "已删除 %s" % BuildFile.rel_path(name)
	_status.add_theme_color_override("font_color", C_DIM)


func _on_start() -> void:
	var sel := _list.get_selected_items()
	if sel.is_empty():
		_status.text = "先在清单里选一关"
		_status.add_theme_color_override("font_color", Color(1.0, 0.75, 0.4))
		return
	var e: Dictionary = _entries[sel[0]]
	_start_level(String(e["id"]), bool(e["external"]), String(e["path"]))


## 开始一关：外部文件走 ContentResolver.set_level_file（它的目录随后成为
## 最高优先级内容根——关卡自带的子表会用关卡自己那套），内置关卡清空指向。
func _start_level(id: String, external: bool, path: String) -> void:
	if external and not path.is_empty():
		ContentResolver.set_level_file(path)
	else:
		ContentResolver.set_level_file("")
	GameSession.external_file = path if external else ""
	GameSession.level_id = StringName(id)
	GameSession.return_scene = MENU_SCENE
	get_tree().change_scene_to_file(ARENA_SCENE)


func _on_open() -> void:
	_dialog.popup_centered(Vector2i(900, 600))


## 重置战役进度：删光所有已生成的战略格副本、站位、舰队账本（战役存档 = 会变化的那个地图），
## 模板不动。走一次确认框——这是不可逆操作，误点一下就把整局战役打回起点。
func _on_reset_campaign() -> void:
	if _reset_dialog == null:
		_reset_dialog = ConfirmationDialog.new()
		_reset_dialog.title = "重置战役进度"
		_reset_dialog.dialog_text = "删除所有已生成的战略格（敌人死活、墙体破坏、关卡进度），\n舰队账本与人站的位置也一起清空。\n关卡模板不受影响，下次访问会重新生成。\n\n确定重置？"
		_reset_dialog.ok_button_text = "重置"
		_reset_dialog.cancel_button_text = "取消"
		_reset_dialog.confirmed.connect(_do_reset_campaign)
		add_child(_reset_dialog)
	_reset_dialog.popup_centered(Vector2i(460, 220))


func _do_reset_campaign() -> void:
	ContentResolver.set_level_file("")
	GameSession.external_file = ""
	var n: int = StrategyMapScript.reset_campaign()
	_status.text = "已重置战役进度：删除 %d 个关卡副本" % n
	print("[menu] 重置战役进度：删除 %d 个副本" % n)


## 用户选了本地关卡 JSON：直接记进会话并进对局（id 用文件名，loader 读的是整个文件）。
func _on_level_file(path: String) -> void:
	var id := path.get_file().get_basename()
	_start_level(id, true, path)


# ---------------------------------------------------------------- 摩擦调试窗

## 滑条位置（0–1）→ μ：对数映射，两端 MU_LO / MU_HI。
func _mu_from_pos(p: float) -> float:
	return MU_LO * pow(MU_HI / MU_LO, clampf(p, 0.0, 1.0))


## μ → 滑条位置：对数映射的逆。
func _pos_from_mu(mu: float) -> float:
	return clampf(log(mu / MU_LO) / log(MU_HI / MU_LO), 0.0, 1.0)


func _mu_text(flag: StringName) -> String:
	return "%.3f" % ModuleDefScript.chassis_mu(flag)


func _on_mu_debug() -> void:
	if _mu_win == null:
		_build_mu_window()
	for e in MU_FLAGS:
		var flag: StringName = e[0]
		var s: HSlider = _mu_sliders[flag]
		# 窗口每次打开都摆回当前生效值（可能被上次会话改过）
		s.set_value_no_signal(_pos_from_mu(ModuleDefScript.chassis_mu(flag)))
		(_mu_labels[flag] as Label).text = _mu_text(flag)
	_mu_win.popup_centered(Vector2i(520, 320))


func _build_mu_window() -> void:
	_mu_win = Window.new()
	_mu_win.title = "摩擦调试（底盘 μ，正式版撤）"
	_mu_win.min_size = Vector2i(520, 320)
	_mu_win.close_requested.connect(func() -> void: _mu_win.hide())
	add_child(_mu_win)

	var vb := VBoxContainer.new()
	vb.set_anchors_preset(Control.PRESET_FULL_RECT)
	vb.offset_left = 14
	vb.offset_right = -14
	vb.offset_top = 14
	vb.offset_bottom = -14
	vb.add_theme_constant_override("separation", 10)
	_mu_win.add_child(vb)

	var tip := Label.new()
	tip.text = "五档底盘摩擦系数 μ（对数滑条，0.01–100.0）\n改完直接进对局即可生效，已在场上的车也实时跟着变"
	tip.add_theme_font_size_override("font_size", 13)
	tip.add_theme_color_override("font_color", C_DIM)
	vb.add_child(tip)

	for e in MU_FLAGS:
		var flag: StringName = e[0]
		var name_l := Label.new()
		name_l.text = String(e[1])
		name_l.custom_minimum_size = Vector2(96, 0)
		name_l.add_theme_font_size_override("font_size", 15)
		name_l.add_theme_color_override("font_color", C_TEXT)

		var s := HSlider.new()
		s.min_value = 0.0
		s.max_value = 1.0
		s.step = 0.001
		# 长滑条：细调精度是这次的主诉求
		s.custom_minimum_size = Vector2(320, 24)
		s.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		s.value_changed.connect(_on_mu_slide.bind(flag))
		_mu_sliders[flag] = s

		var val := Label.new()
		val.custom_minimum_size = Vector2(78, 0)
		val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		val.add_theme_font_size_override("font_size", 15)
		val.add_theme_color_override("font_color", C_ACCENT)
		_mu_labels[flag] = val

		var h := HBoxContainer.new()
		h.add_theme_constant_override("separation", 12)
		h.add_child(name_l)
		h.add_child(s)
		h.add_child(val)
		vb.add_child(h)

	var hb := HBoxContainer.new()
	hb.alignment = BoxContainer.ALIGNMENT_END
	hb.add_theme_constant_override("separation", 12)
	vb.add_child(hb)

	var reset := Button.new()
	reset.text = "恢复默认"
	reset.custom_minimum_size = Vector2(110, 34)
	reset.pressed.connect(_on_mu_reset)
	hb.add_child(reset)

	var close := Button.new()
	close.text = "关闭"
	close.custom_minimum_size = Vector2(80, 34)
	close.pressed.connect(func() -> void: _mu_win.hide())
	hb.add_child(close)


func _on_mu_slide(pos: float, flag: StringName) -> void:
	var mu := _mu_from_pos(pos)
	ModuleDefScript.mu_override[flag] = mu
	(_mu_labels[flag] as Label).text = "%.3f" % mu


func _on_mu_reset() -> void:
	ModuleDefScript.mu_override.clear()
	for e in MU_FLAGS:
		var flag: StringName = e[0]
		(_mu_sliders[flag] as HSlider).set_value_no_signal(
			_pos_from_mu(ModuleDefScript.chassis_mu(flag)))
		(_mu_labels[flag] as Label).text = _mu_text(flag)
