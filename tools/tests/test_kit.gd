extends Node2D

## 【测试工装 · 不属于引擎】所有 *_unit / 探针共用的基座。
##
## 合并自 30+ 份测试里逐份复制的 _check / _finish / _read / _restore /
## _spawn / _place：统一打印前缀与退出码口径，测试文件只写自己的用例。
## 子类在 _ready 开头设 `_tag`，直接调用 `_check` / `_finish` 即可。

const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

var _pass := 0
var _fail := 0
var _tag := "test"


func _check(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[%s] PASS  %s" % [_tag, what])
	else:
		_fail += 1
		print("[%s] FAIL  %s" % [_tag, what])


func _finish() -> void:
	print("[%s] 通过 %d · 失败 %d" % [_tag, _pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


static func read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_as_text()
	f.close()
	return s


static func restore_text(path: String, text: String) -> void:
	if text.is_empty():
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("[test_kit] 写不回 %s" % path)
		return
	f.store_string(text)
	f.close()


## EW / 信号类测试通用的散开摆车：bank 模块沿 +x 排，普通模块沿 -y 排，
## 避免右键选模块时互相遮挡；返回已挂进 sim.assemblies 的 AssemblyBody。
func spawn_ew(arena, defs: Array):
	var specs: Array = [{"def": defs[0], "xform": Transform2D.IDENTITY}]
	var y := -34.0
	var bank_n := 0
	for i in range(1, defs.size()):
		var at := Vector2(60.0, 44.0 * bank_n) \
			if ModuleAbility.param_value(defs[i], "bank_size") > 0 else Vector2(0.0, y)
		if ModuleAbility.param_value(defs[i], "bank_size") <= 0:
			y -= 40.0
		else:
			bank_n += 1
		specs.append({"def": defs[i], "xform": Transform2D(0.0, at)})
	var asm = arena.sim.bake.spawn_component(specs)
	if asm == null:
		return null
	if not arena.sim.assemblies.has(asm):
		arena.sim.assemblies.append(asm)
	return asm


func place_ew(asm, pos: Vector2) -> void:
	if asm == null:
		return
	asm.position = pos
	asm.rotation = 0.0


## 工装摆位是散开的，手动补星形物理邻接 links（核心直连其余模块）。
func link_star(arena, bodies: Array) -> void:
	for b in bodies:
		for i in range(1, b.modules.size()):
			arena.sim.bake.link(b.modules[0], b.modules[i])


## 测试场显式指认控制核心并冻结（TEST_FAKE_CONTROLLER=false，无核自动指认被禁）。
func freeze_with_core(bodies: Array) -> void:
	for b in bodies:
		b.freeze = true
		b.controller_module = b.modules[0]
		b.refresh_links()
