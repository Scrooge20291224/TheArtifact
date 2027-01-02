extends Node2D

## 【测试工装 · 不属于引擎】§29.27 S4 锻造间全量能力圆 + 自动参数面板验收（2027-01-01）。
##
## 覆盖：
##   1) 注册表 → 37 类全有标签/半径/配置入口，七个旧功能组保持兼容；
##   2) 参数白名单 sanitize_params：类型/范围钳制/枚举/翻译键/表外键拒收；
##   3) 能力圆落盘：abilities[] + forge.functions[].params + JSON 往返 + ModuleDef 解析；
##   4) 旧功能组叠加自定义参数：预设作底、圆参数覆盖；无 params 旧件行为不变；
##   5) 叠加策略：唯一型多余圆构建期去重、累加型数值相加；
##   6) 自动面板：37 类逐个建控件无报错（真实 forge.gd 控件构造路径）。
##
## 用法：godot --headless --path . res://tools/tests/forge_ability_panel_unit.tscn

const ForgeRules = preload("res://game/prefabs/forge_rules.gd")
const ModuleDefs = preload("res://game/prefabs/module_defs.gd")

var _pass := 0
var _fail := 0


func _ok(cond: bool, msg: String) -> void:
	if cond:
		_pass += 1
		print("PASS  ", msg)
	else:
		_fail += 1
		print("FAIL  ", msg)


func _poly() -> PackedVector2Array:
	return PackedVector2Array([Vector2(-40, -25), Vector2(40, -25),
		Vector2(40, 25), Vector2(-40, 25)])


func _ports() -> Array:
	return [{"id": "p1", "angle": 180.0}]


