extends "res://tools/tests/test_kit.gd"

## 【测试工装 · 不属于引擎】资源删除与进关缺失拦截回归（2026-12-26）。
##
## 验三条线：
##   ① 主菜单载具下拉「删除」→ BuildFile.discard，下拉与 selected 同步清掉；
##   ② 装配台「已导出的配置」删除 + 锻造间「已有零件」删除 → 文件与模块缓存同步清掉；
##   ③ ContentManifest.missing_resources 顺着依赖树报「找不到资源 xxx」：
##      缺失 build JSON、缺失锻造模块 JSON、模块引用未登记材质。
## 全部用临时名字 / 临时目录，测完清理，不污染 data/。
##
## 用法：godot --headless --path . res://tools/tests/resource_check_unit.tscn

const MainMenuScene = preload("res://game/scenes/main_menu.tscn")
const GarageScene = preload("res://game/scenes/garage.tscn")
const ForgeScene = preload("res://game/scenes/forge.tscn")
const ArenaScene = preload("res://game/scenes/arena_view.tscn")
const BuildFile = preload("res://game/prefabs/build_file.gd")
const ForgeFile = preload("res://game/prefabs/forge_file.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")
const ContentManifest = preload("res://game/framework/content_manifest.gd")
const GameSession = preload("res://game/scenes/game_session.gd")

const TEST_BUILD := "__resource_check_build__"
const TEST_FORGED := "__resource_check_mod__"
const TEST_LEVEL := "__resource_check_level__"

var _menu = null
var _garage = null
var _forge = null
var _arena = null
var _level_path := ""
var _saved_selected := ""


func _ready() -> void:
	_tag = "resource_check"
	_saved_selected = BuildFile.selected
	_clean_temp()
	await _scene_menu_delete()
	await _scene_garage_delete()
	await _scene_forge_delete()
	await _scene_missing_resources()
	await _scene_arena_dialog()
	await _scene_arena_missing_draw()
	await _scene_generic_nested()
	await _scene_invalid_id_nested()
	_manifest_contract()
	_clean_temp()
	BuildFile.selected = _saved_selected
	ModuleDefs.reload()
	ContentResolver.set_level_file("")
	_finish()


func _clean_temp() -> void:
	for p in [BuildFile.abs_path(TEST_BUILD), ForgeFile.abs_path(TEST_FORGED), _level_path]:
		if not p.is_empty() and FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)
	_level_path = ""


func _write_build(name: String, module_ids: Array) -> void:
	var mods := []
	for i in module_ids.size():
		mods.append({
			"module": String(module_ids[i]),
			"role": "hull" if i == 0 else "",
			"mirror": false,
			"pos": [0.0, 0.0],
			"rot": 0.0,
			"mate": {"to": -1, "self": "", "other": ""},
		})
	var data := {"schema": BuildFile.SCHEMA, "id": name, "modules": mods}
	_check(BuildFile.save(name, data).is_empty(), "临时 build 写入成功：%s" % name)


func _write_forged(name: String, material: String) -> void:
	var entry := {"id": "forged:" + name, "label": name, "material": material,
		"polygon": [[-10, -10], [10, -10], [10, 10], [-10, 10]]}
	_check(ForgeFile.save(name, entry).is_empty(), "临时锻造件写入成功：%s" % name)
	ModuleDefs.reload()


func _scene_menu_delete() -> void:
	_write_build(TEST_BUILD, ["core:demo_hull"])
	BuildFile.selected = TEST_BUILD
	_menu = MainMenuScene.instantiate()
	add_child(_menu)
	await get_tree().process_frame
	var idx := -1
	for i in _menu._vehicle_names.size():
		if String(_menu._vehicle_names[i]) == TEST_BUILD:
			idx = i + 1
	_check(idx > 0, "主菜单载具下拉列出临时载具")
	_check(_menu._vehicle_opt.selected == idx, "主菜单下拉选中临时载具")
	_check(not _menu._del_vehicle_btn.disabled, "删除按钮可用")
	_menu._on_delete_vehicle()
	_check(_menu._delete_vehicle_dialog != null, "删除载具弹出确认框")
	_check(_menu._delete_vehicle_dialog.dialog_text.contains(TEST_BUILD), "确认框点名要删的载具")
	_menu._vehicle_opt.select(0)  # 弹框期间改了下拉，确认仍只删弹框点名的那份
	_menu._do_delete_vehicle()
	_check(not BuildFile.exists(TEST_BUILD), "主菜单删除后载具 JSON 不在了")
	_check(BuildFile.selected.is_empty(), "删掉当前选中的车后 selected 清空")
	_check(_menu._vehicle_opt.selected == 0, "下拉回落到「出厂模板」")
	_check(_menu._del_vehicle_btn.disabled, "出厂模板不可删")
	_menu.queue_free()
	await get_tree().process_frame


