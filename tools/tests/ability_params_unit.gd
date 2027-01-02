extends Node2D

## 【测试工装 · 不属于引擎】§29.26 + §29.27 S2 功能参数归能力验收（2027-01-01）。
##
## 模块层只留物理实体属性；功能参数（燃料秒数 / 无线槽数+半径+发射功率+
## 抗干扰 / 干扰功率+暴露 / 雷达暴露+抗干扰）全部是能力对象的成员。
## 读取统一走 `ModuleAbility.param_value(def, 键)`，聚合策略集中在 PARAM_POLICY。
## 探针验收：
##   1) 能力字段与叠加策略：Fuel = sum，Wireless/JamToggle/Radar 各自参数；
##   2) 数据层：五条模块的参数全在能力字典里，主表无任何模块顶层写这些键；
##   3) 模块层清洁：7 个功能字段已从 ModuleDef 删除，读自能力对象；
##   4) 读取器策略：sum/max/min、缺省值、白名单守卫；
##   5) 锻造链：燃料圆 → Fuel 能力 → 读取器聚合出 18×圆数。
##
## 用法：godot --headless --path . res://tools/tests/ability_params_unit.tscn

const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")
const ForgeRulesScript = preload("res://game/prefabs/forge_rules.gd")
const DemoDefsScript = preload("res://game/prefabs/demo_defs.gd")

