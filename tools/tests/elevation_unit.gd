extends Node2D

## 【测试工装 · 不属于引擎】俯仰限界（DESIGN §29.8，2026-12-31 阶段 1）。
##
## 验收项：
##   1) Weapon 缺省区间 [-5, +10]、对空资格由上限推导（can_aa 字段退役）；
##   2) Howitzer 缺省区间 [10, 85]、只有曲射不响应 X；
##   3) 钳制纯函数：界内不动、出界贴边（上/下界各自验证）；
##   4) 高抛解算出区间 → 无解（退化直射的入口）；
##   5) JSON 键 elev_min_deg / elev_max_deg 键名直通加载链；
##   6) X 触发链：资格成立才切 aa_mode，否则按键无效果。
##
## 用法：godot --headless --path . res://tools/tests/elevation_unit.tscn
## 退出码 = 失败条数（0 = 全过）。

const ModuleDefs = preload("res://game/prefabs/module_defs.gd")
const ForgeRules = preload("res://game/prefabs/forge_rules.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

var _pass := 0
var _fail := 0


func _ok(cond: bool, what: String) -> void:
	if cond:
		_pass += 1
		print("[elev] PASS  %s" % what)
	else:
		_fail += 1
		print("[elev] FAIL  %s" % what)


func _ready() -> void:
	print("[elev] ==== 俯仰限界验收 ====")
	_t_defaults()
	_t_clamp()
	_t_solve_bounds()
	_t_json_keys()
	_t_trigger_chain()
	print("[elev] ==== %d 通过 / %d 失败 ====" % [_pass, _fail])
	get_tree().quit(_fail)


# ------------------------------------------------------------ 1) 缺省与资格

func _t_defaults() -> void:
	var w := AbilitiesScript.Weapon.new()
	_ok(w.elev_min_deg == -5.0 and w.elev_max_deg == 10.0,
		"Weapon 缺省区间 [-5, +10]")
	_ok(w.aa_allowed(), "直射缺省上限>0 → 对空资格成立（can_aa 推导）")

	var h := AbilitiesScript.Howitzer.new()
	_ok(h.elev_min_deg == 10.0 and h.elev_max_deg == 85.0,
		"Howitzer 缺省区间 [10, 85]")
	_ok(not h.aa_allowed(), "榴弹炮只有曲射 → 不响应 X")

	# 老字段 min_elevation_deg 已退役
	_ok(not ("min_elevation_deg" in h), "Howitzer 单边下限字段已退役")
	_ok(not ("can_aa" in w), "Weapon.can_aa 字段已退役")

	var t := AbilitiesScript.TurretAI.new()
	_ok(t.elev_min_deg == -85.0 and t.elev_max_deg == 85.0,
		"TurretAI 缺省宽区间（现状炮塔零回归）")
	_ok(t.lob_max_elevation_deg == 85.0, "TurretAI 抛射上限缺省 85")


# ------------------------------------------------------------ 2) 钳制纯函数

func _t_clamp() -> void:
	var W := AbilitiesScript.Weapon
	# 界内不动：30px 眼高、400px 距离打到地面 → 约 -4.3° ∈ [-5, 10]
	_ok(absf(W.clamp_elev_z1(30.0, 400.0, 0.0, -5.0, 10.0) - 0.0) < 0.01,
		"钳制：界内仰角原样保留")
	# 低于下限贴边：30px 眼高、100px 距离 → 约 -16.7° < -5° → 抬到 -5°
	var lo: float = W.clamp_elev_z1(30.0, 100.0, 0.0, -5.0, 10.0)
	var expect_lo := 30.0 + 100.0 * tan(deg_to_rad(-5.0))
	_ok(absf(lo - expect_lo) < 0.1,
		"钳制：低于下限贴边（%.1f → %.1f）" % [0.0, lo])
	# 高于上限贴边：500px 距离瞄 1000px 高 → 约 63.4° > 10° → 压到 10°
	var hi: float = W.clamp_elev_z1(0.0, 500.0, 1000.0, -5.0, 10.0)
	var expect_hi := 500.0 * tan(deg_to_rad(10.0))
	_ok(absf(hi - expect_hi) < 0.1,
		"钳制：高于上限贴边（%.0f → %.1f）" % [1000.0, hi])
	# 平面距离过小不除零
	_ok(W.clamp_elev_z1(30.0, 0.5, -100.0, -5.0, 10.0) == -100.0,
		"钳制：平面距离 ≤1 原样返回（不除零）")
	# 宽区间等于不钳制（TurretAI 缺省形态）
	_ok(W.clamp_elev_z1(30.0, 100.0, -1000.0, -85.0, 85.0) == -1000.0,
		"钳制：宽区间 [-85, 85] 等价于不钳制")


# ------------------------------------------------------------ 3) 高抛解区间

func _t_solve_bounds() -> void:
	var g: float = Types.GRAVITY
	var v0 := 520.0
	# 打太近：θ 接近 90° 超出上限 85° → 无解（退化直射入口）
	var close := AbilitiesScript.Howitzer.solve_lob(v0, g, 20.0, 0.0, 10.0, 85.0)
	_ok(close < 0.0, "高抛解：打太近 θ>上限 → 无解（退化直射）")
	# 上限放宽到 95° 后同一距离有解
	var wide := AbilitiesScript.Howitzer.solve_lob(v0, g, 20.0, 0.0, 10.0, 95.0)
	_ok(wide > 0.0, "高抛解：上限放宽后同一距离有解（%.1f°）" % rad_to_deg(wide))
	# 中距离（半射程）落在区间内
	var mid := AbilitiesScript.Howitzer.solve_lob(v0, g, v0 * v0 / g * 0.5,
		0.0, 10.0, 85.0)
	var mid_deg := rad_to_deg(mid)
	_ok(mid > 0.0 and mid_deg >= 10.0 and mid_deg <= 85.0,
		"高抛解：中距离 θ=%.1f° 落在区间内" % mid_deg)
	# 下限仍在：低于 10° 无解（原行为不变）
	var low := AbilitiesScript.Howitzer.solve_lob(v0, g, v0 * v0 / g * 0.999,
		0.0, 80.0, 90.0)
	_ok(low < 0.0, "高抛解：下限抬高后贴最大射程的解被拒（原语义不变）")


# ------------------------------------------------------------ 4) JSON 键直通

func _t_json_keys() -> void:
	# 走真实锻造链产出条目（字段结构 guaranteed），再把俯仰键写进 abilities
	var rect := PackedVector2Array([Vector2(-20, -10), Vector2(20, -10),
		Vector2(20, 10), Vector2(-20, 10)])
	var entry := ForgeRules.build_entry("俯仰测试炮", rect, &"weapon",
		[{"id": "front", "angle": 0}], [{"type": &"weapon", "at": Vector2.ZERO}])
	var abs_arr: Array = entry["sim"]["abilities"]
	abs_arr[0]["elev_min_deg"] = -8.0
	abs_arr[0]["elev_max_deg"] = 42.0
	var d = ModuleDefs._build(ModuleDefs.flatten(entry), "test:elev_gun")
	_ok(d != null and not d.abilities.is_empty(), "测试条目加载成功")
	if d != null and not d.abilities.is_empty():
		var w = d.abilities[0]
		_ok(absf(w.elev_min_deg - (-8.0)) < 0.01
			and absf(w.elev_max_deg - 42.0) < 0.01,
			"JSON 键名直通：elev_min/elev_max 落进字段（%.0f, %.0f）"
				% [w.elev_min_deg, w.elev_max_deg])
		_ok(w.aa_allowed(), "上限 42 > 0 → 对空资格成立")


# ------------------------------------------------------------ 5) X 触发链

func _t_trigger_chain() -> void:
	var def := ModuleDef.new()
	def.id = &"test:elev_gun"
	var w := AbilitiesScript.Weapon.new()
	w.elev_max_deg = 85.0
	var m = _FakeModule.new()
	m.def = def
	_ok(w.listens_key(m) == KEY_X, "对空武器监听 X")
	_ok(w.trigger(null, m, KEY_X), "X 触发写档")
	_ok(w.mode_aa(m), "aa_mode 已翻到对空")
	w.trigger(null, m, KEY_X)
	_ok(not w.mode_aa(m), "再按一次翻回对地")

	var plain := AbilitiesScript.Weapon.new()
	plain.elev_max_deg = 0.0
	_ok(not plain.trigger(null, m, KEY_X), "上限≤0 的武器 X 无效果")
	_ok(not plain.mode_aa(m), "无效按键不写档")


## trigger 要读 module.def.id（改键表按模块 id 查），所以 def 必须是真的。
class _FakeModule:
	var def: ModuleDef
	var _states := {}
	func get_state(k, fallback = null):
		return _states.get(k, fallback)
	func set_state(k, v) -> void:
		_states[k] = v