func _scene_garage_delete() -> void:
	_write_build(TEST_BUILD, ["core:demo_hull"])
	BuildFile.selected = TEST_BUILD
	_garage = GarageScene.instantiate()
	add_child(_garage)
	await get_tree().process_frame
	var idx := -1
	for i in _garage._saved_opt.item_count:
		if _garage._saved_opt.get_item_text(i) == TEST_BUILD:
			idx = i
	_check(idx > 0, "装配台已导出的配置下拉列出临时载具")
	_garage._saved_opt.select(idx)
	_garage._on_saved_selected(idx)
	_check(not _garage._del_saved_btn.disabled, "装配台删除按钮可用")
	_garage._on_delete_saved()
	_check(_garage._delete_saved_dialog != null, "装配台删除弹出确认框")
	_garage._saved_opt.select(0)
	_garage._do_delete_saved()
	_check(not BuildFile.exists(TEST_BUILD), "装配台删除后载具 JSON 不在了")
	_check(BuildFile.selected.is_empty(), "装配台删除后 selected 清空")
	_check(_garage._export_label.text.begins_with("已删除"), "装配台显示删除结果")
	_garage.queue_free()
	await get_tree().process_frame


func _scene_forge_delete() -> void:
	_write_forged(TEST_FORGED, "armor")
	var fid := StringName(ModuleDefs.FORGED_PREFIX + TEST_FORGED)
	_check(ModuleDefs.has(fid), "锻造件已进模块缓存")
	_forge = ForgeScene.instantiate()
	add_child(_forge)
	await get_tree().process_frame
	var found := false
	for c in _forge._forged_list.get_children():
		if c is HBoxContainer and c.get_child(0) is Label:
			# 统一清单（4a97dd5）行格式 = 显示名［N口］，按前缀匹配
			if (c.get_child(0) as Label).text.begins_with(TEST_FORGED):
				found = true
	_check(found, "锻造间「已有零件」列出临时模块")
	_forge._ask_delete_module(fid)
	_forge._delete_module(fid)
	_check(not ForgeFile.exists(TEST_FORGED), "锻造间删除后模块 JSON 不在了")
	_check(not ModuleDefs.has(fid), "锻造间删除后模块缓存同步清掉")
	_forge.queue_free()
	await get_tree().process_frame


func _scene_missing_resources() -> void:
	# 基线：正常关卡无缺失
	BuildFile.selected = ""
	_check(ContentManifest.missing_resources(&"dock_demo").is_empty(), "基线关卡无缺失资源")

	# ① 关卡点名的 build 不存在：按既有回落语义不误拦（手测关常这么写）
	_level_path = ProjectSettings.globalize_path("user://").path_join("%s.json" % TEST_LEVEL)
	var f := FileAccess.open(_level_path, FileAccess.WRITE)
	f.store_string(JSON.stringify({"id": TEST_LEVEL, "player": {"build": "__no_such_build__"}}))
	f.close()
	ContentResolver.set_level_file(_level_path)
	var miss := ContentManifest.missing_resources(StringName(TEST_LEVEL))
	_check(miss.is_empty(), "关卡点名的可选 build 不存在时不误拦")
	ContentResolver.set_level_file("")

	# ② 载具 JSON 引用的模块 id 未登记（文件都在）：报「无效的id:xxxx」
	_write_build(TEST_BUILD, ["core:demo_hull", "core:__no_such_module__"])
	BuildFile.selected = TEST_BUILD
	miss = ContentManifest.missing_resources(&"dock_demo")
	_check(miss.has("无效的id:core:__no_such_module__"),
		"模块 id 未登记报「无效的id:core:__no_such_module__」")
	_check(not miss.has("找不到资源 data/units/modules.json"),
		"纯 id 断引用不误报成「找不到资源」")
	_check(not ContentManifest.is_clean(ContentManifest.build(&"dock_demo")),
		"清单 is_clean 仍能报出断引用")

	# ③ 载具引用的锻造模块 JSON 被删
	_write_build(TEST_BUILD, ["core:demo_hull", "forged:" + TEST_FORGED])
	miss = ContentManifest.missing_resources(&"dock_demo")
	_check(miss.has("找不到资源 %s" % ForgeFile.rel_path(TEST_FORGED)),
		"缺模块 JSON 报「找不到资源 %s」" % ForgeFile.rel_path(TEST_FORGED))

	# ④ 模块引用的材质 id 未登记（材质 JSON 文件还在）：报「无效的id:xxxx」
	_write_forged(TEST_FORGED, "__no_such_mat__")
	miss = ContentManifest.missing_resources(&"dock_demo")
	_check(miss.has("无效的id:__no_such_mat__"),
		"材质 id 未登记报「无效的id:__no_such_mat__」")
	_check(not ContentManifest.is_clean(ContentManifest.build(&"dock_demo")),
		"清单 is_clean 仍能报出材质断引用")
	BuildFile.selected = ""


