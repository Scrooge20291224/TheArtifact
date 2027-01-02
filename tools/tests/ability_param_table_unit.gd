extends Node2D

## 【测试工装 · 不属于引擎】§29.27 S1 能力参数表（param table）验收（2027-01-01）。
##
## 方略：能力是对象，对象带参数表（白名单）——参数有默认值（成员初始值唯一事实
## 来源）、能在锻造间自定义。本探针验收机制本身：
##   1) 注册表：ABILITY_TYPES 与 _new_ability 一一对应，每个类都能出参数表；
##   2) 主表全覆盖：modules.json 每个 ability 字典的每个键都在已声明的参数表里
##      （翻译键 bullet/launched_def/faction 除外——它们映射到声明过的成员）；
##   3) 表质量：value==default、label 非空、默认值落在 [min,max] 内；
##   4) 校验：范围内写入生效、超范围钳到边界、表外键不改成员、类型转换沿用；
##   5) 继承：Howitzer/Fulton 的 param_meta 合并 Weapon 表再加自己的参数。
##
## 用法：godot --headless --path . res://tools/tests/ability_param_table_unit.tscn

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

## 翻译键：JSON 里叫这个名，落到声明过的成员上（不直接进白名单）。
const TRANSLATE_KEYS := ["type", "bullet", "bullet_def", "payload", "launched_def", "faction"]
const RETIRED_KEYS := ["bullet_aa", "bullet_direct", "bullet_air"]

var _pass := 0
var _fail := 0


func _ok(ok: bool, msg: String) -> void:
	if ok:
		_pass += 1
		print("PASS  ", msg)
	else:
		_fail += 1
		print("FAIL  ", msg)


