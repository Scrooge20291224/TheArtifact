extends Node2D

## 【测试工装 · 不属于引擎】§29.27 S3 物理量下沉 + §29.28 执行器验收（2027-01-01）。
##
## 抓地/漂移/推进器规格的参数归能力对象（Chassis / Handbrake / Thruster），
## ModuleDef 上的同名字段是透明代理。§29.28 起底盘类型不再是参数：
## 类型申报搬进执行器（Thruster.act_type），底盘 flag 是**派生量**——
## 模块内取所有执行器通行最差档，整车再在模块间取最差。
## 探针验收：
##   1) 无能力模块读出厂缺省，且只读访问不污染 abilities；
##   2) 写物理字段自动建能力，能力字段 == 写入值；
##   3) 主表真实模块（hull_track / hull_hover）的数值与规格来自能力对象；
##   4) 漂移参数落到 Handbrake 能力；推进器规格落到 Thruster 能力；
##   5) 锻造间面板契约：ability_param_schema(chassis / thruster / handbrake) 含全部参数；
##   6) 执行器判决：混装取最差档；脉冲包络作用于本执行器所有出力轴
##      （正车/侧移/转向力偶，specs.has 把守作用域）；旧数据迁移。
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
	print("==== 物理量下沉 + 执行器验收（29.27 S3 / 29.28）====")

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

	# ---- 2) 写字段 → 自动建能力（§29.28：底盘类型走执行器，不再有 setter）----
	bare.grip = 3200.0
	bare.ensure_thruster_ability().act_type = ModuleDefScript.CHASSIS_WALKER
	bare.steer_gain = 0.18
	bare.fallback_grip = 0.0
	bare.spin_grip = 80.0
	bare.surface_grip = 900.0
	bare.grip_scale = 1.35
	var ch = ModuleAbility.first_of(bare, AbilitiesScript.Chassis)
	_ok(ch != null and bare.abilities.size() == 2
		and absf(ch.grip - 3200.0) < 0.001
		and bare.chassis == ModuleDefScript.CHASSIS_WALKER
		and absf(ch.steer_gain - 0.18) < 0.001
		and absf(ch.fallback_grip) < 0.001
		and absf(ch.spin_grip - 80.0) < 0.001
		and absf(ch.surface_grip - 900.0) < 0.001
		and absf(ch.grip_scale - 1.35) < 0.001,
		"执行器申报 walker + 写六个抓地字段 → Chassis/Thruster 两个能力零副本承接")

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

	# ---- 3) 主表真实模块（出厂件被清空时自动跳过，不误报）----
	var ids: Array = ModuleDefsScript.ids()
	if ids.has(&"core:hull_track"):
		var tr = ModuleDefsScript.get_module(&"core:hull_track")
		var tr_ch = ModuleAbility.first_of(tr, AbilitiesScript.Chassis) if tr != null else null
		_ok(tr != null and tr_ch != null
			and absf(tr.grip - 800.0) < 0.001
			and tr.chassis == ModuleDefScript.CHASSIS_TRACK
			and absf(tr.steer_gain - 0.3) < 0.001
			and tr.thrusters.size() == 4
			and ModuleAbility.first_of(tr, AbilitiesScript.Thruster) != null,
			"hull_track：grip=800 / track（派生自执行器）/ steer_gain=0.3 / 4 喷口全来自能力对象")
	else:
		_pass += 1
		print("SKIP  hull_track（出厂件已清空，跳过）")
	if ids.has(&"core:hull_hover"):
		var hv = ModuleDefsScript.get_module(&"core:hull_hover")
		var hv_thr = ModuleAbility.first_of(hv, AbilitiesScript.Thruster) if hv != null else null
		_ok(hv != null and hv_thr != null and String(hv_thr.act_type) == "hover"
			and hv.chassis == ModuleDefScript.CHASSIS_HOVER
			and absf(hv.grip) < 0.001
			and hv.thrusters.size() == 4,
			"hull_hover：act_type=hover 迁移进执行器 / hover flag 派生 / 4 喷口")
	else:
		_pass += 1
		print("SKIP  hull_hover（出厂件已清空，跳过）")

	# ---- 4) 面板契约（§29.30：平移摩擦三参数退役，抓地只剩转向/支撑面手感）----
	var c_schema := ModuleDefsScript.ability_param_schema(&"chassis")
	var t_schema := ModuleDefsScript.ability_param_schema(&"thruster")
	var h_schema := ModuleDefsScript.ability_param_schema(&"handbrake")
	var c_keys := ["spin_grip", "surface_grip", "steer_gain"]
	var c_ok := true
	for k in c_keys:
		if not c_schema.has(k):
			c_ok = false
	_ok(c_ok and not c_schema.has("chassis")
		and not c_schema.has("grip") and not c_schema.has("fallback_grip")
		and not c_schema.has("grip_scale")
		and t_schema.has("specs") and t_schema.has("act_type")
		and t_schema.has("period") and t_schema.has("peak") and t_schema.has("trough")
		and h_schema.has("drift_trigger"),
		"锻造面板 schema：chassis 3 项（平移摩擦退役）+ thruster 执行器 5 参数齐备")

	# ---- 5) 执行器判决（§29.28）----
	var mix := ModuleDefScript.new()
	mix.abilities.append(AbilitiesScript.Thruster.new())  # 喷气：不申报底盘
	var w := AbilitiesScript.Thruster.new()
	w.act_type = &"walker"
	mix.abilities.append(w)
	_ok(mix.chassis == ModuleDefScript.CHASSIS_WALKER,
		"喷气+步行混装 → 模块底盘 flag=walker（通行最差档说了算）")
	var h := AbilitiesScript.Thruster.new()
	h.act_type = &"hover"
	mix.abilities.append(h)
	_ok(mix.chassis == ModuleDefScript.CHASSIS_WALKER,
		"悬浮加入 → 仍取通行最差档 walker，不变成 hover")
	var mspec := ModuleDefScript.ThrusterSpec.new(Vector2.ZERO, Vector2.RIGHT, 100.0)
	mspec.channel = ModuleDefScript.CH_FORWARD
	w.specs.append(mspec)
	var hspec := ModuleDefScript.ThrusterSpec.new(Vector2.ZERO, Vector2.RIGHT, 100.0)
	hspec.channel = ModuleDefScript.CH_FORWARD
	h.specs.append(hspec)
	_ok(absf(w.thrust_multiplier(null, null, mspec) - 2.4) < 0.001,
		"步行执行器脉冲自己的喷口（相位 0 → 峰值 2.4）")
	_ok(absf(h.thrust_multiplier(null, null, hspec) - 1.0) < 0.001
		and absf(w.thrust_multiplier(null, null, hspec) - 1.0) < 0.001,
		"悬浮匀加速不受脉冲；步行也不脉冲别人的喷口（谷值叠加不归零的前提）")
	# 2027-01-02 用户定案：脉冲包络作用于本执行器**所有出力轴**——转向力偶
	# 与侧移规格同样吃峰值/谷值，不再留"转向通道保持平滑"的特例
	# （差速式转向走 fwd 通道本就随步态脉冲，通道编码不应改变行为）。
	var tspec := ModuleDefScript.ThrusterSpec.new(Vector2.ZERO, Vector2.RIGHT, 100.0)
	tspec.channel = ModuleDefScript.CH_TURN
	tspec.side = Types.Side.LEFT
	w.specs.append(tspec)
	_ok(absf(w.thrust_multiplier(null, null, tspec) - 2.4) < 0.001,
		"步行执行器脉冲覆盖转向力偶（相位 0 → 峰值 2.4，所有轴同包络）")
	# §29.30：悬浮执行器的减摩擦特例退役——摩擦由底盘系数表统一决定，
	# 五档排序 = 用户定案：机甲 > 履带 > 轮式 > 悬浮 > 弹体（空串，最小）。
	_ok(ModuleDefScript.chassis_mu(&"walker") > ModuleDefScript.chassis_mu(&"track")
		and ModuleDefScript.chassis_mu(&"track") > ModuleDefScript.chassis_mu(&"wheel")
		and ModuleDefScript.chassis_mu(&"wheel") > ModuleDefScript.chassis_mu(&"hover")
		and ModuleDefScript.chassis_mu(ModuleDefScript.CHASSIS_NONE)
			< ModuleDefScript.chassis_mu(&"hover"),
		"五档摩擦系数排序：机甲 > 履带 > 轮式 > 悬浮 > 弹体（空串第五档）")
	_ok(absf(h.grip_multiplier(null, null) - 1.0) < 0.001
		and absf(w.grip_multiplier(null, null) - 1.0) < 0.001,
		"执行器不再自带摩擦乘数（悬浮滑行度由底盘 flag 的 hover 档统一）")

	# ---- 6) 旧数据迁移（flatten 一站，§29.28）----
	var legacy := ModuleDefsScript.flatten({
		"chassis": "track",
		"thrusters": [{"offset": [0, -15], "direction": [1, 0], "max_force": 100.0}],
		"abilities": [{"type": "gait", "period": 0.4}],
	})
	_ok(not legacy.has("chassis") and not legacy.has("thrusters"),
		"迁移：chassis / 平铺 thrusters 键清空")
	var lthr = null
	for a in legacy.get("abilities", []):
		if a is Dictionary and String(a.get("type", "")) == "thruster":
			lthr = a
	_ok(lthr != null and String(lthr.get("act_type", "")) == "track"
		and (lthr.get("specs", []) as Array).size() == 1
		and absf(float(lthr.get("period", 0.0)) - 0.4) < 0.001,
		"迁移：履带申报+平铺喷口+gait → 一个 act_type=track 的执行器（脉冲参数并入）")

	print("[ability_physics_proxy] 通过 %d · 失败 %d" % [_pass, _fail])
	get_tree().quit(1 if _fail > 0 else 0)