func _scene_arena_dialog() -> void:
	GameSession.return_scene = "res://game/scenes/main_menu.tscn"
	_arena = ArenaScene.instantiate()
	add_child(_arena)
	await get_tree().process_frame
	_check(_arena.sim != null, "无缺失时 arena 正常起仿真")
	_arena._show_missing_and_return(PackedStringArray(["找不到资源 data/builds/__no_such_build__.json"]))
	var dlg = _arena.get_child(_arena.get_child_count() - 1)
	_check(dlg is AcceptDialog, "资源缺失弹出 AcceptDialog")
	_check(String((dlg as AcceptDialog).dialog_text).contains(
		"找不到资源 data/builds/__no_such_build__.json"), "弹窗给出「找不到资源 xxx」")
	_check((dlg as AcceptDialog).ok_button_text == "返回", "弹窗按钮为「返回」")
	_arena.queue_free()
	await get_tree().process_frame


## 真·删掉锻造件 JSON 后用引用它的车进关：_ready 早退（sim==null），
## 后续绘制帧不得解引用 sim 而崩，必须安稳弹出「找不到资源」。
func _scene_arena_missing_draw() -> void:
	_write_forged(TEST_FORGED, "armor")
	_check(ForgeFile.discard(TEST_FORGED).is_empty(), "模拟玩家删掉锻造模块 JSON")
	ModuleDefs.reload()
	_write_build(TEST_BUILD, ["core:demo_hull", "forged:" + TEST_FORGED])
	BuildFile.selected = TEST_BUILD
	GameSession.return_scene = "res://game/scenes/main_menu.tscn"
	_arena = ArenaScene.instantiate()
	add_child(_arena)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(_arena.sim == null, "缺模块 JSON 时 arena 不建仿真")
	var dlg: AcceptDialog = null
	for c in _arena.get_children():
		if c is AcceptDialog:
			dlg = c
			break
	_check(dlg != null, "缺模块 JSON 时弹出 AcceptDialog 而非崩溃")
	_check(dlg != null and String((dlg as AcceptDialog).dialog_text).contains(
		ForgeFile.rel_path(TEST_FORGED)), "弹窗点名缺失的模块 JSON")
	_arena.queue_free()
	await get_tree().process_frame
	BuildFile.selected = ""


