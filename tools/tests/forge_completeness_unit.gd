extends Node2D

## 【测试工装 · 不属于引擎】§29.27 S5 铸造完备性闭环（2027-01-01）。
##
## 回答用户最初的问题：「哪怕模块一个都不剩，只用功能圆和锻造间，能不能把
## 所有的模块全部造出来（参数知道的话可以完全一致，多边形看手感近似就算）」。
##
## 做法：对主表 81 块逐块反推一份**锻造配方**（`forge.functions[]`），跑玩家
## 真正会走的 `ForgeRules.build_entry` → `ModuleDefs._build`，再比对解析后的
## 运行时语义（能力类型与参数、材质、端口、核心、性能曲线、弹道标志……）。
## 几何按 §29.18 豁免"完全一致"（这里直接复用多边形以隔离变量），
## 质量/装甲/血量由几何×材质涌现，不强求逐位相等。
##
## 用法：godot --headless --path . res://tools/tests/forge_completeness_unit.tscn

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const ForgeRulesScript = preload("res://game/prefabs/forge_rules.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

## 锻造台不需要手填的字段（§29.18 / §29.12 / 几何近似）：
##   mass/armor/hp 由几何×材质涌现；ballistic 由发射路径打标。
const DERIVED_FIELDS := ["mass", "armor", "hp"]

var _pass := 0
var _fail := 0


func _ok(ok: bool, msg: String) -> void:
	if ok:
		_pass += 1
	else:
		_fail += 1
		print("FAIL  ", msg)


func _ready() -> void:
	print("==== 铸造完备性验收（29.27 S5）====")
	var ids: Array = ModuleDefsScript.ids()
	var gaps: Array = []
	var bad: Array = []
	for id in ids:
		var key := String(id)
		var ref = ModuleDefsScript.get_module(StringName(key))
		if ref == null:
			bad.append(key + " 解析失败")
			continue
		var recipe := _recipe_of(ref)
		var entry: Dictionary = ForgeRulesScript.build_entry(
			"重建_" + key.get_slice(":", 1), ref.polygon, ref.material,
			_ports_of(ref), recipe, &"", ref.is_core)
		# 真实落盘链：JSON.stringify → parse_string → ModuleDefs._build，
		# 覆盖 Vector2/Array[StringName]/枚举 等所有序列化往返后的还原。
		var roundtrip = JSON.parse_string(JSON.stringify(entry))
		var rebuilt = ModuleDefsScript._build(ModuleDefsScript.flatten(roundtrip), key)
		if rebuilt == null:
			bad.append(key + " 重建失败")
			continue
		var diff := _compare(ref, rebuilt)
		if not diff.is_empty():
			gaps.append(key + "：" + ", ".join(PackedStringArray(diff)))
	_ok(bad.is_empty(), "%d 块全部可按锻造配方重建（%s）"
		% [ids.size(), "" if bad.is_empty() else str(bad)])
	_ok(gaps.is_empty(), "%d 块逐块语义等价（%s）"
		% [ids.size(), "" if gaps.is_empty() else "缺口 %d 块：\n  %s"
			% [gaps.size(), "\n  ".join(PackedStringArray(gaps.slice(0, 25)))]])
	# 配方本身必须全部落在锻造 schema 白名单内（不靠绕过校验造出来）
	var rejected: Array = []
	for id in ids:
		var ref = ModuleDefsScript.get_module(StringName(id))
		var recipe := _recipe_of(ref)
		for f in recipe:
			var t := StringName(String(f.get("type", "")))
			var clean := ForgeRulesScript.sanitize_params(t, f.get("params", {}))
			var sent = f.get("params", {})
			for k in sent:
				if not clean.has(k) and k != "type":
					rejected.append("%s/%s.%s" % [String(id), String(t), String(k)])
	_ok(rejected.is_empty(), "配方参数 100%% 通过锻造白名单%s"
		% ("" if rejected.is_empty() else "；被拒：" + str(rejected.slice(0, 20))))
	print("通过 %d / 失败 %d" % [_pass, _fail])
	get_tree().quit()


## 从解析后的权威 ModuleDef 反推锻造配方（功能圆 + 参数）。
## 只输出与出厂默认不同的能力/参数，避免给每件裸模块塞满空能力。
func _recipe_of(d) -> Array:
	var out: Array = []
	for ab in d.abilities:
		var t := ModuleDefsScript._ability_type(ab)
		if String(t).is_empty():
			continue
		var params := {}
		var vals: Dictionary = ab.param_values()
		var defaults: Dictionary = ab.param_defaults()
		for k in vals:
			if _same(vals[k], defaults.get(k)):
				continue
			var v = vals[k]
			# 推进器规格是 ThrusterSpec 对象数组，落盘形态 = 字段字典数组
			if String(k) == "specs" and v is Array:
				v = _specs_to_dicts(v)
			params[String(k)] = v
		# 翻译键（模块引用不在 param_meta 白名单里，走锻造 Translation 通道）
		if "bullet_def" in ab and ab.bullet_def != null:
			params["bullet"] = String(ab.bullet_def.id)
		if "launched_def" in ab and ab.launched_def != null:
			params["launched_def"] = String(ab.launched_def.id)
		# 代理字段在能力对象上，上面已覆盖；但 unique/累加能力用聚合值校验
		out.append({"type": String(t), "kind": "ability", "at": Vector2.ZERO,
			"params": params})
	return out


func _specs_to_dicts(arr: Array) -> Array:
	var out: Array = []
	for s in arr:
		out.append({
			"offset": [s.offset.x, s.offset.y],
			"direction": [s.direction.x, s.direction.y],
			"max_force": s.max_force,
			"side": "right" if s.side == Types.Side.RIGHT else "left",
			"reverse": s.reverse,
			"channel": String(s.channel),
			"gimbal_deg": s.gimbal_deg,
			"scope": "assembly" if s.scope == Types.Scope.ASSEMBLY else "local",
		})
	return out


func _ports_of(d) -> Array:
	var out: Array = []
	for p in d.ports:
		out.append({"id": String(p.id), "angle": p.angle})
	return out


func _same(a, b) -> bool:
	if typeof(a) != typeof(b):
		if a is float and b is int:
			return absf(a - float(b)) < 0.0001
		return false
	if a is float or a is int:
		return absf(float(a) - float(b)) < 0.0001
	if a is Array and b is Array:
		if a.size() != b.size():
			return false
		for i in a.size():
			if not _same(a[i], b[i]):
				return false
		return true
	if a is Dictionary and b is Dictionary:
		if a.size() != b.size():
			return false
		for k in a:
			if not b.has(k) or not _same(a[k], b[k]):
				return false
		return true
	return a == b


## 逐项比对运行时语义；返回差异描述数组（空 = 等价）。
func _compare(a, b) -> Array:
	var diff: Array = []
	if a.material != b.material:
		diff.append("材质")
	if a.is_core != b.is_core:
		diff.append("核心标记")
	# ballistic 豁免（§29.12：发射打标，锻造产物一律普通载具）
	if a.air_plane != b.air_plane:
		diff.append("空中平面")
	if a.performance_scaling != b.performance_scaling:
		diff.append("性能随损开关")
	if not _same(a.performance_curve, b.performance_curve):
		diff.append("性能随损曲线")
	if a.emp_immune != b.emp_immune:
		diff.append("EMP免疫")
	if a.no_collision != b.no_collision:
		diff.append("无碰撞")
	if a.input_ports.size() != b.input_ports.size():
		diff.append("端口数 %d→%d" % [a.input_ports.size(), b.input_ports.size()])
	else:
		for i in a.input_ports.size():
			if a.input_ports[i].id != b.input_ports[i].id:
				diff.append("端口 id")
				break
	# 能力：按类型分组比对参数快照（允许多条独立型，按顺序 multiset 比对）
	var ga := _group(a)
	var gb := _group(b)
	if ga.keys() != gb.keys():
		diff.append("能力集合 %s→%s" % [str(ga.keys()), str(gb.keys())])
	else:
		for t in ga:
			var la: Array = ga[t]
			var lb: Array = gb[t]
			if la.size() != lb.size():
				diff.append("%s 实例数 %d→%d" % [String(t), la.size(), lb.size()])
				continue
			for i in la.size():
				if not _same(la[i], lb[i]):
					diff.append("%s 参数不等" % String(t))
					break
	# 几何近似：面积/质心应大致相当（同多边形直接复用，允许零误差）
	if absf(absf(ForgeRulesScript.signed_area(a.polygon))
			- absf(ForgeRulesScript.signed_area(b.polygon))) > 1.0:
		diff.append("面积")
	return diff


## 按能力类型分组，每组参数是 {param_values + 翻译键} 的快照列表。
func _group(d) -> Dictionary:
	var out := {}
	for ab in d.abilities:
		var t := ModuleDefsScript._ability_type(ab)
		var snap: Dictionary = ab.param_values()
		if "specs" in snap and snap["specs"] is Array:
			snap["specs"] = _specs_to_dicts(snap["specs"])
		if "bullet_def" in ab and ab.bullet_def != null:
			snap["bullet"] = String(ab.bullet_def.id)
		if "launched_def" in ab and ab.launched_def != null:
			snap["launched_def"] = String(ab.launched_def.id)
		if not out.has(t):
			out[t] = []
		out[t].append(snap)
	return out
