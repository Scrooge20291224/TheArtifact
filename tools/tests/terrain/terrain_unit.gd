extends Node2D

## 【测试工装 · 不属于引擎】地形高度单测（DESIGN「地形高度 · 三块」）。
## 每个场景 = 一份 cases/*.json，读表逐条断言，抄表不抄帧。
## 推进协议：写 JSON → 跑红 → 实现纯函数转绿 → 全量回归 → 下一个场景。
##
## 用法：godot --headless --path . res://tools/tests/terrain/terrain_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

## 用 preload 而非全局类名：新文件首次 headless 运行时还不在 class cache 里。
const TerrainRules = preload("res://engine/sim/rules/terrain_rules.gd")
const CASES_DIR := "res://tools/tests/terrain/cases/"
## 高度断言容差：dot 连乘有 1e-6 级浮点累积（如 0.6/0.8 不精确），1e-4 远小于任何有意义的高差
const EPS := 1e-4

var _pass := 0
var _fail := 0


func _ready() -> void:
	print("[terrain] 地形高度单测 · 工程目录 %s" % ProjectSettings.globalize_path("res://"))
	_scene_a1()
	_scene_a2()
	_scene_a3()
	print("[terrain] 通过 %d · 失败 %d" % [_pass, _fail])
	await get_tree().process_frame
	get_tree().quit(_fail)


func _read_cases(id: String) -> Dictionary:
	var path := CASES_DIR + id + ".json"
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_ok(false, "打不开场景表 %s（错误码 %d）" % [path, FileAccess.get_open_error()])
		return {}
	var doc = JSON.parse_string(f.get_as_text())
	f.close()
	if not (doc is Dictionary):
		_ok(false, "场景表 %s 不是合法 JSON 对象" % path)
		return {}
	return doc


## 批A·场景1：平地恒返回 0
func _scene_a1() -> void:
	var doc := _read_cases("a1_flat")
	if doc.is_empty():
		return
	var stack := NatureStack.new()
	var plain := NatureStack.Layer.new()
	plain.id = &"plain"
	plain.priority = 0
	stack.add_layer(plain)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


## 从场景表里的 nature.layers 造 NatureStack（A2 起通用；A1 用不到自然退化）。
## 高度字段：float/int = 常数；Dictionary = 斜坡描述，原样交给 height_at 解析。
func _build_stack(doc: Dictionary) -> NatureStack:
	var stack := NatureStack.new()
	var layers: Array = doc.get("nature", {}).get("layers", [])
	for lc in layers:
		if not (lc is Dictionary):
			continue
		var layer := NatureStack.Layer.new()
		layer.id = StringName(String(lc.get("id", "")))
		layer.priority = int(lc.get("priority", 0))
		if lc.has("height"):
			layer.height = lc.get("height")
		stack.add_layer(layer)
	return stack


## 批A·场景2：斜坡线性插值 t=clamp(dot(p−a,dir)/L,0,1)，高度 t·H
func _scene_a2() -> void:
	var doc := _read_cases("a2_ramp")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


## 批A·场景3：超出两端 clamp + 侧面最近投影
## 注意：clamp 与 dot 垂足投影是 A2 闭式解 clampf(dot(...)/L,0,1) 的固有部分，
## 本场景把它们固化为断言（防回归），预期天然全绿，无红→绿过程。
func _scene_a3() -> void:
	var doc := _read_cases("a3_ramp_clamp")
	if doc.is_empty():
		return
	var stack := _build_stack(doc)
	for c in doc.get("cases", []):
		if not (c is Dictionary):
			continue
		var arr: Array = c.get("p", [])
		if arr.size() < 2:
			continue
		var p := Vector2(float(arr[0]), float(arr[1]))
		var expect := float(c.get("expect", 0.0))
		var got := TerrainRules.height_at(stack, p)
		_ok(absf(got - expect) < EPS,
			"%s @(%s,%s) → %s（期望 %s）"
				% [String(c.get("name", "?")), str(p.x), str(p.y), str(got), str(expect)])


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[terrain] PASS  %s" % what)
	else:
		_fail += 1
		print("[terrain] FAIL  %s" % what)
