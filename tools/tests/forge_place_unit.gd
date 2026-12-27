extends Node2D

## 【测试工装 · 不属于引擎】锻造间功能圆「鼠标摆放状态」+ 轴对称件功能可非对称。
## 点功能按钮只进入摆放态，不落正中；预览可落位/不可落位由鼠标位置决定；
## 左键落位、右键/Esc 取消；功能圆只判可容纳性，轴对称多边形内也不必成对镜像。

const ForgeSymmetry = preload("res://game/prefabs/forge_symmetry.gd")

var _pass := 0
var _fail := 0


func _ready() -> void:
	var forge: Control = load("res://game/scenes/forge.tscn").instantiate()
	add_child(forge)
	forge._sym_axis = &"x"
	var half := PackedVector2Array([Vector2(-30, 0), Vector2(-20, -40),
		Vector2(20, -40), Vector2(30, 0)])
	var full := ForgeSymmetry.half_to_polygon(half, &"x")
	forge._half = half
	forge._points = full
	forge._closed = true
	_t(forge._preview_fits(&"thruster", Vector2(0, -25)),
		"对称件：半边内的圆放得下")
	_t(forge._preview_fits(&"turret", Vector2(0, 5)),
		"对称件：功能圆可跨到另一侧，不再要求镜像圆不重叠")
	_t(not forge._preview_fits(&"turret", Vector2(100, -5)),
		"形状外预览判放不下")

	forge._add_function(&"thruster")
	_t(not forge._placing.is_empty() and String(forge._placing.get("type", "")) == "thruster",
		"点功能按钮只进入摆放态")
	_t(forge._functions.is_empty(), "点功能按钮不直接落正中、不新增圆")

	forge._commit_placement(forge._to_screen(Vector2(-10, -25)))
	_t(forge._placing.is_empty() and forge._functions.size() == 1,
		"左键落位：只放 1 个圆，不自动镜像")
	_t(forge._functions[0]["at"] == Vector2(-10, -25),
		"落位在鼠标指定处")

	# 非对称分布：第二个圆放另一侧，功能圆分布不对称也合法
	forge._add_function(&"weapon")
	forge._commit_placement(forge._to_screen(Vector2(8, 15)))
	_t(forge._functions.size() == 2 and forge._functions[1]["at"] == Vector2(8, 15),
		"对称多边形内功能圆可非对称分布")
	_t(forge._bad_function() == -1, "非对称分布的功能圆全部合规")

	forge._add_function(&"weapon")
	_t(not forge._placing.is_empty(), "再次点功能进入摆放态")
	forge._cancel_placement()
	_t(forge._placing.is_empty() and forge._functions.size() == 2,
		"取消摆放：不新增圆")

	forge._add_function(&"turret")
	forge._commit_placement(forge._to_screen(Vector2(100, -5)))
	_t(not forge._placing.is_empty() and forge._functions.size() == 2,
		"红色位置落位被拒：仍留在摆放态，可继续挪鼠标")

	print("[test] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _t(cond: bool, name: String) -> void:
	if cond:
		_pass += 1
		print("  [PASS] " + name)
	else:
		_fail += 1
		print("  [FAIL] " + name)
