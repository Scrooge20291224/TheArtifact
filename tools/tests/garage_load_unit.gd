extends Node2D

## 【测试工装 · 不属于引擎】装配台加载已导出 JSON + 同名覆盖（2026-12-26）。
##
## 走 garage.gd 的真实入口 `_export_json` / `_import_json` 与 BuildFile 落盘路径，
## 验：① 导出→清空→加载，模块 id / 位姿 / 镜像 / fixed 逐块还原；
##     ② 同名再导出 = 覆盖，回读拿到的是新版本；
##     ③ 不存在 / 非法 JSON 报错且不动当前构图。
## 用临时名字，测完删掉，不污染 data/builds/。
##
## 用法：godot --headless --path . res://tools/tests/garage_load_unit.tscn

const GarageScene = preload("res://game/scenes/garage.tscn")
const BuildFile = preload("res://game/prefabs/build_file.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ContentResolver = preload("res://game/framework/content_resolver.gd")

const TEST_NAME := "__garage_load_test__"

var _pass := 0
var _fail := 0
var _garage = null


func _ready() -> void:
	_garage = GarageScene.instantiate()
	add_child(_garage)
	await get_tree().process_frame

	_check(_garage._plan.items.size() == 1, "装配台开局只有固定基准车体")
	_check(_garage._saved_opt != null, "已导出配置下拉已建")
	var wl = ModuleDefs.get_module(&"core:wl1_link")
	var aim = ModuleDefs.get_module(&"core:s1_aim")
	_check(wl != null and aim != null, "托盘模块定义可用")
	if wl == null or aim == null:
		return _finish()

	# 摆两台件（不靠鼠标吸附，直接给最终位姿，便于逐块比对）
	_garage._plan.add(wl, Transform2D(0.0, Vector2(60.0, 0.0)))
	_garage._plan.add(aim, Transform2D(deg_to_rad(15.0), Vector2(0.0, -40.0)))
	var before := _snapshot()

	# ① 导出 → 清空 → 加载
	_check(_garage._export_json(TEST_NAME).is_empty(), "导出成功")
	_check(BuildFile.exists(TEST_NAME), "落盘文件存在")
	_check(BuildFile.check(TEST_NAME).is_empty(), "BuildFile.check 通过")
	_garage._plan.items = []
	_check(_garage._import_json(TEST_NAME).is_empty(), "加载成功")
	_check(_snapshot() == before, "加载后逐块还原（id / 位姿 / 镜像 / fixed）")

	# ①b 镜像件往返（mirror 轴落盘与回读）
	var mwl = ModuleDefs.get_module(&"core:wl1_link", {}, -1, &"y")
	if mwl != null and String(mwl.mirror_axis) == "y":
		_garage._plan.add(mwl, Transform2D(0.0, Vector2(-60.0, 30.0)))
		var mbefore := _snapshot()
		_check(_garage._export_json(TEST_NAME).is_empty(), "镜像件导出成功")
		_garage._plan.items = []
		_check(_garage._import_json(TEST_NAME).is_empty(), "镜像件加载成功")
		_check(_snapshot() == mbefore, "镜像轴随 JSON 往返一致")

	# ② 同名覆盖：拆掉一块后用同名再导出，回读应是覆盖后的版本
	_garage._plan.remove_at(2)
	var after := _snapshot()
	_check(_garage._export_json(TEST_NAME).is_empty(), "同名再导出成功（覆盖）")
	_check(BuildFile.check(TEST_NAME).is_empty(), "覆盖后文件仍合法")
	_garage._plan.items = []
	_check(_garage._import_json(TEST_NAME).is_empty(), "覆盖后重新加载成功")
	_check(_snapshot() == after, "加载拿到的是覆盖后的新版本（%d 块）" % after.size())

	# ②b UI 按钮与已导出下拉回调路径
	_garage._name_edit.text = TEST_NAME
	_garage._on_import()
	_check(_garage._export_label.text.begins_with("已加载"), "加载按钮回调走通")
	_garage._on_export()
	_check(_garage._export_label.text.contains("同名覆盖"), "导出按钮提示同名覆盖")
	var found := -1
	for i in _garage._saved_opt.item_count:
		if _garage._saved_opt.get_item_text(i) == TEST_NAME:
			found = i
	_check(found > 0, "已导出下拉含测试配置")
	_garage._on_saved_selected(found)
	_check(_garage._export_label.text.begins_with("已加载"), "下拉点选加载走通")

	# ③ 失败路径不动当前构图
	var keep := _snapshot()
	_check(not _garage._import_json("__no_such_build__").is_empty(), "不存在的名字报错")
	_check(_snapshot() == keep, "加载失败不改当前构图")
	var abs := BuildFile.abs_path(TEST_NAME)
	var f := FileAccess.open(abs, FileAccess.WRITE)
	f.store_string("{ bad json")
	f.close()
	_check(not _garage._import_json(TEST_NAME).is_empty(), "非法 JSON 报错")
	_check(_snapshot() == keep, "非法 JSON 不改当前构图")

	DirAccess.remove_absolute(abs)
	_check(not BuildFile.exists(TEST_NAME), "测试产物已清理")
	_finish()


## 构图指纹：每块 [id, x, y, rot_deg, mirror, fixed]
func _snapshot() -> Array:
	var out := []
	for it in _garage._plan.items:
		var xf: Transform2D = it.xform
		out.append([String(it.def.id), snappedf(xf.origin.x, 0.01),
			snappedf(xf.origin.y, 0.01), snappedf(rad_to_deg(xf.get_rotation()), 0.01),
			String(it.def.mirror_axis), bool(it.get("fixed", false))])
	return out


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[garage_load] PASS  ", what)
	else:
		_fail += 1
		print("[garage_load] FAIL  ", what)


func _finish() -> void:
	print("[garage_load] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)