## 通用嵌套引用体检：不限业务链、不限层级、不限键名，缺哪份 JSON 都报「找不到资源」。
func _scene_generic_nested() -> void:
	# ① 任意深度的字典/数组里的 module → 锻造件 JSON（第 5 层）
	_write_forged(TEST_FORGED, "armor")
	_check(ForgeFile.discard(TEST_FORGED).is_empty(), "删掉深层嵌套引用的锻造件")
	ModuleDefs.reload()
	var deep := {"a": [{"b": {"c": [{"d": {"module": "forged:" + TEST_FORGED}}]}}]}
	var miss := ContentManifest.missing_of(deep)
	_check(miss.has("找不到资源 %s" % ForgeFile.rel_path(TEST_FORGED)),
		"任意层级嵌套的 module → 锻造件 JSON 缺失也报「找不到资源」")
	_check(ContentManifest.message(miss).contains("无法加载！"),
		"统一文案带「无法加载！」")

	# ② 任意键名、任意层级的 .json 路径字符串
	var deep_path := {"a": {"b": [{"c": {"any_key":
		"data/strategy/templates/__no_such_tpl__.json"}}]}}
	miss = ContentManifest.missing_of(deep_path)
	_check(miss.has("找不到资源 data/strategy/templates/__no_such_tpl__.json"),
		"任意键名/层级的 .json 路径缺失也报「找不到资源」")

	# ③ 注释/纯文本里的路径不误报
	_check(ContentManifest.missing_of({
		"comment": "data/xxx.json", "label": "data/yyy.json"}).is_empty(),
		"注释与纯文本里的路径不误报")

	# ④ 三层业务链：build → 锻造模块 → 弹药（锻造件）
	var bullet_forged := "__resource_check_bullet__"
	var entry := {"id": "forged:" + TEST_FORGED, "label": TEST_FORGED, "material": "armor",
		"polygon": [[-10, -10], [10, -10], [10, 10], [-10, 10]],
		"abilities": [{"type": "weapon", "bullet": "forged:" + bullet_forged}]}
	_check(ForgeFile.save(TEST_FORGED, entry).is_empty(), "写入带嵌套弹药引用的锻造件")
	ModuleDefs.reload()
	_write_build(TEST_BUILD, ["core:demo_hull", "forged:" + TEST_FORGED])
	BuildFile.selected = TEST_BUILD
	miss = ContentManifest.missing_resources(&"dock_demo")
	_check(miss.has("找不到资源 %s" % ForgeFile.rel_path(bullet_forged)),
		"build → 锻造模块 → 弹药 3 层嵌套缺文件也能报出")
	BuildFile.selected = ""

	# ⑤ 战略图 JSON → templates 路径 → 模板文件：端到端弹窗，不崩
	var dir := "user://__resource_check_session__"
	_rm_tree(dir)
	_write_text(ProjectSettings.globalize_path(dir).path_join("data/strategy/map.json"),
		JSON.stringify({"templates": {
			"open": "data/strategy/templates/__missing_tpl__.json"}}))
	ContentResolver.set_session_root(ProjectSettings.globalize_path(dir))
	miss = ContentManifest.missing_of("data/strategy/map.json")
	_check(miss.has("找不到资源 data/strategy/templates/__missing_tpl__.json"),
		"战略模板路径嵌套引用缺失被通用体检抓出")
	var strat = load("res://game/scenes/strategy_map.tscn").instantiate()
	add_child(strat)
	await get_tree().process_frame
	var dlg: AcceptDialog = null
	for c in strat.get_children():
		if c is AcceptDialog:
			dlg = c
			break
	_check(dlg != null and String(dlg.dialog_text).contains("__missing_tpl__.json"),
		"战略图嵌套引用缺失弹「找不到资源」而非崩溃")
	_check(dlg != null and String(dlg.dialog_text).contains("无法加载！"),
		"战略图弹窗文案统一为「无法加载！」")
	_check(strat._map == null, "战略图缺资源时不开局")
	strat.queue_free()
	await get_tree().process_frame
	ContentResolver.set_session_root("")
	_rm_tree(dir)


