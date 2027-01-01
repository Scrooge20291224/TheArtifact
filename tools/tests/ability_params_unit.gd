extends Node2D

## 【测试工装 · 不属于引擎】§29.26 功能参数归能力验收（2027-01-01）。
##
## 目标：模块 sim 顶层寄生的能力参数（燃料秒数 / 无线槽数+半径 / 干扰功率+
## 暴露 / 雷达暴露）全部迁进能力类字段，数据层不再写模块顶层键；构建期把
## 能力聚合值折叠回同名模块字段（派生快照）——运行时读取点零改动。
## 探针验收：
##   1) 能力字段与叠加策略：Fuel = sum，Wireless/JamToggle/Radar 各自参数；
##   2) 数据层：五条模块的参数全在能力字典里，主表无任何模块在顶层写这些键；
##   3) 折叠：get_module 后 def 同名字段 == 能力聚合值（含两条 Fuel 的 sum）；
##   4) 兼容：顶层旧写法（无能力）仍被接受；overrides 压过能力值；
##   5) 锻造链：燃料圆 → 产物写 Fuel 能力 → 解析后 def.fuel_seconds == 18×圆数。
##
## 用法：godot --headless --path . res://tools/tests/ability_params_unit.tscn

const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const ForgeRulesScript = preload("res://game/prefabs/forge_rules.gd")
const DemoDefsScript = preload("res://game/prefabs/demo_defs.gd")

