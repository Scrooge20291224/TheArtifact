extends Node2D

## 【测试工装 · 不属于引擎】锻造间核心零件开关（2026-12-30 用户需求）。
##
## 链路：forge.gd 的「核心零件」CheckButton → ForgeRules.build_entry(is_core=true)
## → 条目带 "is_core": true → ModuleDefs 字段化解析（键名即字段名）
## → ModuleDef.is_core == true → 下游（create_vehicle 从核心起步 /
## 账本 core 标记 / 装配间每侧至少一核）零改动直通。
##
## 本测试不建文件、不进 ModuleDefs 注册表：直接喂 _build 验解析，
## 外加一条 JSON 往返（落盘字符串化 → 回读）确认布尔位不丢。
##
## 用法：godot --headless --path . res://tools/tests/forge_core_unit.tscn

const ForgeRules = preload("res://game/prefabs/forge_rules.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

var _pass := 0
var _fail := 0


func _t(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("  [PASS] " + msg)
	else:
		_fail += 1
		print("  [FAIL] " + msg)


func _ready() -> void:
	var poly := PackedVector2Array([Vector2(-30, -20), Vector2(30, -20),
		Vector2(30, 20), Vector2(-30, 20)])
	var ports: Array = [{"id": "p0", "angle": 0.0}]

	# ---- 1) 缺省：不带核心，条目保持干净（不写 is_core 键）----
	var plain: Dictionary = ForgeRules.build_entry(
		"普通件", poly, &"steel", ports, [{"type": &"chassis", "at": Vector2.ZERO}])
	_t(not plain.has("is_core"), "缺省产物不写 is_core 键（条目干净）")

	# ---- 2) 开关打开：条目带 is_core: true ----
	var core: Dictionary = ForgeRules.build_entry(
		"核心件", poly, &"steel", ports, [{"type": &"chassis", "at": Vector2.ZERO}],
		&"", true)
	_t(bool(core.get("is_core", false)) == true, "勾选后产物条目带 is_core: true")

	# ---- 3) JSON 往返：落盘字符串化 → 回读，布尔位不丢 ----
	var j := JSON.new()
	var jerr := j.parse(JSON.stringify(core, "\t"))
	var roundtrip: Dictionary = j.data if jerr == OK else {}
	_t(roundtrip is Dictionary and bool(roundtrip.get("is_core", false)) == true,
		"JSON 往返后 is_core 仍为 true")

	# ---- 4) 解析：与内置件同一条路径（flatten 摊平三段 → _build 字段化）----
	# 真实加载走 _ensure → flatten → _build；这里照抄同一条链。
	var d = ModuleDefs._build(ModuleDefs.flatten(roundtrip), "test:forged_core")
	_t(d != null, "ModuleDefs 能从锻造条目造出 ModuleDef")
	if d != null:
		_t(d.is_core == true, "解析后 def.is_core == true（下游判据直通）")
		_t(d.polygon.size() == 4, "形状字段不受影响（draw.polygon 摊平后 4 顶点完好）")

	# ---- 5) 对照：缺省条目解析出来不是核心 ----
	var d2 = ModuleDefs._build(ModuleDefs.flatten(plain), "test:forged_plain")
	if d2 != null:
		_t(d2.is_core == false, "缺省产物解析后 def.is_core == false")

	print("[forge_core] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