## 第三种情况：纯 id 在候选表里查不到 → 「无效的id:xxxx」，且与缺文件提示分开。
## 覆盖「关卡 → 地图 json → nature json → 丢失的 nature 材质 id」四层链，以及端到端弹窗。
func _scene_invalid_id_nested() -> void:
	var dir := "user://__resource_check_invalid_id__"
	_rm_tree(dir)
	var root := ProjectSettings.globalize_path(dir)
	var lost_id := "__lost_nature_mat__"

	# ① 任意层级纯 id 断引用
	var miss := ContentManifest.missing_of({
		"a": [{"b": {"c": {"material": lost_id}}}]})
	_check(miss.has("无效的id:%s" % lost_id),
		"任意层级纯 id 断引用报「无效的id:%s」" % lost_id)
	_check(ContentManifest.message(miss) == "无效的id:%s" % lost_id,
		"无效 id 提示不加「无法加载！」，与缺文件口径分开")

	# ② 关卡 → 地图 json → nature json → 材质纯 id（真实四层链）
	_write_text(root.path_join("data/levels/__invalid_id_level__.json"),
		JSON.stringify({"id": "__invalid_id_level__", "map": "dock_chain"}))
	_write_text(root.path_join("data/world/maps.json"),
		JSON.stringify({"maps": [{"id": "dock_chain",
			"nature": "data/world/__nature_chain__.json"}]}))
	_write_text(root.path_join("data/world/__nature_chain__.json"),
		JSON.stringify({"regions": [{"material": lost_id}]}))
	ContentResolver.set_session_root(root)
	miss = ContentManifest.missing_of("data/levels/__invalid_id_level__.json")
	_check(miss.has("无效的id:%s" % lost_id),
		"关卡→地图→nature→材质纯 id 四层链报「无效的id:%s」" % lost_id)
	_check(not miss.has("找不到资源 data/world/nature_materials.json"),
		"材质表文件还在时不误报「找不到资源」")

	# ③ 端到端弹窗：战略入口挂同一条 nature 链
	_write_text(root.path_join("data/strategy/map.json"),
		JSON.stringify({"templates": {"open": "data/world/__nature_chain__.json"}}))
	var strat = load("res://game/scenes/strategy_map.tscn").instantiate()
	add_child(strat)
	await get_tree().process_frame
	var dlg: AcceptDialog = null
	for c in strat.get_children():
		if c is AcceptDialog:
			dlg = c
			break
	_check(dlg != null and String(dlg.dialog_text).contains("无效的id:%s" % lost_id),
		"嵌套纯 id 断引用弹「无效的id:%s」而非崩溃" % lost_id)
	_check(strat._map == null, "无效 id 时战略图不开局")
	strat.queue_free()
	await get_tree().process_frame
	ContentResolver.set_session_root("")
	_rm_tree(dir)

	# ④ 关卡自带 regions 地形快照时，map 同名标签不查 maps.json（与 level_loader 同口径）
	_check(ContentManifest.missing_of({
		"id": "inline_snapshot", "map": "inline_snapshot",
		"regions": [{"material": "ground"}]}).is_empty(),
		"关卡自带 regions 快照时 map 同名不误报「无效的id」")


## 联机清单契约（原 netplay_unit._t_content_manifest 迁入）：
## 一关要哪些文件、角色/大小是否齐全、未知关卡能否点名并带祖先链。
func _manifest_contract() -> void:
	var m: Dictionary = ContentManifest.build(&"dock_demo")
	var names: PackedStringArray = ContentManifest.names(m)
	# 统一模块目录（2027-01-01）：模块一文件一条，整目录都进清单
	var module_files: PackedStringArray = ContentResolver.list_files(
		preload("res://game/prefabs/module_defs.gd").MODULES_DIR)
	var expect := 7 + module_files.size()
	_check(names.size() == expect, "清单覆盖 7 张表 + %d 个模块文件（当前 %d）"
		% [module_files.size(), names.size()])
	for want in ["data/levels.json", "data/world/maps.json", "data/units/npcs.json",
			"data/units/vehicles.json",
			"data/units/evolutions.json", "data/units/artifact_materials.json",
			"data/world/nature_materials.json"]:
		_check(names.has(want), "清单含 %s" % want)
	var module_ok := true
	for mf in module_files:
		if not names.has(mf):
			module_ok = false
	_check(module_ok, "统一模块目录里每个文件都在清单里")
	var all_draw := true
	var size_ok := true
	for e in m["entries"]:
		if String(e["kind"]) != "draw":
			all_draw = false
		if int(e["size"]) <= 0:
			size_ok = false
	_check(all_draw and size_ok, "每个条目都是 draw 且带正文件大小")
	_check(ContentManifest.is_clean(m), "出厂内容没有缺文件 / 断引用")
	var bad: Dictionary = ContentManifest.build(&"no_such_level")
	var broken: Array = bad["broken"]
	_check(broken.size() == 1 and String(broken[0]["what"]).contains("no_such_level"),
		"未知关卡被点名")
	var chain: PackedStringArray = broken[0]["chain"] if broken.size() > 0 else PackedStringArray()
	_check(chain.has("data/levels.json"), "未知关卡的链从 data/levels.json 起")


func _write_text(abs: String, text: String) -> bool:
	DirAccess.make_dir_recursive_absolute(abs.get_base_dir())
	var f := FileAccess.open(abs, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(text)
	f.close()
	return true


func _rm_tree(path: String) -> void:
	var abs := ProjectSettings.globalize_path(path)
	if not DirAccess.dir_exists_absolute(abs):
		return
	var d := DirAccess.open(abs)
	if d == null:
		return
	d.list_dir_begin()
	var n := d.get_next()
	while not n.is_empty():
		var sub := abs.path_join(n)
		if d.current_is_dir():
			_rm_tree(sub)
		else:
			DirAccess.remove_absolute(sub)
		n = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(abs)