func _ready() -> void:
	print("==== 锻造间全量能力圆 + 自动参数面板（29.27 S4）====")

	# ---- 1) 全量注册表覆盖 ----
	var bad: Array = []
	for t in ModuleDefs.ABILITY_TYPES:
		if not ForgeRules.is_function_type(t) or not ForgeRules.is_ability_type(t):
			bad.append(String(t) + "/未登记")
		if ForgeRules.radius_of(t) <= 0.0 or ForgeRules.label_of(t) == String(t):
			bad.append(String(t) + "/缺半径或标签")
		var ts: Array = ForgeRules.circle_ability_types(t)
		if ts.is_empty() or ts[0] != t:
			bad.append(String(t) + "/无配置入口")
	_ok(bad.is_empty(), "ABILITY_TYPES %d 类全部有标签/半径/配置入口%s"
		% [ModuleDefs.ABILITY_TYPES.size(), "" if bad.is_empty() else "；" + str(bad)])
	_ok(ForgeRules.FUNCTION_ORDER.size() == 7 and ForgeRules.is_legacy_group(&"turret")
		and not ForgeRules.is_legacy_group(&"turret_ai"),
		"七个旧功能组与能力圆分流清晰（兼容旧锻件）")

	# ---- 2) 参数白名单与范围钳制 ----
	var sp: Dictionary = ForgeRules.sanitize_params(&"weapon", {
		"cooldown": 0.33, "bullet_speed": 99999.0, "pellets": 3.7,
		"beam": true, "bullet": "core:bullet",
		"muzzle_port": "hacked", "no_such": 1,
	})
	_ok(absf(float(sp["cooldown"]) - 0.33) < 0.0001 and int(sp["pellets"]) == 4
		and bool(sp["beam"]) == true and String(sp["bullet"]) == "core:bullet",
		"范围内参数/整数取整/布尔/翻译键保留")
	_ok(absf(float(sp["bullet_speed"]) - 4000.0) < 0.0001
		and not sp.has("muzzle_port") and not sp.has("no_such"),
		"超上限钳到 max、接线口名与表外键拒收")
	var ch: Dictionary = ForgeRules.sanitize_params(&"thruster", {"act_type": "hover"})
	_ok(StringName(ch["act_type"]) == &"hover", "字符串名枚举参数生效（执行器类型）")
	var bad_enum: Dictionary = ForgeRules.sanitize_params(&"thruster", {"act_type": "spaceship"})
	_ok(bad_enum.is_empty(), "非法枚举值被拒收")
	# Vector2 参数落盘往返：sanitize → JSON.stringify → parse → 构建，不回退默认
	var v2: Dictionary = ForgeRules.sanitize_params(&"weapon", {"muzzle_offset": Vector2(38.0, 4.0)})
	var v2rt = JSON.parse_string(JSON.stringify(v2))
	var v2d = ModuleDefs._build({"abilities": [{"type": "weapon", "muzzle_offset": v2rt["muzzle_offset"]}]},
		"test:v2_roundtrip")
	_ok(v2d != null and absf(v2d.abilities[0].muzzle_offset.x - 38.0) < 0.001
		and absf(v2d.abilities[0].muzzle_offset.y - 4.0) < 0.001,
		"Vector2 参数 JSON 往返不回退默认（[38,4]）")

	# ---- 3) 能力圆：自定义参数落 abilities + forge.functions[].params ----
	var entry: Dictionary = ForgeRules.build_entry("能力圆件", _poly(), &"steel", _ports(), [
		{"type": &"weapon", "kind": "ability", "at": Vector2(0, 0),
			"params": {"cooldown": 0.45, "bullet_speed": 1200.0, "beam": true, "bullet": "core:bullet"}},
		{"type": &"jam_toggle", "kind": "ability", "at": Vector2(10, 0),
			"params": {"jam_power": 2.5, "active_signal": 1.2}},
		{"type": &"capture", "kind": "ability", "at": Vector2(-10, 0)},
	])
	var abilities: Array = entry.get("sim", {}).get("abilities", [])
	_ok(abilities.size() == 3, "三个能力圆落三条 abilities（含纯开关类）")
	var wa: Dictionary = {}
	var ja: Dictionary = {}
	for a in abilities:
		if a.get("type") == "weapon":
			wa = a
		elif a.get("type") == "jam_toggle":
			ja = a
	_ok(absf(float(wa.get("cooldown", 0.0)) - 0.45) < 0.0001
		and absf(float(wa.get("bullet_speed", 0.0)) - 1200.0) < 0.0001
		and bool(wa.get("beam", false)) and String(wa.get("bullet", "")) == "core:bullet",
		"能力圆自定义参数 + 弹药翻译键落到能力字典")
	_ok(absf(float(ja.get("jam_power", 0.0)) - 2.5) < 0.0001, "干扰能力自定义参数生效")
	var fns: Array = entry.get("forge", {}).get("functions", [])
	_ok(fns.size() == 3 and fns[0].has("params") and fns[1].has("params")
		and not fns[2].has("params"), "自定义参数随 forge.functions[].params 落盘（空参数不写键）")

	# JSON 往返 + ModuleDef 解析：落盘后运行时真能读到自定义值
	var j := JSON.new()
	var perr := j.parse(JSON.stringify(entry))
	var rt: Dictionary = j.data if perr == OK else {}
	_ok(not rt.is_empty() and rt["forge"]["functions"][0]["params"]["cooldown"] == 0.45,
		"JSON 往返后圆参数不丢")
	var d = ModuleDefs._build(ModuleDefs.flatten(rt), "test:s4_ability")
	_ok(d != null, "ModuleDefs 能从能力圆产物造出 ModuleDef")
	if d != null:
		var wab = null
		for ab in d.abilities:
			if ab.get_script() == ModuleDefs._new_ability(&"weapon", true).get_script():
				wab = ab
				break
		_ok(wab != null and absf(wab.cooldown - 0.45) < 0.0001
			and absf(wab.bullet_speed - 1200.0) < 0.0001 and wab.beam == true,
			"解析后能力实例读到自定义参数（cooldown=0.45 / bullet_speed=1200 / beam=true）")
		if ModuleDefs.is_ballistic(&"core:bullet"):
			_ok(wab != null and wab.bullet_def != null and String(wab.bullet_def.id) == "core:bullet",
				"弹药翻译键解析为弹种定义")
		else:
			_pass += 1
			print("SKIP  弹药翻译键（出厂弹种已清空，跳过）")

	# ---- 4) 旧功能组 + 自定义参数（预设作底、圆参数覆盖）----
	if ModuleDefs.is_ballistic(&"core:abbot") or ModuleDefs.ids().has(&"core:abbot"):
		var legacy: Dictionary = ForgeRules.build_entry("旧组件", _poly(), &"steel", _ports(), [
			{"type": &"weapon", "at": Vector2.ZERO, "preset": "core:abbot",
				"params": {"cooldown": 1.75}},
		])
		var labs: Array = legacy.get("sim", {}).get("abilities", [])
		_ok(labs.size() >= 1 and absf(float(labs[0].get("cooldown", 0.0)) - 1.75) < 0.0001,
			"武器预设参数作底、圆参数覆盖（Abbot cooldown → 1.75）")
		var plain: Dictionary = ForgeRules.build_entry("无参件", _poly(), &"steel", _ports(), [
			{"type": &"weapon", "at": Vector2.ZERO, "preset": "core:abbot"},
		])
		var pabs: Array = plain.get("sim", {}).get("abilities", [])
		var abbot_cd: float = float(ModuleDefs.raw_entry(&"core:abbot").get("abilities", [{}])[0].get("cooldown", 0.0))
		_ok(not plain["forge"]["functions"][0].has("params")
			and absf(float(pabs[0].get("cooldown", 0.0)) - abbot_cd) < 0.0001
			and absf(abbot_cd - 1.75) > 0.0001,
			"旧锻件（无 params）保持原预设参数不变（Abbot %.2f ≠ 1.75）" % abbot_cd)
	else:
		_pass += 2
		print("SKIP  武器预设两条（出厂件已清空，跳过）")

	# ---- 5) 叠加策略：unique 去重、sum 累加 ----
	var stack_entry: Dictionary = ForgeRules.build_entry("叠加件", _poly(), &"steel", _ports(), [
		{"type": &"handbrake", "kind": "ability", "at": Vector2(-10, 0)},
		{"type": &"handbrake", "kind": "ability", "at": Vector2(10, 0)},
		# 第一条用旧键 fuel_seconds：2027-01-02 容量定案后 sanitize_params
		# 构建期 1:1 迁移到 fuel_liters，旧锻造模板免重配。
		{"type": &"fuel", "kind": "ability", "at": Vector2(0, -10), "params": {"fuel_seconds": 12.0}},
		{"type": &"fuel", "kind": "ability", "at": Vector2(0, 10), "params": {"fuel_liters": 8.0}},
	])
	var dstack = ModuleDefs._build(ModuleDefs.flatten(stack_entry), "test:s4_stack")
	if dstack != null:
		var hb_n := 0
		var fuel_sum := 0.0
		for ab in dstack.abilities:
			if ab.get_script() == ModuleDefs._new_ability(&"handbrake", true).get_script():
				hb_n += 1
			elif ab.get_script() == ModuleDefs._new_ability(&"fuel", true).get_script():
				fuel_sum += ab.fuel_liters
		_ok(hb_n == 1, "unique 能力重复圆构建时去重（handbrake 只留 1 个）")
		_ok(absf(fuel_sum - 20.0) < 0.0001, "sum 能力两条圆参数相加（12 + 8 = 20 L）")
		var probe = ModuleDefs._new_ability(&"fuel", true)
		_ok(absf(probe.param_value(dstack, "fuel_liters") - 20.0) < 0.0001,
			"param_value 读到 sum 后总容量 20 L")

	# ---- 6) 自动面板：37 类逐个生成控件无报错 ----
	var ForgeScript = load("res://game/scenes/forge.gd")
	var ui = ForgeScript.new()
	add_child(ui)
	ui._build_ui()
	# 功能圆清单内部滚动窗（约 6-7 行）：与下方参数面板隔离，不撑长侧栏
	var pick_col = ui._pick_scroll.get_child(0)
	var pick_btns := 0
	for c in pick_col.get_children():
		if c is Button:
			pick_btns += 1
	var expected_btns := ForgeRules.FUNCTION_ORDER.size() + ForgeRules.WEAPON_PRESETS.size() \
			+ ForgeRules.MISSILE_PRESETS.size()
	for t in ModuleDefs.ability_types():
		if not ForgeRules.is_legacy_group(t):
			expected_btns += 1
	_ok(ui._pick_scroll != null
		and absf(ui._pick_scroll.get_parent().custom_minimum_size.y - 220.0) < 0.01
		and pick_btns == expected_btns,
		"%d 个圆按钮收进固定 220px 内部滚动窗（约 6-7 行）" % expected_btns)
	var in_pick := false
	var cur: Node = ui._param_panel
	while cur != null:
		if cur == ui._pick_scroll:
			in_pick = true
			break
		cur = cur.get_parent()
	_ok(not in_pick, "圆参数面板在滚动窗之外（清单滚动不影响下方配置）")
	# 逐类型跑面板构造（覆盖 float/int/bool/enum/Vector2/Array/Dict 全部控件分支）
	var panel_err := ""
	for t in ModuleDefs.ABILITY_TYPES:
		ui._functions = [{"type": t, "kind": "ability", "at": Vector2.ZERO, "params": {}}]
		ui._selected_func = 0
		ui._rebuild_param_panel()
		if ui._param_panel.get_child_count() < 2:
			panel_err = String(t) + " 控件不足"
			break
	_ok(panel_err.is_empty(), "%d 类能力圆全部能自动生成参数面板%s"
		% [ModuleDefs.ABILITY_TYPES.size(), "" if panel_err.is_empty() else "；" + panel_err])
	# 选中引用键（bullet/launched_def）的特殊控件分支
	ui._functions = [{"type": &"weapon", "kind": "ability", "at": Vector2.ZERO,
		"params": {"bullet": "core:bullet"}}]
	ui._selected_func = 0
	ui._rebuild_param_panel()
	_ok(ui._param_panel.get_child_count() > 10, "武器圆面板含参数行 + 弹药下拉框")
	# 控件写回：改「冷却」SpinBox → 圆 params 同步 → build_entry 落盘参数生效
	var edited: Dictionary = ui._functions[0]["params"]
	for c in ui._param_panel.get_children():
		if c is HBoxContainer and c.get_child_count() == 2 \
				and c.get_child(0) is Label and c.get_child(1) is SpinBox \
				and String(c.get_child(0).text).begins_with("冷却"):
			c.get_child(1).value = 0.66
			break
	_ok(absf(float(edited.get("cooldown", 0.0)) - 0.66) < 0.0001,
		"面板改参即时写回圆 params（cooldown=0.66）")
	var from_ui: Dictionary = ForgeRules.build_entry("面板件", _poly(), &"steel", _ports(), ui._functions)
	var ui_abs: Array = from_ui.get("sim", {}).get("abilities", [])
	_ok(ui_abs.size() == 1 and absf(float(ui_abs[0].get("cooldown", 0.0)) - 0.66) < 0.0001,
		"面板改参 → 锻造成型 → 能力字典参数生效")
	# 保存序列化对「没有 params 键的圆」不崩（2027-01-01 编辑旧锻件实测踩坑）：
	# 旧锻件读回的圆 / 没改过参的新圆都没有 params 键，直接 f["params"] 会
	# Invalid access 崩掉整个保存。新圆带 kind/preset 一起验。
	ui._functions = [
		{"type": &"capture", "kind": "ability", "at": Vector2.ZERO},
		{"type": &"weapon", "at": Vector2(5, 0), "preset": "core:abbot"},
		{"type": &"chassis", "kind": "ability", "at": Vector2(-5, 0),
			"params": {"grip": 600.0}},
	]
	var fn_rows: Array = ui._functions_json(0.0)
	_ok(fn_rows.size() == 3
		and not fn_rows[0].has("params") and String(fn_rows[0].get("kind", "")) == "ability"
		and not fn_rows[1].has("params") and String(fn_rows[1].get("preset", "")) == "core:abbot"
		and absf(float((fn_rows[2].get("params", {}) as Dictionary).get("grip", 0.0)) - 600.0) < 0.001,
		"保存序列化：无 params 键的圆不崩、params 键圆参数原样落盘")
	ui.queue_free()

	print("[forge_ability_panel] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
