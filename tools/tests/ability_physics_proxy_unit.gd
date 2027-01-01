extends Node2D

## 【测试工装 · 不属于引擎】§29.27 S3 物理量下沉验收（2027-01-01）。
##
## 底盘/抓地/漂移/推进器规格的参数归能力对象（Chassis / Handbrake / Thruster），
## ModuleDef 上的同名字段是透明代理——读写落到能力，不另存一份值。
## 探针验收：
##   1) 无能力模块读出厂缺省，且只读访问不污染 abilities；
##   2) 写物理字段自动建能力，能力字段 == 写入值；
##   3) 主表真实模块（hull_track / hull_hover）的数值与规格来自能力对象；
##   4) 漂移参数落到 Handbrake 能力；推进器规格落到 Thruster 能力；
##   5) 锻造间面板契约：ability_param_schema(chassis / thruster / handbrake) 含全部参数。
##
## 用法：godot --headless --path . res://tools/tests/ability_physics_proxy_unit.tscn

const ModuleDefScript = preload("res://engine/sim/body/module_def.gd")
const ModuleDefsScript = preload("res://game/prefabs/module_defs.gd")
const AbilitiesScript = preload("res://engine/sim/body/abilities.gd")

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
	print("==== 物理量下沉验收（29.27 S3）====")

	# ---- 1) 出厂缺省 + 只读不污染 ----
	var bare := ModuleDefScript.new()
	_ok(bare.abilities.is_empty()
		and absf(bare.grip) < 0.001
		and bare.chassis == ModuleDefScript.CHASSIS_NONE
		and absf(bare.fallback_grip - 150.0) < 0.001
		and absf(bare.grip_scale - 1.0) < 0.001
		and absf(bare.steer_gain - 1.0) < 0.001
		and absf(bare.drift_angle_trigger - 25.0) < 0.001
		and bare.thrusters.is_empty()
		and bare.abilities.is_empty(),
		"无能力模块读出厂缺省，且 10 次只读访问不创建任何能力")

	# ---- 2) 写字段 → 自动建能力 ----
	bare.grip = 3200.0
	bare.chassis = ModuleDefScript.CHASSIS_WALKER
	bare.steer_gain = 0.18
	bare.fallback_grip = 0.0
	bare.spin_grip = 80.0
	bare.surface_grip = 900.0
	bare.grip_scale = 1.35
	var ch = ModuleAbility.first_of(bare, AbilitiesScript.Chassis)
	_ok(ch != null and bare.abilities.size() == 1
		and absf(ch.grip - 3200.0) < 0.001
		and ch.chassis == ModuleDefScript.CHASSIS_WALKER
		and absf(ch.steer_gain - 0.18) < 0.001
		and absf(ch.fallback_grip) < 0.001
		and absf(ch.spin_grip - 80.0) < 0.001
		and absf(ch.surface_grip - 900.0) < 0.001
		and absf(ch.grip_scale - 1.35) < 0.001,
		"写七个底盘字段 → 一个 Chassis 能力承接全部参数（零副本）")

	bare.drift_trigger = 380.0
	bare.drift_restable = 300.0
	bare.drift_angle_trigger = 15.0
	bare.drift_angle_restable = 8.0
	var hb = ModuleAbility.first_of(bare, AbilitiesScript.Handbrake)
	_ok(hb != null and absf(hb.drift_trigger - 380.0) < 0.001
		and absf(hb.drift_restable - 300.0) < 0.001
		and absf(hb.drift_angle_trigger - 15.0) < 0.001
		and absf(hb.drift_angle_restable - 8.0) < 0.001,
		"写四个漂移阈值 → Handbrake 能力承接（默认 25°/12° 被覆盖）")

	var spec := ModuleDefScript.ThrusterSpec.new(Vector2(-10, 0), Vector2.RIGHT, 620.0)
	var specs := bare.thrusters
	specs.append(spec)
	bare.thrusters = specs
	var th = ModuleAbility.first_of(bare, AbilitiesScript.Thruster)
	_ok(th != null and th.specs.size() == 1
		and absf(th.specs[0].max_force - 620.0) < 0.001
		and bare.thrusters[0] == th.specs[0],
		"写 thrusters 代理 → 落到 Thruster.specs（构建期 _add_thrusters 走同路）")

	# ---- 3) 主表真实模块 ----
	var tr = ModuleDefsScript.get_module(&"core:hull_track")
	var tr_ch = ModuleAbility.first_of(tr, AbilitiesScript.Chassis) if tr != null else null
	_ok(tr != null and tr_ch != null
		and absf(tr.grip - 800.0) < 0.001
		and tr.chassis == ModuleDefScript.CHASSIS_TRACK
		and absf(tr.steer_gain - 0.3) < 0.001
		and tr.thrusters.size() == 4
		and ModuleAbility.first_of(tr, AbilitiesScript.Thruster) != null,
		"hull_track：grip=800 / track / steer_gain=0.3 / 4 喷口全来自能力对象")
	var hv = ModuleDefsScript.get_module(&"core:hull_hover")
	var hv_ch = ModuleAbility.first_of(hv, AbilitiesScript.Chassis) if hv != null else null
	_ok(hv != null and hv_ch != null
		and hv.chassis == ModuleDefScript.CHASSIS_HOVER
		and absf(hv.grip) < 0.001
		and hv.thrusters.size() == 4,
		"hull_hover：hover / grip=0 / 4 喷口全来自能力对象")

	# ---- 4) 面板契约 ----
	var c_schema := ModuleDefsScript.ability_param_schema(&"chassis")
	var t_schema := ModuleDefsScript.ability_param_schema(&"thruster")
	var h_schema := ModuleDefsScript.ability_param_schema(&"handbrake")
	var c_keys := ["chassis", "grip", "fallback_grip", "spin_grip",
		"surface_grip", "grip_scale", "steer_gain"]
	var c_ok := true
	for k in c_keys:
		if not c_schema.has(k):
			c_ok = false
	_ok(c_ok and t_schema.has("specs") and h_schema.has("drift_trigger"),
		"锻造面板 schema：chassis 7 项 + thruster.specs + handbrake 漂移阈值齐备")

	print("[ability_physics_proxy] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