func _ready() -> void:
	print("==== 能力参数表验收（29.27 S1）====")

	# ---- 1) 注册表：全量类型可实例化、可出表 ----
	var bad_types: Array = []
	var empty_schema: Array = []
	for t in ModuleDefsScript.ABILITY_TYPES:
		var ab = ModuleDefsScript._new_ability(t, true)
		if ab == null:
			bad_types.append(String(t))
			continue
		var sc: Dictionary = ModuleDefsScript.ability_param_schema(t)
		if sc.is_empty():
			empty_schema.append(String(t))
	_ok(bad_types.is_empty(),
		"ABILITY_TYPES 全部可实例化（%d 类）%s" % [ModuleDefsScript.ABILITY_TYPES.size(),
		"" if bad_types.is_empty() else "；坏：" + str(bad_types)])
	# 允许无参数类（Handbrake/Capture/CommandPoint/PoseReport）
	var allowed_empty := [&"handbrake", &"capture", &"command_point", &"pose_report"]
	var unexpected: Array = []
	for t in empty_schema:
		if not (StringName(t) in allowed_empty):
			unexpected.append(t)
	_ok(unexpected.is_empty(), "除四个纯开关类外都有参数表%s"
		% ("" if unexpected.is_empty() else "；缺：" + str(unexpected)))

	# ---- 2) 主表全覆盖：abilities 字典键 ⊆ 参数表（翻译键除外）----
	var uncovered: Array = []
	var wired := 0
	for id in ModuleDefsScript.ids():
		var e: Dictionary = ModuleDefsScript.raw_entry(StringName(String(id)))
		var alist = e.get("abilities", [])
		if not (alist is Array):
			continue
		for raw in alist:
			if not (raw is Dictionary):
				continue
			var t := StringName(String(raw.get("type", "")))
			var sc: Dictionary = ModuleDefsScript.ability_param_schema(t)
			wired += 1
			for k in raw:
				var key := String(k)
				if key in TRANSLATE_KEYS or key in RETIRED_KEYS:
					continue
				if not sc.has(key):
					uncovered.append("%s/%s.%s" % [String(id), String(t), key])
	_ok(uncovered.is_empty(),
		"主表 %d 条能力字典的键全部落在参数表内%s" % [wired,
		"" if uncovered.is_empty() else "；缺口：" + str(uncovered)])

	# ---- 3) 表质量：value==default、label 非空、默认值在范围内 ----
	var bad_rows: Array = []
	for t in ModuleDefsScript.ABILITY_TYPES:
		var sc: Dictionary = ModuleDefsScript.ability_param_schema(t)
		for k in sc:
			var row: Dictionary = sc[k]
			if String(row.get("label", "")).is_empty():
				bad_rows.append("%s.%s 缺 label" % [String(t), k])
			if row.has("default") and row.has("value") and row["default"] != row["value"]:
				bad_rows.append("%s.%s value≠default" % [String(t), k])
			var dv = row.get("default")
			if (dv is int or dv is float) and row.has("min") and float(dv) < float(row["min"]):
				bad_rows.append("%s.%s 默认值 %s < min %s" % [String(t), k, str(dv), str(row["min"])])
			if (dv is int or dv is float) and row.has("max") and float(dv) > float(row["max"]):
				bad_rows.append("%s.%s 默认值 %s > max %s" % [String(t), k, str(dv), str(row["max"])])
	_ok(bad_rows.is_empty(), "参数表行质量（label/默认值/范围）%s"
		% ("" if bad_rows.is_empty() else "；问题：" + str(bad_rows)))

	# ---- 4) 校验：范围内写入生效、超范围钳制、表外键不改 ----
	var wa = AbilitiesScript.Weapon.new()
	ModuleDefsScript._apply_ability_params(wa, {"type": "weapon", "cooldown": 0.33})
	_ok(absf(wa.cooldown - 0.33) < 0.0001, "范围内写入生效（cooldown=0.33）")
	ModuleDefsScript._apply_ability_params(wa, {"type": "weapon", "cooldown": -5.0})
	_ok(absf(wa.cooldown - 0.02) < 0.0001, "超下限钳到 min（cooldown -5 → 0.02，实得 %.3f）" % wa.cooldown)
	ModuleDefsScript._apply_ability_params(wa, {"type": "weapon", "cooldown": 9999.0})
	_ok(absf(wa.cooldown - 10.0) < 0.0001, "超上限钳到 max（cooldown 9999 → 10.0，实得 %.3f）" % wa.cooldown)
	var before: float = wa.cooldown
	ModuleDefsScript._apply_ability_params(wa, {"type": "weapon", "no_such_param": 123})
	_ok(absf(wa.cooldown - before) < 0.0001 and not ("no_such_param" in wa),
		"表外键不改成员（no_such_param 被忽略）")
	# 端口名不是参数：不在表里，写入被忽略
	var p0: StringName = wa.muzzle_port
	ModuleDefsScript._apply_ability_params(wa, {"type": "weapon", "muzzle_port": "hacked"})
	_ok(wa.muzzle_port == p0, "接线口名不进白名单（muzzle_port 写入被忽略 = %s）" % String(wa.muzzle_port))
	# 类型转换沿用 _coerce（int 字段给 float）
	ModuleDefsScript._apply_ability_params(wa, {"type": "weapon", "pellets": 7})
	_ok(wa.pellets == 7 and typeof(wa.pellets) == TYPE_INT, "类型化参数写入（pellets=7 且为 int）")
	# 布尔/数组参数
	ModuleDefsScript._apply_ability_params(wa, {"type": "weapon", "beam": true})
	_ok(wa.beam == true, "布尔参数写入（beam=true）")

	# 参数快照：param_values 只含白名单成员且反映当前值
	var pv: Dictionary = wa.param_values()
	_ok(pv.has("cooldown") and absf(float(pv["cooldown"]) - wa.cooldown) < 0.0001
		and not pv.has("muzzle_port"),
		"param_values 只含白名单成员并反映当前值")
	var wd: Dictionary = AbilitiesScript.Weapon.new().param_defaults()
	_ok(absf(float(wd["cooldown"]) - 0.14) < 0.0001, "param_defaults 来自成员初始值（cooldown 0.14）")

	# ---- 5) 继承：子类合父类表 ----
	var how_sc: Dictionary = ModuleDefsScript.ability_param_schema(&"howitzer")
	_ok(how_sc.has("gravity") and how_sc.has("cooldown") and how_sc.has("bullet_speed"),
		"howitzer 参数表 = Weapon 全表 + gravity（%d 项）" % how_sc.size())
	var ful_sc: Dictionary = ModuleDefsScript.ability_param_schema(&"fulton")
	_ok(ful_sc.has("window") and ful_sc.has("leash_px") and ful_sc.has("cooldown"),
		"fulton 参数表 = Weapon 全表 + window/leash_px（%d 项）" % ful_sc.size())
	var hz = AbilitiesScript.Howitzer.new()
	ModuleDefsScript._apply_ability_params(hz, {"type": "howitzer", "gravity": 500.0, "cooldown": 1.5})
	_ok(absf(hz.gravity - 500.0) < 0.001 and absf(hz.cooldown - 1.5) < 0.001,
		"子类实例按合并表写入（gravity=500, cooldown=1.5）")

	# ---- 6) 面板契约：schema 行带默认与范围 ----
	var wsc: Dictionary = ModuleDefsScript.ability_param_schema(&"weapon")
	var cd: Dictionary = wsc.get("cooldown", {})
	_ok(absf(float(cd.get("default", -1.0)) - 0.14) < 0.0001
		and absf(float(cd.get("min", 0.0)) - 0.02) < 0.0001
		and String(cd.get("label", "")) == "冷却"
		and int(cd.get("type", -1)) == TYPE_FLOAT,
		"schema 行含 default/min/label/type（锻造面板自动生成 UI 的契约）")
	var tsc: Dictionary = ModuleDefsScript.ability_param_schema(&"fuel")
	_ok(tsc.has("fuel_liters") and absf(float(tsc["fuel_liters"].get("default", 0.0))) < 0.0001
		and String(tsc["fuel_liters"].get("unit", "")) == "L",
		"fuel 参数表含 fuel_liters（默认 0、单位 L——容量定案，续航是导出量）")

	print("[ability_param_table] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