const FOLD_KEYS := ["fuel_seconds", "bank_size", "wireless_range", "jam_power", "active_signal"]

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
	print("==== 功能参数归能力验收（29.26）====")

	# ---- 1) 能力类字段与叠加策略 ----
	var fuel := AbilitiesScript.Fuel.new()
	_ok(fuel.stacking() == &"sum", "Fuel 叠加策略 = sum（29.14 预告的 sum 首个消费者）")
	_ok(ModuleDefsScript.ability_stacking(&"fuel") == &"sum",
		"注册表访问器：ability_stacking(fuel) == sum")
	_ok(ModuleDefsScript.ability_stacking(&"wireless") == &"per_instance",
		"Wireless 维持 per_instance（现有行为不变）")
	var w := AbilitiesScript.Wireless.new()
	_ok("bank_size" in w and "wireless_range" in w, "Wireless 能力自带槽数/半径字段")
	var jt := AbilitiesScript.JamToggle.new()
	_ok("jam_power" in jt and "active_signal" in jt, "JamToggle 能力自带功率/暴露字段")
	var rd := AbilitiesScript.Radar.new()
	_ok("active_signal" in rd, "Radar 能力自带暴露字段")

	# ---- 2) 数据层：参数在能力字典里，顶层不再出现 ----
	var raws := {}
	for id in ["core:wl1_link", "core:jammer", "core:hacker", "core:r1_radar", "core:m4_fuel"]:
		raws[id] = ModuleDefsScript.raw_entry(StringName(id))
	var wl_ab: Dictionary = (raws["core:wl1_link"].get("abilities", []) as Array)[0]
	_ok(String(wl_ab.get("type", "")) == "wireless"
		and int(wl_ab.get("bank_size", 0)) == 1
		and absf(float(wl_ab.get("wireless_range", 0.0)) - 620.0) < 0.01,
		"wl1_link：槽数/半径写在 wireless 能力字典里（1 / 620）")
	var jm_ab: Dictionary = (raws["core:jammer"].get("abilities", []) as Array)[0]
	_ok(String(jm_ab.get("type", "")) == "jam_toggle"
		and absf(float(jm_ab.get("jam_power", 0.0)) - 0.35) < 0.001
		and absf(float(jm_ab.get("active_signal", 0.0)) - 192200.0) < 1.0,
		"jammer：功率/暴露写在 jam_toggle 能力字典里（0.35 / 192200）")
	var rd_ab: Dictionary = (raws["core:r1_radar"].get("abilities", []) as Array)[0]
	_ok(String(rd_ab.get("type", "")) == "radar"
		and absf(float(rd_ab.get("active_signal", 0.0)) - 48050.0) < 1.0,
		"r1_radar：暴露写在 radar 能力字典里（48050）")
	var fu_ab: Dictionary = (raws["core:m4_fuel"].get("abilities", []) as Array)[0]
	_ok(String(fu_ab.get("type", "")) == "fuel"
		and absf(float(fu_ab.get("fuel_seconds", 0.0)) - 90.0) < 0.01,
		"m4_fuel：容量写在 fuel 能力字典里（90s）")

	var dirty: Array = []
	for id in ModuleDefsScript.ids():
		var e: Dictionary = ModuleDefsScript.raw_entry(StringName(String(id)))
		for k in FOLD_KEYS:
			if e.has(k):
				dirty.append("%s.%s" % [id, k])
	_ok(dirty.is_empty(),
		"数据清洁度：主表 %d 条模块顶层不再写功能参数键%s"
		% [ModuleDefsScript.ids().size(), "" if dirty.is_empty() else "；残留：" + str(dirty)])

	# ---- 3) 折叠：能力聚合值回到 def 同名字段 ----
	var wl = ModuleDefsScript.get_module(&"core:wl1_link")
	_ok(wl != null and int(wl.bank_size) == 1
		and absf(float(wl.wireless_range) - 620.0) < 0.01,
		"折叠 wl1_link：def.bank_size=1 / def.wireless_range=620（读取点零改动）")
	var hk = ModuleDefsScript.get_module(&"core:hacker")
	_ok(hk != null and int(hk.bank_size) == 1, "折叠 hacker：def.bank_size=1（无线能力字段）")
	var jm = ModuleDefsScript.get_module(&"core:jammer")
	_ok(jm != null and absf(float(jm.jam_power) - 0.35) < 0.001
		and absf(float(jm.active_signal) - 192200.0) < 1.0,
		"折叠 jammer：def.jam_power=0.35 / def.active_signal=192200")
	var rad = ModuleDefsScript.get_module(&"core:r1_radar")
	_ok(rad != null and absf(float(rad.active_signal) - 48050.0) < 1.0,
		"折叠 r1_radar：def.active_signal=48050")
	var m4 = ModuleDefsScript.get_module(&"core:m4_fuel")
	_ok(m4 != null and absf(float(m4.fuel_seconds) - 90.0) < 0.01
		and ModuleAbility_first(m4, AbilitiesScript.Fuel) != null,
		"折叠 m4_fuel：def.fuel_seconds=90 且有 Fuel 能力")

	# ---- 4) 多实例同模块：sum 叠加 + 顶层旧写法兼容 + overrides 优先级 ----
	var e1 := {
		"id": "test:two_fuel",
		"label": "双油箱",
		"material": "engine",
		"polygon": [[-10, -10], [10, -10], [10, 10], [-10, 10]],
		"abilities": [
			{"type": "fuel", "fuel_seconds": 10.0},
			{"type": "fuel", "fuel_seconds": 20.0},
		],
	}
	var err1 := ModuleDefsScript.register_runtime(&"test:two_fuel", e1)
	var df = null
	if err1.is_empty():
		df = ModuleDefsScript.get_module(&"test:two_fuel")
	_ok(df != null and absf(float(df.fuel_seconds) - 30.0) < 0.01
		and df.abilities.size() == 2,
		"sum 叠加：同一模块两条 Fuel（10+20）→ def.fuel_seconds=30（%s）"
		% ("注册成功" if err1.is_empty() else err1))

	var e2 := {
		"id": "test:legacy_fuel",
		"label": "旧写法油箱",
		"material": "engine",
		"polygon": [[-10, -10], [10, -10], [10, 10], [-10, 10]],
		"fuel_seconds": 55.0,
	}
	var err2 := ModuleDefsScript.register_runtime(&"test:legacy_fuel", e2)
	var dl = ModuleDefsScript.get_module(&"test:legacy_fuel") if err2.is_empty() else null
	_ok(dl != null and absf(float(dl.fuel_seconds) - 55.0) < 0.01,
		"旧数据兼容：无 Fuel 能力的顶层 fuel_seconds 仍被接受（%s）"
		% ("注册成功" if err2.is_empty() else err2))

	var dw = DemoDefsScript.wireless(2, 800.0)
	_ok(dw != null and int(dw.bank_size) == 2 and absf(float(dw.wireless_range) - 800.0) < 0.01,
		"overrides 压过能力值：demo_defs.wireless(2, 800) → 2 / 800")

	# ---- 5) 锻造链：燃料圆 → Fuel 能力 ----
	var rect := PackedVector2Array([Vector2(-20, -16), Vector2(20, -16), Vector2(20, 16), Vector2(-20, 16)])
	var entry := ForgeRulesScript.build_entry("双燃料圆", rect, &"engine",
		[{"id": "back", "angle": 180.0}],
		[{"type": &"fuel", "at": Vector2(-6, 0)}, {"type": &"fuel", "at": Vector2(6, 0)}])
	var sim_ab: Array = entry.get("sim", {}).get("abilities", [])
	var found := false
	var secs := 0.0
	for a in sim_ab:
		if a is Dictionary and String(a.get("type", "")) == "fuel":
			found = true
			secs = float(a.get("fuel_seconds", 0.0))
	_ok(found and absf(secs - 36.0) < 0.01,
		"锻造燃料圆：产物写 Fuel 能力（2 圆 × 18s = 36s；%.1f）" % secs)
	var dd = ModuleDefsScript._build(ModuleDefsScript.flatten(entry), "forged:双燃料圆")
	_ok(dd != null and absf(float(dd.fuel_seconds) - 36.0) < 0.01,
		"锻造件解析后 def.fuel_seconds=36（折叠生效）")
	_ok(not entry.has("fuel_seconds") and not (entry.get("sim", {}) as Dictionary).has("fuel_seconds"),
		"锻造产物不再写顶层 fuel_seconds 键")

	# ---- 6) 辅助构造也走能力 ----
	var ft := DemoDefsScript.fuel_tank(37.0)
	_ok(ft != null and absf(float(ft.fuel_seconds) - 37.0) < 0.01
		and ModuleAbility_first(ft, AbilitiesScript.Fuel) != null,
		"demo_defs.fuel_tank(37)：Fuel 能力 + 折叠后 def.fuel_seconds=37")

	print("[ability_params] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)


func ModuleAbility_first(def, type: Variant):
	for ab in def.abilities:
		if is_instance_of(ab, type):
			return ab
	return null