const PARAM_KEYS := [
	"fuel_liters", "bank_size", "wireless_range",
	"jam_power", "active_signal", "tx_power", "jam_resist",
]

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
	print("==== 功能参数归能力验收（29.26 / 29.27 S2）====")

	# ---- 1) 能力类字段与叠加策略 ----
	var fuel := AbilitiesScript.Fuel.new()
	_ok(fuel.stacking() == &"multi",
		"Fuel stacking = multi（2027-01-02 定案：并存不拦截，相加是 param_value 的读法）")
	_ok(ModuleDefsScript.ability_stacking(&"fuel") == &"multi",
		"注册表访问器：ability_stacking(fuel) == multi")
	_ok(ModuleDefsScript.ability_stacking(&"wireless") == &"multi",
		"Wireless 维持 multi（现有行为不变）")
	var w := AbilitiesScript.Wireless.new()
	_ok("bank_size" in w and "wireless_range" in w and "tx_power" in w and "jam_resist" in w,
		"Wireless 能力自带槽数/半径/发射功率/抗干扰字段")
	var jt := AbilitiesScript.JamToggle.new()
	_ok("jam_power" in jt and "active_signal" in jt, "JamToggle 能力自带功率/暴露字段")
	var rd := AbilitiesScript.Radar.new()
	_ok("active_signal" in rd and "jam_resist" in rd, "Radar 能力自带暴露/抗干扰字段")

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
		and absf(float(fu_ab.get("fuel_liters", 0.0)) - 90.0) < 0.01,
		"m4_fuel：容量写在 fuel 能力字典里（90 L）")

	var dirty: Array = []
	for id in ModuleDefsScript.ids():
		var e: Dictionary = ModuleDefsScript.raw_entry(StringName(String(id)))
		for k in PARAM_KEYS:
			if e.has(k):
				dirty.append("%s.%s" % [id, k])
	_ok(dirty.is_empty(),
		"数据清洁度：主表 %d 条模块顶层不再写功能参数键%s"
		% [ModuleDefsScript.ids().size(), "" if dirty.is_empty() else "；残留：" + str(dirty)])

	# ---- 3) 模块层清洁：7 个功能字段退役 ----
	var bare = ModuleDefScript.new()
	var leftover: Array = []
	for k in PARAM_KEYS:
		if k in bare:
			leftover.append(k)
	_ok(leftover.is_empty(), "ModuleDef 不再登记任何功能参数字段%s"
		% ("" if leftover.is_empty() else "；残留：" + str(leftover)))
	_ok(absf(ModuleAbility.param_value(bare, "tx_power") - 1.0) < 0.001
		and absf(ModuleAbility.param_value(bare, "wireless_range") - 620.0) < 0.01
		and absf(ModuleAbility.param_value(bare, "active_signal")) < 0.001,
		"无能力模块读出厂缺省：tx_power=1 / wireless_range=620 / active_signal=0")

	# ---- 4) 读取器：五条主表模块 ----
	var wl = ModuleDefsScript.get_module(&"core:wl1_link")
	_ok(wl != null and int(ModuleAbility.param_value(wl, "bank_size")) == 1
		and absf(ModuleAbility.param_value(wl, "wireless_range") - 620.0) < 0.01,
		"param_value wl1_link：bank_size=1 / wireless_range=620（读自 Wireless 能力）")
	var hk = ModuleDefsScript.get_module(&"core:hacker")
	_ok(hk != null and int(ModuleAbility.param_value(hk, "bank_size")) == 1,
		"param_value hacker：bank_size=1（无线能力字段）")
	var jm = ModuleDefsScript.get_module(&"core:jammer")
	_ok(jm != null and absf(ModuleAbility.param_value(jm, "jam_power") - 0.35) < 0.001
		and absf(ModuleAbility.param_value(jm, "active_signal") - 192200.0) < 1.0,
		"param_value jammer：jam_power=0.35 / active_signal=192200")
	var rad = ModuleDefsScript.get_module(&"core:r1_radar")
	_ok(rad != null and absf(ModuleAbility.param_value(rad, "active_signal") - 48050.0) < 1.0,
		"param_value r1_radar：active_signal=48050")
	var m4 = ModuleDefsScript.get_module(&"core:m4_fuel")
	_ok(m4 != null and absf(ModuleAbility.param_value(m4, "fuel_liters") - 90.0) < 0.01
		and ModuleAbility.first_of(m4, AbilitiesScript.Fuel) != null,
		"param_value m4_fuel：fuel_liters=90 且有 Fuel 能力")

	# ---- 5) 多实例同模块：sum 叠加 + 顶层旧写法不再生效 + 构造覆盖 ----
	# 第一条故意用旧键 fuel_seconds：2027-01-02 容量定案后旧键构建期 1:1 迁移
	# （续航秒数 → 升），旧 forged 文件免重锻。
	var e1 := {
		"id": "test:two_fuel",
		"label": "双油箱",
		"material": "engine",
		"polygon": [[-10, -10], [10, -10], [10, 10], [-10, 10]],
		"abilities": [
			{"type": "fuel", "fuel_seconds": 10.0},
			{"type": "fuel", "fuel_liters": 20.0},
		],
	}
	var err1 := ModuleDefsScript.register_runtime(&"test:two_fuel", e1)
	var df = null
	if err1.is_empty():
		df = ModuleDefsScript.get_module(&"test:two_fuel")
	_ok(df != null and absf(ModuleAbility.param_value(df, "fuel_liters") - 30.0) < 0.01
		and df.abilities.size() == 2,
		"sum 叠加：旧键迁移 10 + 新键 20 → param_value=30（%s）"
		% ("注册成功" if err1.is_empty() else err1))

	var e2 := {
		"id": "test:legacy_fuel",
		"label": "旧写法油箱",
		"material": "engine",
		"polygon": [[-10, -10], [10, -10], [10, 10], [-10, 10]],
		"fuel_liters": 55.0,
	}
	var err2 := ModuleDefsScript.register_runtime(&"test:legacy_fuel", e2)
	var dl = ModuleDefsScript.get_module(&"test:legacy_fuel") if err2.is_empty() else null
	_ok(dl != null and absf(ModuleAbility.param_value(dl, "fuel_liters")) < 0.001,
		"顶层旧写法退役：无 Fuel 能力时顶层 fuel_liters 不再成为功能参数（%s）"
		% ("注册成功" if err2.is_empty() else err2))

	var dw = DemoDefsScript.wireless(2, 800.0)
	_ok(dw != null and int(ModuleAbility.param_value(dw, "bank_size")) == 2
		and absf(ModuleAbility.param_value(dw, "wireless_range") - 800.0) < 0.01,
		"demo_defs.wireless(2, 800) 直接改能力对象 → 2 / 800")

	# ---- 6) 锻造链：燃料圆 → Fuel 能力 ----
	var rect := PackedVector2Array([Vector2(-20, -16), Vector2(20, -16), Vector2(20, 16), Vector2(-20, 16)])
	var entry := ForgeRulesScript.build_entry("双燃料圆", rect, &"engine",
		[{"id": "back", "angle": 180.0}],
		[{"type": &"fuel", "at": Vector2(-6, 0)}, {"type": &"fuel", "at": Vector2(6, 0)}])
	var sim_ab: Array = entry.get("sim", {}).get("abilities", [])
	var found := false
	var liters := 0.0
	for a in sim_ab:
		if a is Dictionary and String(a.get("type", "")) == "fuel":
			found = true
			liters = float(a.get("fuel_liters", 0.0))
	_ok(found and absf(liters - 36.0) < 0.01,
		"锻造燃料圆：产物写 Fuel 能力（2 圆 × 18 L = 36 L；%.1f）" % liters)
	var dd = ModuleDefsScript._build(ModuleDefsScript.flatten(entry), "forged:双燃料圆")
	_ok(dd != null and absf(ModuleAbility.param_value(dd, "fuel_liters") - 36.0) < 0.01,
		"锻造件解析后 param_value=36（能力聚合生效）")
	_ok(not entry.has("fuel_liters") and not (entry.get("sim", {}) as Dictionary).has("fuel_liters"),
		"锻造产物不写顶层 fuel_liters 键（容量只在能力字典里）")

	# ---- 7) 辅助构造也走能力 ----
	var ft := DemoDefsScript.fuel_tank(37.0)
	_ok(ft != null and absf(ModuleAbility.param_value(ft, "fuel_liters") - 37.0) < 0.01
		and ModuleAbility.first_of(ft, AbilitiesScript.Fuel) != null,
		"demo_defs.fuel_tank(37)：Fuel 能力 + param_value=37")

	print("[ability_params] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
